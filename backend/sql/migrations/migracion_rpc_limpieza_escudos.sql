BEGIN;

CREATE OR REPLACE FUNCTION public.autorizar_limpieza_escudo(p_operacion_id uuid, p_storage_origin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_operacion public.operaciones_escudos%ROWTYPE;
    v_prefijo text;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    IF p_storage_origin IS NULL
       OR p_storage_origin !~ '^https://[a-z0-9-]+\.supabase\.co$'
    THEN
        RETURN jsonb_build_object(
            'estado', 'ORIGEN_NO_VALIDO'
        );
    END IF;

    v_prefijo := p_storage_origin ||
        '/storage/v1/object/public/club-assets/';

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

    IF v_operacion.estado NOT IN (
        'pendiente',
        'limpieza_pendiente',
        'limpiando'
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'OPERACION_NO_VALIDA'
        );
    END IF;

    IF v_operacion.estado = 'pendiente'
       AND v_operacion.updated_at >
           now() - interval '24 hours'
    THEN
        RETURN jsonb_build_object(
            'estado', 'OPERACION_RECIENTE'
        );
    END IF;

    IF v_operacion.estado = 'limpiando'
       AND v_operacion.updated_at >
           now() - interval '30 minutes'
    THEN
        RETURN jsonb_build_object(
            'estado', 'LIMPIEZA_EN_CURSO'
        );
    END IF;

    IF v_operacion.club_code !~ '^[a-zA-Z0-9_-]+$'
       OR upper(v_operacion.club_code) = 'SUPERADMIN'
       OR v_operacion.storage_path !~ (
           '^shields/' || v_operacion.club_code ||
           '-([0-9]{13}|[0-9a-f]{8}-[0-9a-f]{4}-' ||
           '4[0-9a-f]{3}-[89ab][0-9a-f]{3}-' ||
           '[0-9a-f]{12})\.(jpg|png|webp)$'
       )
    THEN
        RETURN jsonb_build_object(
            'estado', 'RUTA_NO_VALIDA'
        );
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.clubs
        WHERE shield_url IS NOT NULL
          AND (
              left(shield_url, length(v_prefijo))
                  <> v_prefijo
              OR substring(
                  shield_url
                  FROM length(v_prefijo) + 1
              ) !~ '^shields/[a-zA-Z0-9_-]+\.(jpg|png|webp)$'
          )
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'REFERENCIAS_NO_CANONICAS'
        );
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.clubs
        WHERE shield_url =
            v_prefijo || v_operacion.storage_path
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'ARCHIVO_EN_USO'
        );
    END IF;

    UPDATE public.operaciones_escudos
    SET estado = 'limpiando',
        updated_at = now(),
        intentos = intentos + 1,
        ultimo_error = NULL
    WHERE id = p_operacion_id
    RETURNING * INTO v_operacion;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'operacion_id', v_operacion.id,
        'storage_path', v_operacion.storage_path,
        'intento', v_operacion.intentos
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.autorizar_limpieza_escudo(p_operacion_id uuid, p_storage_origin text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.autorizar_limpieza_escudo(p_operacion_id uuid, p_storage_origin text) TO service_role;

CREATE OR REPLACE FUNCTION public.finalizar_limpieza_escudo(p_operacion_id uuid, p_intento integer, p_exito boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_operacion public.operaciones_escudos%ROWTYPE;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    IF p_intento IS NULL
       OR p_intento < 1
       OR p_exito IS NULL
    THEN
        RETURN jsonb_build_object(
            'estado', 'PARAMETROS_NO_VALIDOS'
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

    IF v_operacion.estado <> 'limpiando'
       OR v_operacion.intentos <> p_intento
    THEN
        RETURN jsonb_build_object(
            'estado', 'INTENTO_NO_VALIDO'
        );
    END IF;

    IF p_exito AND EXISTS (
        SELECT 1
        FROM storage.objects
        WHERE bucket_id = 'club-assets'
          AND name = v_operacion.storage_path
    ) THEN

        UPDATE public.operaciones_escudos
        SET estado = 'limpieza_pendiente',
            updated_at = now(),
            ultimo_error = 'ARCHIVO_TODAVIA_EXISTE'
        WHERE id = p_operacion_id;

        RETURN jsonb_build_object(
            'estado', 'ARCHIVO_TODAVIA_EXISTE'
        );
    END IF;

    UPDATE public.operaciones_escudos
    SET estado = CASE
            WHEN p_exito THEN 'eliminado'
            ELSE 'limpieza_pendiente'
        END,
        updated_at = now(),
        ultimo_error = CASE
            WHEN p_exito THEN NULL
            ELSE 'ERROR_STORAGE'
        END
    WHERE id = p_operacion_id
    RETURNING * INTO v_operacion;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'estado_operacion', v_operacion.estado,
        'intentos', v_operacion.intentos
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.finalizar_limpieza_escudo(p_operacion_id uuid, p_intento integer, p_exito boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finalizar_limpieza_escudo(p_operacion_id uuid, p_intento integer, p_exito boolean) TO service_role;

CREATE OR REPLACE FUNCTION public.recuperar_escudos_reaparecidos()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_total integer;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    UPDATE public.operaciones_escudos op
    SET estado = 'limpieza_pendiente',
        updated_at = now(),
        ultimo_error = 'ARCHIVO_REAPARECIDO'
    WHERE op.estado = 'eliminado'
      AND EXISTS (
          SELECT 1
          FROM storage.objects obj
          WHERE obj.bucket_id = 'club-assets'
            AND obj.name = op.storage_path
            AND obj.is_delete_marker = false
      );

    GET DIAGNOSTICS v_total = ROW_COUNT;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'recuperados', v_total
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.recuperar_escudos_reaparecidos() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.recuperar_escudos_reaparecidos() TO service_role;

COMMIT;