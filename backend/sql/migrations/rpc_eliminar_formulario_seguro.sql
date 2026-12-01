CREATE OR REPLACE FUNCTION public.eliminar_formulario_seguro(
    p_formulario_id BIGINT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_ruta_esperada TEXT;
    v_archivos JSONB;
    v_storage_origin TEXT;
BEGIN
    -- Coordinar con el guardado y la caducidad.
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    PERFORM id
    FROM public.formularios
    WHERE id = p_formulario_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- Identificar la ruta autorizada del propietario.
    SELECT
        'clubs/' ||
        public.normalizar_ruta_storage(u.club_code) ||
        '/usuarios/' ||
        public.normalizar_ruta_storage(f.username) ||
        '/' || f.year::TEXT ||
        '/' || LPAD((f.month + 1)::TEXT, 2, '0') || '/'
    INTO v_ruta_esperada
    FROM public.formularios f
    JOIN public.users u ON u.username = f.username
    WHERE f.id = p_formulario_id;

    IF v_ruta_esperada IS NULL THEN
        RAISE EXCEPTION 'No se ha identificado al propietario';
    END IF;

    SELECT s.origen_publico INTO v_storage_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';

    IF v_storage_origin IS NULL THEN
        RAISE EXCEPTION 'Falta el origen Storage configurado';
    END IF;

    -- Evitar rutas ambiguas entre clubes y usuarios.
    IF EXISTS (
        SELECT 1
        FROM public.formularios f
        JOIN public.users propietario
            ON propietario.username = f.username
        JOIN public.users otro
            ON public.normalizar_ruta_storage(otro.club_code)
             = public.normalizar_ruta_storage(propietario.club_code)
        WHERE f.id = p_formulario_id
        AND (
            otro.club_code IS DISTINCT FROM propietario.club_code
            OR (
                otro.username IS DISTINCT FROM propietario.username
                AND public.normalizar_ruta_storage(otro.username)
                  = public.normalizar_ruta_storage(propietario.username)
            )
        )
    ) THEN
        RAISE EXCEPTION 'Existe una colisión en las rutas de almacenamiento';
    END IF;

    -- Recuperar los justificantes antes de borrar.
    SELECT COALESCE(jsonb_agg(to_jsonb(g)), '[]'::JSONB)
    INTO v_archivos
    FROM (
        SELECT id, archivo, 'transporte' AS categoria
        FROM public.gastos_transporte
        WHERE formulario_id = p_formulario_id

        UNION ALL

        SELECT id, archivo, 'dietas' AS categoria
        FROM public.gastos_dietas
        WHERE formulario_id = p_formulario_id
    ) g;

    -- Eliminar el formulario y sus gastos asociados.
    DELETE FROM public.formularios
    WHERE id = p_formulario_id;

    -- Registrar los archivos que ya no tienen referencias.
    INSERT INTO public.cola_eliminacion_justificantes (
        categoria,
        gasto_id,
        storage_path
    )
    SELECT
        g.categoria,
        g.id,
        split_part(
            g.archivo,
            '/storage/v1/object/public/formularios-archivos/',
            2
        )
    FROM jsonb_to_recordset(v_archivos)
        AS g(id BIGINT, archivo TEXT, categoria TEXT)
    WHERE g.archivo IS NOT NULL

    AND g.archivo ~ (
        '^' || pg_catalog.replace(v_storage_origin, '.', '[.]') ||
        '/storage/v1/object/public/formularios-archivos/' ||
        v_ruta_esperada ||
        g.categoria ||
        '/[a-zA-Z0-9_.-]+$'
    )

    AND split_part(
        split_part(
            g.archivo,
            '/storage/v1/object/public/formularios-archivos/',
            2
        ),
        '/',
        8
    ) NOT IN ('.', '..')

    AND NOT EXISTS (
        SELECT 1
        FROM public.gastos_transporte t
        WHERE t.archivo = g.archivo
    )

    AND NOT EXISTS (
        SELECT 1
        FROM public.gastos_dietas d
        WHERE d.archivo = g.archivo
    )

    ON CONFLICT (storage_path) DO NOTHING;

    RETURN TRUE;
END;
$function$;

REVOKE ALL ON FUNCTION
    public.eliminar_formulario_seguro(BIGINT)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.eliminar_formulario_seguro(BIGINT)
TO service_role;