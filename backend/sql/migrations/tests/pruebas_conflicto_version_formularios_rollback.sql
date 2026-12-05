-- Ejecutar exclusivamente en GestDeVol-Pruebas.
-- Requiere las migraciones de identidad Storage,
-- configuracion economica y conflicto de version.
-- Mantener el backend y otros escritores detenidos.

BEGIN;

DO $fixtures$
DECLARE
    v_club text;
    v_username text;
    v_form_id bigint;
    v_year integer;
    v_month integer;
    v_hash text := '$2b$10$' || pg_catalog.repeat('A', 53);
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar como postgres';
    END IF;

    SELECT club_code
    INTO v_club
    FROM public.clubs
    WHERE club_code <> 'SUPERADMIN'
    ORDER BY club_code
    LIMIT 1;

    IF v_club IS NULL THEN
        RAISE EXCEPTION 'No existe un club de pruebas';
    END IF;

    v_username := 'zzpt409_' ||
        pg_catalog.txid_current()::text;

    v_year := EXTRACT(
        YEAR FROM pg_catalog.now()
        AT TIME ZONE 'Europe/Madrid'
    )::integer;

    v_month := EXTRACT(
        MONTH FROM pg_catalog.now()
        AT TIME ZONE 'Europe/Madrid'
    )::integer - 1;

    INSERT INTO public.users (
        username,
        password,
        role,
        club_code,
        active,
        left_at,
        storage_key
    )
    VALUES (
        v_username,
        v_hash,
        'voluntario',
        v_club,
        TRUE,
        NULL,
        v_username
    );

    INSERT INTO public.formularios (
        username,
        year,
        month,
        asistencia,
        semanas,
        residence_address,
        residence_km,
        completado,
        desplazamientos,
        gastos_transporte,
        gastos_dietas,
        updated_at
    )
    VALUES (
        v_username,
        v_year,
        v_month,
        0,
        1,
        'Direccion de prueba PT409',
        0,
        FALSE,
        '[]'::jsonb,
        '[]'::jsonb,
        '[]'::jsonb,
        pg_catalog.clock_timestamp()
    )
    RETURNING id INTO v_form_id;

    PERFORM pg_catalog.set_config(
        'gestdevol.pt409_username',
        v_username,
        TRUE
    );

    PERFORM pg_catalog.set_config(
        'gestdevol.pt409_form_id',
        v_form_id::text,
        TRUE
    );
END;
$fixtures$;

SET LOCAL ROLE service_role;

DO $verify_conflict$
DECLARE
    v_username text :=
        pg_catalog.current_setting(
            'gestdevol.pt409_username'
        );

    v_form_id bigint :=
        pg_catalog.current_setting(
            'gestdevol.pt409_form_id'
        )::bigint;

    v_payload jsonb;
    v_before jsonb;
    v_after jsonb;
    v_history_before bigint;
    v_history_after bigint;
    v_conflict_seen boolean := FALSE;
BEGIN
    SELECT pg_catalog.to_jsonb(f)
    INTO v_before
    FROM public.formularios f
    WHERE f.id = v_form_id;

    IF v_before IS NULL THEN
        RAISE EXCEPTION 'No existe el formulario temporal';
    END IF;

    SELECT COUNT(*)
    INTO v_history_before
    FROM public.historial_correcciones
    WHERE formulario_id = v_form_id;

    v_payload := v_before
        || pg_catalog.jsonb_build_object(
            'expected_updated_at',
            '2000-01-01T00:00:00+00:00',
            'completion_requested',
            FALSE
        );

    BEGIN
        PERFORM public.guardar_formulario_con_historial(
            v_payload,
            '[]'::jsonb,
            '[]'::jsonb,
            '[]'::jsonb,
            v_username
        );

    EXCEPTION
        WHEN SQLSTATE 'PT409' THEN
            v_conflict_seen := TRUE;
    END;

    IF NOT v_conflict_seen THEN
        RAISE EXCEPTION
            'FAIL: No se rechazo la version obsoleta';
    END IF;

    SELECT pg_catalog.to_jsonb(f)
    INTO v_after
    FROM public.formularios f
    WHERE f.id = v_form_id;

    IF v_before IS DISTINCT FROM v_after THEN
        RAISE EXCEPTION
            'FAIL: El conflicto modifico el formulario';
    END IF;

    SELECT COUNT(*)
    INTO v_history_after
    FROM public.historial_correcciones
    WHERE formulario_id = v_form_id;

    IF v_history_before IS DISTINCT FROM v_history_after THEN
        RAISE EXCEPTION
            'FAIL: El conflicto modifico el historial';
    END IF;

    RAISE NOTICE
        'PASS: PT409 e integridad del formulario confirmados';
END;
$verify_conflict$;

RESET ROLE;

SELECT
    'PASS: PT409 e integridad confirmados'
    AS resultado;

ROLLBACK;