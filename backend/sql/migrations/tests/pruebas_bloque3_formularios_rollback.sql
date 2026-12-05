-- Ejecutar como postgres en GestDeVol-Pruebas, despues de la migracion del
-- bloque 3 y con el backend/escritores detenidos. Todo se revierte al final.
BEGIN;

DO $fixtures$
DECLARE
    v_club text;
    v_username text;
    v_suffix text;
    v_form_id bigint;
    v_year integer;
    v_month integer;
    v_hash text := '$2b$10$' || pg_catalog.repeat('A', 53);
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar esta prueba como postgres';
    END IF;

    IF pg_catalog.to_regprocedure(
           'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'
       ) IS NULL
       OR pg_catalog.to_regprocedure(
           'public.completar_formulario_seguro(bigint,boolean,text)'
       ) IS NULL THEN
        RAISE EXCEPTION 'Faltan las RPC requeridas para la prueba';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.configuracion_storage_segura
        WHERE bucket = 'formularios-archivos'
          AND origen_publico IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Falta el origen Storage seguro de formularios';
    END IF;

    SELECT c.club_code
    INTO v_club
    FROM public.clubs AS c
    WHERE c.club_code <> 'SUPERADMIN'
    ORDER BY c.club_code
    LIMIT 1;
    IF v_club IS NULL THEN
        RAISE EXCEPTION 'No existe un club de pruebas disponible';
    END IF;

    v_suffix :=
        pg_catalog.txid_current()::text || '_' ||
        pg_catalog.to_hex(
            pg_catalog.floor(pg_catalog.random() * 2147483647)::bigint
        );
    v_username := 'zzb3_' || v_suffix;
    v_year := EXTRACT(
        YEAR FROM pg_catalog.now() AT TIME ZONE 'Europe/Madrid'
    )::integer;
    v_month := EXTRACT(
        MONTH FROM pg_catalog.now() AT TIME ZONE 'Europe/Madrid'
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
        completado_at,
        completado_by,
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
        4,
        'Direccion de prueba',
        0,
        FALSE,
        NULL,
        NULL,
        '[]'::jsonb,
        '[]'::jsonb,
        '[]'::jsonb,
        '2000-01-01 00:00:00+00'::timestamptz
    )
    RETURNING id INTO v_form_id;

    PERFORM pg_catalog.set_config(
        'gestdevol.block3_username', v_username, TRUE
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.block3_form_id', v_form_id::text, TRUE
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.block3_year', v_year::text, TRUE
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.block3_month', v_month::text, TRUE
    );
END;
$fixtures$;

DO $verify_acl$
DECLARE
    v_save regprocedure :=
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'::regprocedure;
    v_completion regprocedure :=
        'public.completar_formulario_seguro(bigint,boolean,text)'::regprocedure;
