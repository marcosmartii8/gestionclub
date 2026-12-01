BEGIN;

CREATE OR REPLACE FUNCTION public.eliminar_club_seguro(p_club_code text, p_storage_origin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_club public.clubs%ROWTYPE;
    v_prefijo text;
    v_storage_path text;
    v_resultado jsonb;
    v_cleanup_pending boolean := false;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    IF p_club_code IS NULL
       OR p_club_code !~ '^[a-zA-Z0-9_-]{1,50}$'
       OR p_club_code !~ '[a-zA-Z0-9]'
    THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_NO_VALIDO'
        );
    END IF;

    IF upper(p_club_code) = 'SUPERADMIN' THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_RESERVADO'
        );
    END IF;

    IF p_storage_origin IS NULL
       OR p_storage_origin !~ '^https://[a-z0-9-]+\.supabase\.co$'
    THEN
        RETURN jsonb_build_object(
            'estado', 'URL_NO_VALIDA'
        );
    END IF;

    SELECT *
    INTO v_club
    FROM public.clubs
    WHERE club_code = p_club_code
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_NO_ENCONTRADO'
        );
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE club_code = p_club_code
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'USUARIOS_ASOCIADOS'
        );
    END IF;

    BEGIN
        IF v_club.shield_url IS NOT NULL THEN

            v_prefijo := p_storage_origin ||
                '/storage/v1/object/public/club-assets/';

            IF left(
                v_club.shield_url,
                length(v_prefijo)
            ) <> v_prefijo THEN
                RETURN jsonb_build_object(
                    'estado', 'ESCUDO_NO_VALIDO'
                );
            END IF;

            v_storage_path := substring(
                v_club.shield_url
                FROM length(v_prefijo) + 1
            );

            v_resultado :=
                public.desvincular_escudo_seguro(
                    p_club_code,
                    v_club.shield_url,
                    v_storage_path,
                    p_storage_origin
                );

            IF v_resultado->>'estado'
                IS DISTINCT FROM 'OK'
            THEN
                RAISE EXCEPTION
                    'DESVINCULACION_ESCUDO_NO_COMPLETADA'
                    USING ERRCODE = 'PZ001';
            END IF;

            v_cleanup_pending := true;

        END IF;

        DELETE FROM public.clubs
        WHERE club_code = p_club_code;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'ELIMINACION_CLUB_NO_COMPLETADA';
        END IF;

    EXCEPTION
        WHEN SQLSTATE 'PZ001' THEN
            RETURN jsonb_build_object(
                'estado', 'ESCUDO_NO_VALIDO'
            );

        WHEN foreign_key_violation THEN
            RETURN jsonb_build_object(
                'estado', 'REFERENCIAS_ASOCIADAS'
            );
    END;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'club_code', p_club_code,
        'cleanup_pending', v_cleanup_pending
    );
END;
$function$
;

ALTER FUNCTION public.eliminar_club_seguro(text,text)
OWNER TO postgres;

REVOKE ALL ON FUNCTION
public.eliminar_club_seguro(text,text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
public.eliminar_club_seguro(text,text)
TO service_role;

COMMIT;