CREATE OR REPLACE FUNCTION public.registrar_caducidad_justificante(
    p_categoria TEXT,
    p_gasto_id BIGINT,
    p_archivo TEXT,
    p_storage_path TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_formulario_id BIGINT;
    v_fecha DATE;
    v_archivo TEXT;
    v_fecha_actual DATE;
v_ruta_esperada TEXT;
    v_storage_origin TEXT;
BEGIN
    -- Coordinar la caducidad con el guardado de formularios
    PERFORM pg_catalog.pg_advisory_xact_lock(
        20261125, 1
    );

    v_fecha_actual :=
        (NOW() AT TIME ZONE 'Europe/Madrid')::DATE;

    SELECT s.origen_publico INTO v_storage_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';

    IF v_storage_origin IS NULL THEN
        RETURN FALSE;
    END IF;

    IF p_categoria IS NULL
       OR p_categoria NOT IN ('transporte', 'dietas') THEN
        RAISE EXCEPTION 'Categoría de gasto no válida';
    END IF;

    IF p_archivo IS NULL
       OR p_storage_path IS NULL
       OR BTRIM(p_archivo) = ''
       OR BTRIM(p_storage_path) = '' THEN
        RETURN FALSE;
    END IF;
    -- Identificar el formulario al que pertenece el gasto
    IF p_categoria = 'transporte' THEN
        SELECT formulario_id
        INTO v_formulario_id
        FROM public.gastos_transporte
        WHERE id = p_gasto_id;
    ELSE
        SELECT formulario_id
        INTO v_formulario_id
        FROM public.gastos_dietas
        WHERE id = p_gasto_id;
    END IF;

    IF v_formulario_id IS NULL THEN
        RETURN FALSE;
    END IF;

    -- Bloquear el formulario durante la operación
    PERFORM id
    FROM public.formularios
    WHERE id = v_formulario_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;
    -- Recuperar y bloquear el gasto original
    IF p_categoria = 'transporte' THEN
        SELECT fecha, archivo
        INTO v_fecha, v_archivo
        FROM public.gastos_transporte
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id
        FOR UPDATE;
    ELSE
        SELECT fecha, archivo
        INTO v_fecha, v_archivo
        FROM public.gastos_dietas
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id
        FOR UPDATE;
    END IF;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- Evitar eliminar un justificante sustituido
    IF v_archivo IS DISTINCT FROM p_archivo THEN
        RETURN FALSE;
    END IF;

    -- Comprobar los tres meses naturales
    IF v_fecha IS NULL
       OR (v_fecha + INTERVAL '3 months')::DATE
          > v_fecha_actual THEN
        RETURN FALSE;
    END IF;
    -- Obtener la ruta autorizada del propietario
    SELECT
        'clubs/' ||
        public.normalizar_ruta_storage(u.club_code) ||
        '/usuarios/' ||
        public.normalizar_ruta_storage(f.username) ||
        '/' || f.year::TEXT ||
        '/' || LPAD((f.month + 1)::TEXT, 2, '0') ||
        '/' || p_categoria || '/'
    INTO v_ruta_esperada
    FROM public.formularios f
    JOIN public.users u
        ON u.username = f.username
    WHERE f.id = v_formulario_id;

    IF v_ruta_esperada IS NULL THEN
        RETURN FALSE;
    END IF;

    -- Validar la ruta completa del justificante
    IF p_storage_path !~ (
        '^' || v_ruta_esperada || '[a-zA-Z0-9_.-]+$'
    ) THEN
        RETURN FALSE;
    END IF;

    IF split_part(p_storage_path, '/', 8)
        IN ('.', '..') THEN
        RETURN FALSE;
    END IF;

    -- Validar el dominio exacto de Supabase
    IF v_archivo IS DISTINCT FROM (
        v_storage_origin ||
        '/storage/v1/object/public/formularios-archivos/' ||
        p_storage_path
    ) THEN
        RETURN FALSE;
    END IF;
    -- Validar la correspondencia entre URL y ruta de Storage
    IF p_storage_path !~
        '^clubs/[a-z0-9_]+/usuarios/[a-z0-9_]+/[0-9]{4}/(0[1-9]|1[0-2])/(transporte|dietas)/[a-zA-Z0-9_.-]+$'
    THEN
        RETURN FALSE;
    END IF;

    IF v_archivo IS DISTINCT FROM (
        split_part(
            v_archivo,
            '/storage/v1/object/public/formularios-archivos/',
            1
        )
        || '/storage/v1/object/public/formularios-archivos/'
        || p_storage_path
    ) THEN
        RETURN FALSE;
    END IF;

    IF split_part(p_storage_path, '/', 7)
       IS DISTINCT FROM p_categoria THEN
        RETURN FALSE;
    END IF;
    -- Evitar eliminar archivos con propietarios ambiguos
    IF EXISTS (
        SELECT 1
        FROM public.formularios f
        JOIN public.users propietario
            ON propietario.username = f.username
        JOIN public.users otro
            ON public.normalizar_ruta_storage(otro.club_code)
             = public.normalizar_ruta_storage(propietario.club_code)
        WHERE f.id = v_formulario_id
          AND (
              otro.club_code IS DISTINCT FROM propietario.club_code
              OR (
                  otro.username IS DISTINCT FROM propietario.username
                  AND public.normalizar_ruta_storage(otro.username)
                    = public.normalizar_ruta_storage(propietario.username)
              )
          )
    ) THEN
        RETURN FALSE;
    END IF;
    -- Evitar eliminar archivos utilizados por otros gastos
    IF EXISTS (
        SELECT 1
        FROM public.gastos_transporte
        WHERE archivo = v_archivo
          AND (
              p_categoria <> 'transporte'
              OR id <> p_gasto_id
          )
    ) OR EXISTS (
        SELECT 1
        FROM public.gastos_dietas
        WHERE archivo = v_archivo
          AND (
              p_categoria <> 'dietas'
              OR id <> p_gasto_id
          )
    ) THEN
        RETURN FALSE;
    END IF;
    -- Registrar el archivo pendiente de eliminación
    INSERT INTO public.cola_eliminacion_justificantes (
        categoria,
        gasto_id,
        storage_path
    )
    VALUES (
        p_categoria,
        p_gasto_id,
        p_storage_path
    )
    ON CONFLICT (storage_path) DO NOTHING;
    -- Actualizar el justificante caducado
    IF p_categoria = 'transporte' THEN
        UPDATE public.gastos_transporte
        SET archivo = NULL,
            justificante_caducado_at = NOW()
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id;
    ELSE
        UPDATE public.gastos_dietas
        SET archivo = NULL,
            justificante_caducado_at = NOW()
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id;
    END IF;

    RETURN TRUE;

END;
$function$;
-- Impedir la ejecución desde usuarios públicos
REVOKE ALL ON FUNCTION
public.registrar_caducidad_justificante(
    TEXT, BIGINT, TEXT, TEXT
)
FROM PUBLIC, anon, authenticated;

-- Permitir la ejecución únicamente al backend
GRANT EXECUTE ON FUNCTION
public.registrar_caducidad_justificante(
    TEXT, BIGINT, TEXT, TEXT
)
TO service_role;