BEGIN
    IF NOT pg_catalog.has_function_privilege(
           'service_role', v_save, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege('anon', v_save, 'EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated', v_save, 'EXECUTE')
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_completion, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege('anon', v_completion, 'EXECUTE')
       OR pg_catalog.has_function_privilege(
           'authenticated', v_completion, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION 'Los permisos de ejecucion de las RPC no son correctos';
    END IF;
END;
$verify_acl$;

SET LOCAL ROLE service_role;

DO $verify_form_versions$
DECLARE
    v_username text := pg_catalog.current_setting('gestdevol.block3_username');
    v_form_id bigint := pg_catalog.current_setting('gestdevol.block3_form_id')::bigint;
    v_year integer := pg_catalog.current_setting('gestdevol.block3_year')::integer;
    v_month integer := pg_catalog.current_setting('gestdevol.block3_month')::integer;
    v_initial_version timestamptz := '2000-01-01 00:00:00+00'::timestamptz;
    v_saved_version timestamptz;
    v_completed_version timestamptz;
    v_current_version timestamptz;
    v_completion_at timestamptz;
    v_completion_by text;
    v_new_form_id bigint;
    v_payload jsonb;
    v_result jsonb;
    v_persisted jsonb;
    v_conflict_seen boolean;
BEGIN
    IF current_user <> 'service_role' THEN
        RAISE EXCEPTION 'Las RPC deben probarse como service_role';
    END IF;

    v_payload := pg_catalog.jsonb_build_object(
        'username', v_username,
        'year', v_year,
        'month', v_month,
        'asistencia', 0,
        'semanas', 4,
        'residence_address', 'Direccion de prueba',
        'residence_km', 0,
        'completado', FALSE,
        'completado_at', NULL,
        'completado_by', NULL,
        'completion_requested', FALSE,
        'expected_updated_at', v_initial_version
    );
    v_result := public.guardar_formulario_con_historial(
        v_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_username
    );
    IF (v_result->>'id')::bigint IS DISTINCT FROM v_form_id THEN
        RAISE EXCEPTION 'El guardado no conservó el formulario existente';
    END IF;

    SELECT pg_catalog.to_jsonb(f)
    INTO v_persisted
    FROM public.formularios AS f
    WHERE f.id = v_form_id;
    IF v_persisted IS NULL
       OR v_result->'formulario' IS DISTINCT FROM v_persisted THEN
        RAISE EXCEPTION
            'La respuesta del guardado no coincide con la fila persistida';
    END IF;
    v_saved_version := (v_persisted->>'updated_at')::timestamptz;
    IF v_saved_version IS NULL OR v_saved_version <= v_initial_version THEN
        RAISE EXCEPTION 'El guardado no actualizó la versión del formulario';
    END IF;

    v_conflict_seen := FALSE;
    BEGIN
        PERFORM public.guardar_formulario_con_historial(
            v_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_username
        );
    EXCEPTION
        WHEN SQLSTATE 'PT409' OR SQLSTATE '40001' THEN
            v_conflict_seen := TRUE;
    END;
    IF NOT v_conflict_seen THEN
        RAISE EXCEPTION 'Se aceptó una versión obsoleta tras guardar';
    END IF;

    v_result := public.completar_formulario_seguro(
        v_form_id, TRUE, v_username
    );
    IF COALESCE((v_result->>'success')::boolean, FALSE) IS NOT TRUE
       OR COALESCE(
           (v_result->'formulario'->>'completado')::boolean, FALSE
       ) IS NOT TRUE THEN
        RAISE EXCEPTION 'No se pudo completar el formulario de prueba';
    END IF;

    SELECT f.updated_at, f.completado_at, f.completado_by
    INTO v_completed_version, v_completion_at, v_completion_by
    FROM public.formularios AS f
    WHERE f.id = v_form_id;
    IF v_completed_version <= v_saved_version
       OR v_completion_at IS NULL
       OR v_completion_by IS DISTINCT FROM v_username THEN
        RAISE EXCEPTION
            'El completado no actualizó la versión o sus metadatos';
    END IF;

    v_conflict_seen := FALSE;
    BEGIN
        PERFORM public.guardar_formulario_con_historial(
            v_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_username
        );
    EXCEPTION
        WHEN SQLSTATE 'PT409' OR SQLSTATE '40001' THEN
            v_conflict_seen := TRUE;
    END;
    IF NOT v_conflict_seen THEN
        RAISE EXCEPTION 'El completado no invalidó la versión anterior';
    END IF;

    SELECT f.updated_at
    INTO v_current_version
    FROM public.formularios AS f
    WHERE f.id = v_form_id;
    v_payload := pg_catalog.jsonb_set(
        v_payload,
        '{expected_updated_at}',
        pg_catalog.to_jsonb(v_current_version)
    );
    v_result := public.guardar_formulario_con_historial(
        v_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_username
    );

    SELECT pg_catalog.to_jsonb(f)
    INTO v_persisted
    FROM public.formularios AS f
    WHERE f.id = v_form_id;
    IF v_result->'formulario' IS DISTINCT FROM v_persisted
       OR COALESCE((v_persisted->>'completado')::boolean, FALSE) IS NOT TRUE
       OR (v_persisted->>'completado_at')::timestamptz
          IS DISTINCT FROM v_completion_at
       OR v_persisted->>'completado_by' IS DISTINCT FROM v_completion_by THEN
        RAISE EXCEPTION
            'Un guardado sin cambio de estado no conservó el completado';
    END IF;

        v_payload := pg_catalog.jsonb_set(
        v_payload,
        '{month}',
        pg_catalog.to_jsonb((v_month + 1) % 12)
    );

    v_payload := pg_catalog.jsonb_set(
        v_payload,
        '{year}',
        pg_catalog.to_jsonb(
            v_year + CASE WHEN v_month = 11 THEN 1 ELSE 0 END
        )
    );

    v_payload := pg_catalog.jsonb_set(
        v_payload,
        '{expected_updated_at}',
        'null'::jsonb
    );

    v_result := public.guardar_formulario_con_historial(
        v_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_username
    );
    v_new_form_id := (v_result->>'id')::bigint;
    IF v_new_form_id IS NULL OR v_new_form_id = v_form_id
       OR v_result->'formulario'->>'month'
          IS DISTINCT FROM ((v_month + 1) % 12)::text THEN
        RAISE EXCEPTION 'No se pudo crear un formulario sin versión previa';
    END IF;

    v_conflict_seen := FALSE;
    BEGIN
        PERFORM public.guardar_formulario_con_historial(
            v_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_username
        );
    EXCEPTION
        WHEN SQLSTATE 'PT409' OR SQLSTATE '40001' THEN
            v_conflict_seen := TRUE;
    END;
    IF NOT v_conflict_seen THEN
        RAISE EXCEPTION
            'Se aceptó una segunda creación con versión inicial obsoleta';
    END IF;

    RAISE NOTICE
        'PASS: creación, conflictos de versión, invalidación por completado, preservación del estado y respuesta persistida';
END;
$verify_form_versions$;

RESET ROLE;
ROLLBACK;
