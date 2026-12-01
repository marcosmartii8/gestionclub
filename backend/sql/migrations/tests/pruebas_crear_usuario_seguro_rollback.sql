-- Ejecutar como postgres en GestDeVol-Pruebas, en una sola sesion.
-- Requiere integridad/eliminacion de usuarios, RPCs de eliminacion,
-- alta segura, correccion del guardado y revocacion de INSERT ya aplicadas.
-- Se necesita el origen de Storage seguro y los roles anon/authenticated.
-- Todos los datos creados en esta prueba se revierten al final.
BEGIN;

DO $fixtures$
DECLARE
    v_club_a text;
    v_club_b text;
    v_superadmin text;
    v_suffix text;
    v_prefix text;
    v_hash text := '$2b$10$' || pg_catalog.repeat('A', 53);
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Ejecutar esta prueba como postgres';
    END IF;

    SELECT c.club_code
    INTO v_club_a
    FROM public.clubs c
    WHERE public.normalizar_ruta_storage(c.club_code) <>
          public.normalizar_ruta_storage('SUPERADMIN')
    ORDER BY c.club_code
    LIMIT 1;

    SELECT c.club_code
    INTO v_club_b
    FROM public.clubs c
    WHERE public.normalizar_ruta_storage(c.club_code) <>
          public.normalizar_ruta_storage('SUPERADMIN')
      AND c.club_code <> v_club_a
    ORDER BY c.club_code
    LIMIT 1;

    SELECT u.username
    INTO v_superadmin
    FROM public.users u
    WHERE u.username = 'superadmin'
      AND u.role = 'lider'
      AND u.club_code = 'SUPERADMIN'
      AND u.active IS TRUE
      AND u.left_at IS NULL;

    IF v_club_a IS NULL OR v_club_b IS NULL OR v_superadmin IS NULL THEN
        RAISE EXCEPTION
            'Faltan dos clubes de prueba o el superadministrador activo';
    END IF;

    v_suffix :=
        pg_catalog.txid_current()::text || '_' ||
        pg_catalog.to_hex(
            pg_catalog.floor(pg_catalog.random() * 2147483647)::bigint
        );
    v_prefix := 'zzcs_' || v_suffix;

    INSERT INTO public.users (
        username, password, role, club_code, active, left_at
    )
    VALUES
        (v_prefix || '_leader_a', v_hash, 'lider', v_club_a, true, NULL),
        (v_prefix || '_leader_b', v_hash, 'lider', v_club_b, true, NULL),
        (v_prefix || '_admin', v_hash, 'administrador', v_club_a, true, NULL),
        (v_prefix || '_volunteer', v_hash, 'voluntario', v_club_a, true, NULL),
        (v_prefix || '_inactive', v_hash, 'lider', v_club_a, false, NULL),
        (v_prefix || '_left', v_hash, 'lider', v_club_a, true, now());

    PERFORM pg_catalog.set_config(
        'gestdevol.create_test_prefix', v_prefix, true
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.create_test_club_a', v_club_a, true
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.create_test_club_b', v_club_b, true
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.create_test_superadmin', v_superadmin, true
    );
    PERFORM pg_catalog.set_config(
        'gestdevol.create_test_hash', v_hash, true
    );
END;
$fixtures$;

CREATE FUNCTION pg_temp.assert_create_error(
    p_case text,
    p_expected_state text,
    p_solicitante text,
    p_username text,
    p_password_hash text,
    p_club_code text,
    p_role text,
    p_km integer
)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $assert_error$
DECLARE
    v_state text;
BEGIN
    BEGIN
        PERFORM public.crear_usuario_seguro(
            p_solicitante,
            p_username,
            p_password_hash,
            p_club_code,
            p_role,
            NULL,
            NULL,
            NULL,
            NULL,
            NULL,
            p_km
        );
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    END;

    IF v_state IS DISTINCT FROM p_expected_state THEN
        RAISE EXCEPTION
            'Caso %: SQLSTATE esperado %, recibido %',
            p_case, p_expected_state, COALESCE(v_state, 'sin error');
    END IF;
END;
$assert_error$;

