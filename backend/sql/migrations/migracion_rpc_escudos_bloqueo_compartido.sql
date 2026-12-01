BEGIN;

CREATE OR REPLACE FUNCTION public.confirmar_escudo_seguro(p_operacion_id uuid, p_club_code text, p_url_anterior text, p_url_nueva text, p_storage_origin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_operacion public.operaciones_escudos%ROWTYPE;
    v_club public.clubs%ROWTYPE;
    v_anterior public.operaciones_escudos%ROWTYPE;
    v_ruta_anterior text;
    v_prefijo text;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    IF p_club_code IS NULL
       OR p_club_code !~ '^[a-zA-Z0-9_-]+$'
       OR upper(p_club_code) = 'SUPERADMIN'
    THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_NO_VALIDO'
        );
    END IF;

    SELECT *
    INTO v_operacion
    FROM public.operaciones_escudos
    WHERE id = p_operacion_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'estado', 'OPERACION_NO_ENCONTRADA'
        );
    END IF;

    IF v_operacion.club_code <> p_club_code
       OR v_operacion.estado <> 'pendiente'
    THEN
        RETURN jsonb_build_object(
            'estado', 'OPERACION_NO_VALIDA'
        );
    END IF;

    IF v_operacion.storage_path !~ (
        '^shields/' || p_club_code ||
        '-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-' ||
        '[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$'
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'RUTA_NO_VALIDA'
        );
    END IF;

    IF p_storage_origin IS NULL
       OR p_storage_origin !~ '^https://[a-z0-9-]+\.supabase\.co$'
    THEN
        RETURN jsonb_build_object(
            'estado', 'URL_NO_VALIDA'
        );
    END IF;

    v_prefijo := p_storage_origin ||
        '/storage/v1/object/public/club-assets/';

    IF p_url_nueva IS DISTINCT FROM (
        v_prefijo || v_operacion.storage_path
    ) THEN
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

    IF v_club.shield_url IS DISTINCT FROM p_url_anterior THEN
        RETURN jsonb_build_object(
            'estado', 'CONFLICTO_CONCURRENCIA'
        );
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM storage.objects
        WHERE bucket_id = 'club-assets'
          AND name = v_operacion.storage_path
          AND is_delete_marker = false
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'ARCHIVO_NO_ENCONTRADO'
        );
    END IF;

    IF p_url_anterior IS NOT NULL THEN

        IF left(p_url_anterior, length(v_prefijo))
           <> v_prefijo
        THEN
            RETURN jsonb_build_object(
                'estado', 'URL_ANTERIOR_NO_VALIDA'
            );
        END IF;

        v_ruta_anterior := substring(
            p_url_anterior
            FROM length(v_prefijo) + 1
        );

        IF v_ruta_anterior !~ (
            '^shields/' || p_club_code ||
            '-([0-9]{13}|[0-9a-f]{8}-[0-9a-f]{4}-' ||
            '4[0-9a-f]{3}-[89ab][0-9a-f]{3}-' ||
            '[0-9a-f]{12})\.(jpg|png|webp)$'
        )
        OR v_ruta_anterior = v_operacion.storage_path
        THEN
            RETURN jsonb_build_object(
                'estado', 'RUTA_ANTERIOR_NO_VALIDA'
            );
        END IF;

        INSERT INTO public.operaciones_escudos (
            club_code,
            storage_path,
            estado
        )
        VALUES (
            p_club_code,
            v_ruta_anterior,
            'revision'
        )
        ON CONFLICT (storage_path) DO NOTHING;

        SELECT *
        INTO v_anterior
        FROM public.operaciones_escudos
        WHERE storage_path = v_ruta_anterior
        FOR UPDATE;

        IF v_anterior.club_code <> p_club_code
           OR v_anterior.estado NOT IN (
               'confirmado', 'revision'
           )
        THEN
            RETURN jsonb_build_object(
                'estado', 'OPERACION_ANTERIOR_NO_VALIDA'
            );
        END IF;

        UPDATE public.operaciones_escudos
        SET estado = 'limpieza_pendiente',
            updated_at = now(),
            ultimo_error = NULL
        WHERE id = v_anterior.id;

    END IF;

    UPDATE public.clubs
    SET shield_url = p_url_nueva
    WHERE club_code = p_club_code
    RETURNING * INTO v_club;

    UPDATE public.operaciones_escudos
    SET estado = 'confirmado',
        updated_at = now(),
        ultimo_error = NULL
    WHERE id = p_operacion_id;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'club', to_jsonb(v_club)
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.desvincular_escudo_seguro(p_club_code text, p_url_anterior text, p_storage_path text, p_storage_origin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_club public.clubs%ROWTYPE;
    v_operacion public.operaciones_escudos%ROWTYPE;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);
    IF p_club_code IS NULL
       OR p_club_code !~ '^[a-zA-Z0-9_-]+$'
       OR upper(p_club_code) = 'SUPERADMIN'
    THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_NO_VALIDO'
        );
    END IF;

    IF p_storage_path IS NULL
       OR p_storage_path !~ (
           '^shields/' || p_club_code ||
           '-([0-9]{13}|[0-9a-f]{8}-[0-9a-f]{4}-' ||
           '4[0-9a-f]{3}-[89ab][0-9a-f]{3}-' ||
           '[0-9a-f]{12})\.(jpg|png|webp)$'
       )
    THEN
        RETURN jsonb_build_object(
            'estado', 'RUTA_NO_VALIDA'
        );
    END IF;

    IF p_storage_origin IS NULL
       OR p_storage_origin !~ '^https://[a-z0-9-]+\.supabase\.co$'
       OR p_url_anterior IS DISTINCT FROM (
           p_storage_origin ||
           '/storage/v1/object/public/club-assets/' ||
           p_storage_path
       )
    THEN
        RETURN jsonb_build_object(
            'estado', 'URL_NO_VALIDA'
        );
    END IF;

    INSERT INTO public.operaciones_escudos (
        club_code,
        storage_path,
        estado
    )
    VALUES (
        p_club_code,
        p_storage_path,
        'revision'
    )
    ON CONFLICT (storage_path) DO NOTHING;

    SELECT *
    INTO v_operacion
    FROM public.operaciones_escudos
    WHERE storage_path = p_storage_path
    FOR UPDATE;

    IF v_operacion.club_code <> p_club_code
       OR v_operacion.estado NOT IN (
           'confirmado', 'revision'
       )
    THEN
        RETURN jsonb_build_object(
            'estado', 'OPERACION_NO_VALIDA'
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

    IF v_club.shield_url IS DISTINCT FROM p_url_anterior THEN
        RETURN jsonb_build_object(
            'estado', 'CONFLICTO_CONCURRENCIA'
        );
    END IF;

    UPDATE public.clubs
    SET shield_url = NULL
    WHERE club_code = p_club_code
    RETURNING * INTO v_club;

    UPDATE public.operaciones_escudos
    SET estado = 'limpieza_pendiente',
        updated_at = now(),
        ultimo_error = NULL
    WHERE id = v_operacion.id;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'club', to_jsonb(v_club)
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.confirmar_escudo_seguro(uuid,text,text,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirmar_escudo_seguro(uuid,text,text,text,text) TO service_role;

REVOKE ALL ON FUNCTION public.desvincular_escudo_seguro(text,text,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.desvincular_escudo_seguro(text,text,text,text) TO service_role;

COMMIT;