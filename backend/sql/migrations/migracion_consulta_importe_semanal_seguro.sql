BEGIN;

CREATE OR REPLACE FUNCTION public.consultar_importe_formulario_seguro(
    p_actor TEXT,
    p_username TEXT,
    p_year INTEGER,
    p_month INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_objetivo public.users%ROWTYPE;
    v_importe NUMERIC(10,2);
    v_formulario_id BIGINT;
    v_superadmin BOOLEAN;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock_shared(20261125, 1);

    IF p_actor IS NULL
       OR p_username IS NULL
       OR p_year IS NULL
       OR p_month IS NULL
       OR p_year NOT BETWEEN 1 AND 9999
       OR p_month NOT BETWEEN 0 AND 11 THEN
        RAISE EXCEPTION 'Datos de consulta no validos'
            USING ERRCODE = '22023';
    END IF;

    SELECT *
    INTO v_actor
    FROM public.users
    WHERE username = p_actor;

    IF NOT FOUND
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Acceso denegado'
            USING ERRCODE = '42501';
    END IF;

    v_superadmin := (
        v_actor.username = 'superadmin'
        AND v_actor.club_code = 'SUPERADMIN'
        AND v_actor.role = 'lider'
    );

    IF p_actor <> p_username
       AND v_actor.role NOT IN ('lider', 'administrador') THEN
        RAISE EXCEPTION 'Acceso denegado'
            USING ERRCODE = '42501';
    END IF;

    SELECT *
    INTO v_objetivo
    FROM public.users
    WHERE username = p_username;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Usuario no disponible'
            USING ERRCODE = '42501';
    END IF;

    IF NOT v_superadmin
       AND v_actor.club_code IS DISTINCT FROM v_objetivo.club_code THEN
        RAISE EXCEPTION 'Acceso denegado'
            USING ERRCODE = '42501';
    END IF;

    SELECT f.id, f.importe_semanal_aplicado
    INTO v_formulario_id, v_importe
    FROM public.formularios f
    WHERE f.username = p_username
      AND f.year = p_year
      AND f.month = p_month;

    IF v_formulario_id IS NULL THEN
        v_importe := public.obtener_importe_semanal_vigente(
            v_objetivo.club_code,
            v_objetivo.storage_key,
            p_year,
            p_month
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'success', TRUE,
        'username', p_username,
        'year', p_year,
        'month', p_month,
        'formulario_existente', v_formulario_id IS NOT NULL,
        'importe_semanal_aplicado', v_importe
    );
END;
$function$;

ALTER FUNCTION public.consultar_importe_formulario_seguro(
    TEXT, TEXT, INTEGER, INTEGER
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.consultar_importe_formulario_seguro(
    TEXT, TEXT, INTEGER, INTEGER
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.consultar_importe_formulario_seguro(
    TEXT, TEXT, INTEGER, INTEGER
) TO service_role;

COMMIT;