DO $verify_rpc_acl$
BEGIN
    IF pg_catalog.to_regprocedure(
           'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)'
       ) IS NULL
       OR pg_catalog.to_regprocedure(
           'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'
       ) IS NULL
       OR pg_catalog.to_regprocedure(
           'public.completar_formulario_seguro(bigint,boolean,text)'
       ) IS NULL
       OR pg_catalog.to_regprocedure(
           'public.gestionar_estado_usuario_seguro(text,text,text)'
       ) IS NULL
       OR pg_catalog.to_regprocedure(
           'public.eliminar_usuario_seguro(text,text)'
       ) IS NULL
       OR NOT pg_catalog.has_function_privilege(
           'service_role',
           'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon',
           'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated',
           'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)',
           'EXECUTE'
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role',
           'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon',
           'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated',
           'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon',
           'public.completar_formulario_seguro(bigint,boolean,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated',
           'public.completar_formulario_seguro(bigint,boolean,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon',
           'public.gestionar_estado_usuario_seguro(text,text,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated',
           'public.gestionar_estado_usuario_seguro(text,text,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon',
           'public.eliminar_usuario_seguro(text,text)',
           'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated',
           'public.eliminar_usuario_seguro(text,text)',
           'EXECUTE'
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role',
           'public.completar_formulario_seguro(bigint,boolean,text)',
           'EXECUTE'
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role',
           'public.gestionar_estado_usuario_seguro(text,text,text)',
           'EXECUTE'
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role',
           'public.eliminar_usuario_seguro(text,text)',
           'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'ACL de ejecucion inesperada para las RPC verificadas';
    END IF;
END;
$verify_rpc_acl$;

-- Prueba la denegacion del INSERT directo y el camino admitido por RPC
-- utilizando exactamente los permisos efectivos de service_role.
SET LOCAL ROLE service_role;
DO $service_role_tests$
DECLARE
    v_prefix text := pg_catalog.current_setting(
        'gestdevol.create_test_prefix'
    );
    v_club_a text := pg_catalog.current_setting(
        'gestdevol.create_test_club_a'
    );
    v_leader text;
    v_hash text := pg_catalog.current_setting(
        'gestdevol.create_test_hash'
    );
    v_persisted_username text;
    v_persisted_club text;
    v_persisted_role text;
    v_persisted_full_name text;
    v_persisted_email text;
    v_persisted_dni text;
    v_persisted_address text;
    v_persisted_phone text;
    v_persisted_km integer;
    v_persisted_active boolean;
    v_persisted_left_at timestamptz;
    v_form_result jsonb;
    v_completion_result jsonb;
    v_persisted_form jsonb;
    v_form_payload jsonb;
    v_form_id bigint;
    v_completed_at timestamptz;
    v_state text;
    v_denied boolean := false;
    v_admin_result jsonb;
    v_result jsonb;
BEGIN
    v_leader := v_prefix || '_leader_a';

    BEGIN
        INSERT INTO public.users (
            username, password, role, club_code, active, left_at
        )
        VALUES (
            v_prefix || '_direct_insert',
            v_hash,
            'voluntario',
            v_club_a,
            true,
            NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'service_role conserva INSERT directo sobre users';
    END IF;

    v_result := public.crear_usuario_seguro(
        v_leader,
        v_prefix || '_service_rpc',
        v_hash,
        v_club_a,
        'voluntario',
        'Fixture Alta Segura',
        'alta-segura@example.invalid',
        'TEST-ALTA-SEGURA',
        'Direccion de prueba',
        '600000000',
        0
    );

    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE
       OR v_result->'user'->>'username' IS DISTINCT FROM
          v_prefix || '_service_rpc'
       OR v_result->'user'->>'role' IS DISTINCT FROM 'voluntario'
       OR v_result->'user'->>'full_name' IS DISTINCT FROM 'Fixture Alta Segura'
       OR v_result->'user'->>'email' IS DISTINCT FROM
          'alta-segura@example.invalid'
       OR v_result->'user'->>'dni' IS DISTINCT FROM 'TEST-ALTA-SEGURA'
       OR v_result->'user'->>'address' IS DISTINCT FROM 'Direccion de prueba'
       OR v_result->'user'->>'phone' IS DISTINCT FROM '600000000'
       OR (v_result->'user'->>'km')::integer <> 0
       OR COALESCE((v_result->'user'->>'active')::boolean, false) IS NOT TRUE
       OR v_result->'user'->'left_at' IS DISTINCT FROM 'null'::jsonb
       OR v_result->'user' ? 'password'
       OR pg_catalog.strpos(
           COALESCE(v_result::text, ''), v_hash
       ) > 0 THEN
        RAISE EXCEPTION
            'La respuesta de la RPC no cumple el contrato seguro';
    END IF;

    SELECT u.username, u.club_code, u.role, u.full_name, u.email, u.dni,
           u.address, u.phone, u.km, u.active, u.left_at
    INTO v_persisted_username, v_persisted_club, v_persisted_role,
         v_persisted_full_name, v_persisted_email, v_persisted_dni,
         v_persisted_address, v_persisted_phone, v_persisted_km,
         v_persisted_active, v_persisted_left_at
    FROM public.users u
    WHERE u.username = v_prefix || '_service_rpc';
    IF v_persisted_username IS DISTINCT FROM v_prefix || '_service_rpc'
       OR v_persisted_club IS DISTINCT FROM v_club_a
       OR v_persisted_role IS DISTINCT FROM 'voluntario'
       OR v_persisted_full_name IS DISTINCT FROM 'Fixture Alta Segura'
       OR v_persisted_email IS DISTINCT FROM 'alta-segura@example.invalid'
       OR v_persisted_dni IS DISTINCT FROM 'TEST-ALTA-SEGURA'
       OR v_persisted_address IS DISTINCT FROM 'Direccion de prueba'
       OR v_persisted_phone IS DISTINCT FROM '600000000'
       OR v_persisted_km IS DISTINCT FROM 0
       OR v_persisted_active IS DISTINCT FROM true
       OR v_persisted_left_at IS NOT NULL THEN
        RAISE EXCEPTION
            'Los campos persistidos de service_role no coinciden con la respuesta';
    END IF;

    v_admin_result := public.crear_usuario_seguro(
        v_leader,
        v_prefix || '_leader_admin',
        v_hash,
        v_club_a,
        'administrador',
        NULL,
        NULL,
        NULL,
        NULL,
        NULL,
        0
    );
    IF COALESCE((v_admin_result->>'success')::boolean, false) IS NOT TRUE
       OR v_admin_result->'user'->>'role' IS DISTINCT FROM 'administrador'
       OR v_admin_result->'user'->>'club_code' IS DISTINCT FROM v_club_a THEN
        RAISE EXCEPTION
            'El lider autorizado no pudo crear administrador mediante RPC';
    END IF;

    v_form_payload := pg_catalog.jsonb_build_object(
        'username', v_prefix || '_service_rpc',
        'year', 2026,
        'month', 11,
        'asistencia', 0,
        'semanas', 0,
        'residence_address', 'Direccion de prueba',
        'residence_km', 0,
        'completado', false,
        'completado_at', NULL,
        'completado_by', NULL
    );
    v_form_result := public.guardar_formulario_con_historial(
        v_form_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_leader
    );
    IF COALESCE(v_form_result->>'id', '') = ''
       OR v_form_result->'formulario'->>'id'
          IS DISTINCT FROM v_form_result->>'id'
       OR v_form_result->'formulario'->>'username'
          IS DISTINCT FROM v_prefix || '_service_rpc' THEN
        RAISE EXCEPTION
            'La RPC de guardado no devolvio la fila persistida completa';
    END IF;
    v_form_id := (v_form_result->>'id')::bigint;

    SELECT pg_catalog.to_jsonb(f)
    INTO v_persisted_form
    FROM public.formularios f
    WHERE f.id = v_form_id;
    IF v_persisted_form IS NULL
       OR v_form_result->'formulario' IS DISTINCT FROM v_persisted_form THEN
        RAISE EXCEPTION
            'La respuesta del guardado no coincide con la fila persistida';
    END IF;

    v_completion_result := public.completar_formulario_seguro(
        v_form_id, true, v_leader
    );
    IF COALESCE(
           (v_completion_result->>'success')::boolean, false
       ) IS NOT TRUE
       OR COALESCE(
           (v_completion_result->'formulario'->>'completado')::boolean,
           false
       ) IS NOT TRUE
       OR COALESCE(
           v_completion_result->'formulario'->>'completado_by', ''
       ) <> v_leader THEN
        RAISE EXCEPTION 'No se pudo completar el formulario de prueba';
    END IF;
    v_completed_at :=
        (v_completion_result->'formulario'->>'completado_at')::timestamptz;
    IF v_completed_at IS NULL THEN
        RAISE EXCEPTION 'La RPC de completado no devolvio completado_at';
    END IF;
    v_form_payload := pg_catalog.jsonb_set(
        pg_catalog.jsonb_set(v_form_payload, '{completado}', 'true'::jsonb),
        '{completado_at}',
        pg_catalog.to_jsonb(v_completed_at)
    );
    v_form_payload := pg_catalog.jsonb_set(
        v_form_payload,
        '{completado_by}',
        pg_catalog.to_jsonb(v_leader)
    );
    v_form_result := public.guardar_formulario_con_historial(
        v_form_payload, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_leader
    );
    IF (v_form_result->>'id')::bigint IS DISTINCT FROM v_form_id THEN
        RAISE EXCEPTION 'El guardado sustituyo el id del formulario';
    END IF;
    SELECT pg_catalog.to_jsonb(f)
    INTO v_persisted_form
    FROM public.formularios f
    WHERE f.id = v_form_id;
    IF v_form_result->'formulario' IS DISTINCT FROM v_persisted_form
       OR COALESCE(
           (v_form_result->'formulario'->>'completado')::boolean, false
       ) IS NOT TRUE
       OR (v_form_result->'formulario'->>'completado_at')::timestamptz
          IS DISTINCT FROM v_completed_at
       OR v_form_result->'formulario'->>'completado_by'
          IS DISTINCT FROM v_leader THEN
        RAISE EXCEPTION
            'El guardado no conservo la fila completa ni los metadatos de completado';
    END IF;

    BEGIN
        PERFORM public.guardar_formulario_con_historial(
            pg_catalog.jsonb_build_object(
                'username', v_prefix || '_missing_form_owner',
                'year', 2026,
                'month', 11,
                'asistencia', 0,
                'semanas', 0,
                'residence_km', 0,
                'completado', false
            ),
            '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, v_leader
        );
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    END;
    IF v_state IS DISTINCT FROM 'P0002' THEN
        RAISE EXCEPTION
            'El propietario inexistente debe producir P0002, recibido %',
            COALESCE(v_state, 'sin error');
    END IF;

    v_state := NULL;
    BEGIN
        PERFORM public.guardar_formulario_con_historial(
            pg_catalog.jsonb_build_object(
                'username', v_prefix || '_service_rpc',
                'year', 2026,
                'month', 11,
                'asistencia', 0,
                'semanas', 0,
                'residence_km', 0,
                'completado', false
            ),
            '[]'::jsonb, '[]'::jsonb, '[]'::jsonb,
            v_prefix || '_inactive'
        );
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    END;
    IF v_state IS DISTINCT FROM '42501' THEN
        RAISE EXCEPTION
            'El solicitante inactivo debe producir 42501, recibido %',
            COALESCE(v_state, 'sin error');
    END IF;

    PERFORM pg_catalog.set_config(
        'gestdevol.create_test_rpc_result', v_result::text, true
    );
END;
$service_role_tests$;
RESET ROLE;

DO $business_rules$
DECLARE
    v_prefix text := pg_catalog.current_setting(
        'gestdevol.create_test_prefix'
    );
    v_club_a text := pg_catalog.current_setting(
        'gestdevol.create_test_club_a'
    );
    v_club_b text := pg_catalog.current_setting(
        'gestdevol.create_test_club_b'
    );
    v_superadmin text := pg_catalog.current_setting(
        'gestdevol.create_test_superadmin'
    );
    v_hash text := pg_catalog.current_setting(
        'gestdevol.create_test_hash'
    );
    v_result jsonb;
    v_username text;
    v_alias text;
BEGIN
    v_result := pg_catalog.current_setting(
        'gestdevol.create_test_rpc_result'
    )::jsonb;
    IF NOT COALESCE((v_result->>'success')::boolean, false)
       OR v_result->'user'->>'username' IS DISTINCT FROM
          v_prefix || '_service_rpc'
       OR v_result->'user' ? 'password'
       OR pg_catalog.strpos(v_result::text, v_hash) > 0 THEN
        RAISE EXCEPTION
            'No se confirmo el resultado de alta de service_role';
    END IF;

    -- SUPERADMIN puede crear lideres en un club real distinto del suyo.
    v_username := v_prefix || '_super_leader';
    v_result := public.crear_usuario_seguro(
        v_superadmin, v_username, v_hash, v_club_b, 'lider',
        NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE
       OR v_result->'user'->>'club_code' IS DISTINCT FROM v_club_b THEN
        RAISE EXCEPTION 'SUPERADMIN no pudo crear el lider permitido';
    END IF;

    PERFORM pg_temp.assert_create_error(
        'solicitante_inexistente', '42501', v_prefix || '_missing_actor',
        v_prefix || '_missing_actor_target', v_hash, v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'solicitante_inactivo', '42501', v_prefix || '_inactive',
        v_prefix || '_inactive_target', v_hash, v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'solicitante_de_baja', '42501', v_prefix || '_left',
        v_prefix || '_left_target', v_hash, v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'administrador_no_crea', '42501', v_prefix || '_admin',
        v_prefix || '_admin_target', v_hash, v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'voluntario_no_crea', '42501', v_prefix || '_volunteer',
        v_prefix || '_volunteer_target', v_hash, v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'lider_no_crea_otro_club', '42501', v_prefix || '_leader_a',
        v_prefix || '_other_club_target', v_hash, v_club_b,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'lider_no_crea_lider', '42501', v_prefix || '_leader_a',
        v_prefix || '_leader_role_target', v_hash, v_club_a,
        'lider', 0
    );
    PERFORM pg_temp.assert_create_error(
        'club_inexistente', 'P0002', v_superadmin,
        v_prefix || '_missing_club_target', v_hash,
        v_prefix || '_missing_club', 'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'club_reservado', '42501', v_superadmin,
        v_prefix || '_reserved_club_target', v_hash,
        'SUPERADMIN', 'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'username_superadmin_reservado', '42501',
        v_prefix || '_leader_a', 'superadmin', v_hash, v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'rol_invalido', '22023', v_prefix || '_leader_a',
        v_prefix || '_invalid_role', v_hash, v_club_a,
        'observador', 0
    );
    PERFORM pg_temp.assert_create_error(
        'hash_no_bcrypt', '22023', v_prefix || '_leader_a',
        v_prefix || '_invalid_hash', 'no-es-bcrypt', v_club_a,
        'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'username_invalido', '22023', v_prefix || '_leader_a',
        'invalid/name', v_hash, v_club_a, 'voluntario', 0
    );
    PERFORM pg_temp.assert_create_error(
        'km_negativo', '22023', v_prefix || '_leader_a',
        v_prefix || '_negative_km', v_hash, v_club_a,
        'voluntario', -1
    );

    -- Duplicado global sin distinguir mayusculas/minusculas.
    PERFORM pg_temp.assert_create_error(
        'username_case_insensitive', '23505', v_prefix || '_leader_a',
        pg_catalog.upper(v_prefix || '_service_rpc'), v_hash, v_club_a,
        'voluntario', 0
    );

    -- Dos usernames distintos que producen la misma ruta dentro del club.
    v_username := v_prefix || '_path-a';
    v_alias := pg_catalog.replace(v_username, '-', '_');
    v_result := public.crear_usuario_seguro(
        v_prefix || '_leader_a', v_username, v_hash, v_club_a,
        'voluntario', NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'No se pudo crear el primer alias normalizado';
    END IF;
    PERFORM pg_temp.assert_create_error(
        'ruta_normalizada_mismo_club', '23505', v_prefix || '_leader_a',
        v_alias, v_hash, v_club_a, 'voluntario', 0
    );

    -- La misma clave de ruta normalizada es admisible en clubes distintos.
    v_username := v_prefix || '_cross-a';
    v_alias := pg_catalog.replace(v_username, '-', '_');
    v_result := public.crear_usuario_seguro(
        v_prefix || '_leader_a', v_username, v_hash, v_club_a,
        'voluntario', NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'No se pudo crear ruta del primer club';
    END IF;
    v_result := public.crear_usuario_seguro(
        v_superadmin, v_alias, v_hash, v_club_b,
        'voluntario', NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION
            'La ruta normalizada se bloqueo indebidamente entre clubes';
    END IF;

    -- Firmas aplicadas: gestionar(solicitante, username, accion) con leave,
    -- luego eliminar(solicitante, username). Ambas operaciones son atomicas.
    v_username := v_prefix || '_retired-global';
    v_result := public.crear_usuario_seguro(
        v_prefix || '_leader_a', v_username, v_hash, v_club_a,
        'voluntario', NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'No se pudo crear el fixture de reserva';
    END IF;
    PERFORM public.gestionar_estado_usuario_seguro(
        v_prefix || '_leader_a', v_username, 'leave'
    );
    PERFORM public.eliminar_usuario_seguro(
        v_prefix || '_leader_a', v_username
    );

    IF NOT EXISTS (
        SELECT 1
        FROM public.usernames_retirados r
        WHERE r.username_lower = pg_catalog.lower(v_username)
           OR (
               r.club_path_key =
                   public.normalizar_ruta_storage(v_club_a)
               AND r.username_path_key =
                   public.normalizar_ruta_storage(v_username)
           )
    ) THEN
        RAISE EXCEPTION 'El trigger no creo la reserva permanente esperada';
    END IF;

    PERFORM pg_temp.assert_create_error(
        'username_retirado_case_otro_club', '23505',
        v_prefix || '_leader_b', pg_catalog.upper(v_username), v_hash,
        v_club_b, 'voluntario', 0
    );

    -- La reserva por alias de ruta es local al club cuando el username global
    -- es distinto; el mismo alias se admite en un club diferente.
    v_username := v_prefix || '_retired-path-a';
    v_result := public.crear_usuario_seguro(
        v_prefix || '_leader_a', v_username, v_hash, v_club_a,
        'voluntario', NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'No se pudo crear el fixture de alias retirado';
    END IF;
    PERFORM public.gestionar_estado_usuario_seguro(
        v_prefix || '_leader_a', v_username, 'leave'
    );
    PERFORM public.eliminar_usuario_seguro(
        v_prefix || '_leader_a', v_username
    );
    v_alias := pg_catalog.replace(v_username, '-', '_');
    IF pg_catalog.lower(v_alias) = pg_catalog.lower(v_username)
       OR public.normalizar_ruta_storage(v_alias) <>
          public.normalizar_ruta_storage(v_username) THEN
        RAISE EXCEPTION
            'Los fixtures de alias no separan unicidad global y ruta local';
    END IF;
    PERFORM pg_temp.assert_create_error(
        'alias_retirado_mismo_club', '23505', v_prefix || '_leader_a',
        v_alias, v_hash, v_club_a, 'voluntario', 0
    );
    v_result := public.crear_usuario_seguro(
        v_prefix || '_leader_b', v_alias, v_hash, v_club_b,
        'voluntario', NULL, NULL, NULL, NULL, NULL, 0
    );
    IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE
       OR v_result->'user'->>'username' IS DISTINCT FROM v_alias
       OR v_result->'user'->>'club_code' IS DISTINCT FROM v_club_b THEN
        RAISE EXCEPTION
            'La reserva del alias normalizado se extendio a otro club';
    END IF;
END;
$business_rules$;

DO $success$
BEGIN
    RAISE NOTICE
        'PASS: alta segura, ACL, jerarquia, reservas, guardado y metadatos verificados';
END;
$success$;

ROLLBACK;
