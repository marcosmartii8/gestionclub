-- Pruebas transaccionales aisladas para GestDeVol 2.0.
-- Ejecutar como postgres en una unica sesion; no ejecutar por secciones.
-- No crea ni elimina objetos Storage. Los archivos ficticios solo se encolan.
BEGIN;

DO $service_role_rpc_setup$
DECLARE
    v_club text;
    v_username text;
BEGIN
    SELECT u.club_code INTO v_club
    FROM public.users u
    WHERE u.role = 'lider'
      AND u.active IS TRUE
      AND u.left_at IS NULL
      AND u.username <> 'superadmin'
      AND public.normalizar_ruta_storage(u.club_code) <>
          public.normalizar_ruta_storage('SUPERADMIN')
    ORDER BY u.club_code
    LIMIT 1;
    IF v_club IS NULL THEN
        RAISE EXCEPTION 'Falta un club de prueba con un lider activo';
    END IF;

    v_username := 'zzsr_' || pg_catalog.txid_current()::text || '_' ||
        pg_catalog.to_hex(
            pg_catalog.floor(pg_catalog.random() * 2147483647)::bigint
        ) || '_actor';
    INSERT INTO public.users (username, role, club_code, active, left_at)
    VALUES (v_username, 'voluntario', v_club, true, NULL);
    PERFORM pg_catalog.set_config(
        'gestdevol.service_role_rpc_username', v_username, true
    );
END;
$service_role_rpc_setup$;

-- Estas llamadas se ejecutan con permisos efectivos de service_role.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config(
    'gestdevol.service_role_rpc_saved',
    public.guardar_formulario_con_historial(
    pg_catalog.jsonb_build_object(
        'username', pg_catalog.current_setting(
            'gestdevol.service_role_rpc_username'
        ),
        'year', 2099,
        'month', 1,
        'asistencia', 0,
        'semanas', 0,
        'residence_address', NULL,
        'residence_km', NULL,
        'completado', false,
        'completado_at', NULL,
        'completado_by', NULL
    ),
    '[]'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    pg_catalog.current_setting('gestdevol.service_role_rpc_username')
    )::text,
    true
);
SELECT pg_catalog.set_config(
    'gestdevol.service_role_rpc_completed',
    public.completar_formulario_seguro(
    (
        pg_catalog.current_setting(
            'gestdevol.service_role_rpc_saved'
        )::jsonb->>'id'
    )::bigint,
    false,
    pg_catalog.current_setting('gestdevol.service_role_rpc_username')
    )::text,
    true
);
RESET ROLE;

DO $verify_service_role_rpc$
DECLARE
    v_saved jsonb;
    v_completed jsonb;
BEGIN
    v_saved := NULLIF(
        pg_catalog.current_setting(
            'gestdevol.service_role_rpc_saved', true
        ),
        ''
    )::jsonb;
    v_completed := NULLIF(
        pg_catalog.current_setting(
            'gestdevol.service_role_rpc_completed', true
        ),
        ''
    )::jsonb;

    IF NOT COALESCE(v_saved ? 'id', false)
       OR NOT COALESCE((v_completed->>'success')::boolean, false) THEN
        RAISE EXCEPTION
            'Las RPC de guardado/completado no funcionaron como service_role';
    END IF;
END;
$verify_service_role_rpc$;

CREATE FUNCTION pg_temp.fail_after_first_form_delete()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $injected_failure$
DECLARE
    v_second_id text;
    v_first_id text;
BEGIN
    v_second_id := pg_catalog.current_setting(
        'gestdevol.test_fail_form_id', true
    );
    v_first_id := pg_catalog.current_setting(
        'gestdevol.test_first_form_id', true
    );
    IF NULLIF(v_second_id, '') IS NOT NULL
       AND OLD.id = v_second_id::bigint
       AND NULLIF(v_first_id, '') IS NOT NULL
       AND NOT EXISTS (
           SELECT 1 FROM public.formularios f
           WHERE f.id = v_first_id::bigint
       ) THEN
        RAISE EXCEPTION 'fallo inducido tras borrar el primer formulario'
            USING ERRCODE = 'P0001';
    END IF;
    RETURN OLD;
END;
$injected_failure$;
CREATE TRIGGER trg_test_fail_after_first_form_delete
AFTER DELETE ON public.formularios
FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_after_first_form_delete();

CREATE FUNCTION pg_temp.pruebas_eliminacion_usuarios_rollback()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $tests$
DECLARE
    v_suffix text;
    v_club_a text;
    v_club_b text;
    v_leader_a text;
    v_leader_b text;
    v_superadmin text;
    v_admin text;
    v_volunteer_actor text;
    v_former_volunteer text;
    v_former_for_volunteer text;
    v_former_admin text;
    v_former_volunteer_b text;
    v_active_volunteer text;
    v_role_target text;
    v_state_target text;
    v_former_with_form text;
    v_bad_attachment_user text;
    v_leader_fixture text;
    v_reserved_probe text;
    v_same_club_alias text;
    v_cross_club_alias text;
    v_origin text;
    v_transport_path text;
    v_diet_path text;
    v_bad_path text;
    v_form_id bigint;
    v_transport_id bigint;
    v_diet_id bigint;
    v_bad_form_id bigint;
    v_before_users text[];
    v_result jsonb;
    v_sqlstate text;
    v_rejected boolean;
    v_initial_users integer;
    v_table text;
    v_role text;
    v_rel regclass;
    v_form_id_second bigint;
    v_inactive_actor text;
    v_former_actor text;
    v_active_former_volunteer text;
    v_prequeued_user text;
    v_prequeued_form_id bigint;
    v_prequeued_expense_id bigint;
    v_prequeued_path text;
    v_failure_user text;
    v_failure_form_first bigint;
    v_failure_form_second bigint;
    v_failure_expense_id bigint;
    v_failure_path text;
    v_unrelated_user text;
    v_unrelated_history_id bigint;
    v_service_form_id bigint;
BEGIN
    BEGIN
        IF NOT pg_catalog.has_function_privilege(
               'service_role',
               'public.eliminar_usuario_seguro(text,text)',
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
               'public.gestionar_estado_usuario_seguro(text,text,text)',
               'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role',
               'public.cambiar_rol_usuario_seguro(text,text,text)',
               'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role',
               'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)',
               'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role',
               'public.completar_formulario_seguro(bigint,boolean,text)',
               'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role',
               'public.eliminar_formulario_seguro(bigint)',
               'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role',
               'public.registrar_caducidad_justificante(text,bigint,text,text)',
               'EXECUTE'
           )
           OR pg_catalog.has_function_privilege(
               'anon',
               'public.gestionar_estado_usuario_seguro(text,text,text)',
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
               'public.eliminar_formulario_seguro(bigint)',
               'EXECUTE'
           )
           OR pg_catalog.has_function_privilege(
               'authenticated',
               'public.eliminar_formulario_seguro(bigint)',
               'EXECUTE'
           )
           OR pg_catalog.has_function_privilege(
               'anon',
               'public.registrar_caducidad_justificante(text,bigint,text,text)',
               'EXECUTE'
           )
           OR pg_catalog.has_function_privilege(
               'authenticated',
               'public.registrar_caducidad_justificante(text,bigint,text,text)',
               'EXECUTE'
           )
           OR pg_catalog.has_function_privilege(
               'authenticated',
               'public.cambiar_rol_usuario_seguro(text,text,text)',
               'EXECUTE'
           )
           OR pg_catalog.has_table_privilege('anon', 'public.users', 'DELETE')
           OR pg_catalog.has_table_privilege('authenticated', 'public.users', 'DELETE')
           OR pg_catalog.has_table_privilege('service_role', 'public.users', 'DELETE')
           OR pg_catalog.has_table_privilege('anon', 'public.users', 'TRUNCATE')
           OR pg_catalog.has_table_privilege('authenticated', 'public.users', 'TRIGGER')
           OR pg_catalog.has_table_privilege('service_role', 'public.users', 'TRUNCATE')
           OR pg_catalog.has_table_privilege('service_role', 'public.users', 'TRIGGER')
           OR pg_catalog.has_table_privilege('service_role', 'public.users', 'REFERENCES')
           OR pg_catalog.has_column_privilege('service_role', 'public.users', 'username', 'UPDATE')
           OR pg_catalog.has_column_privilege('service_role', 'public.users', 'club_code', 'UPDATE')
           OR pg_catalog.has_column_privilege('service_role', 'public.users', 'role', 'UPDATE')
           OR pg_catalog.has_column_privilege('service_role', 'public.users', 'active', 'UPDATE')
           OR pg_catalog.has_column_privilege('service_role', 'public.users', 'left_at', 'UPDATE')
           OR pg_catalog.has_table_privilege('service_role', 'public.users', 'UPDATE')
           OR NOT pg_catalog.has_table_privilege('service_role', 'public.users', 'SELECT')
           OR NOT pg_catalog.has_column_privilege('service_role', 'public.users', 'full_name', 'UPDATE') THEN
            RAISE EXCEPTION 'ACL efectiva no coincide con el minimo esperado'
                USING ERRCODE = 'P0001';
        END IF;

        FOREACH v_table IN ARRAY ARRAY[
            'clubs', 'users', 'formularios', 'desplazamientos',
            'gastos_transporte', 'gastos_dietas',
            'historial_correcciones', 'cola_eliminacion_justificantes',
            'usernames_retirados', 'configuracion_storage_segura'
        ]
        LOOP
            v_rel := pg_catalog.to_regclass('public.' || v_table);
            IF v_rel IS NULL THEN
                RAISE EXCEPTION 'Falta la tabla esperada public.%', v_table
                    USING ERRCODE = 'P0001';
            END IF;
            FOREACH v_role IN ARRAY ARRAY[
                'anon', 'authenticated', 'service_role'
            ]
            LOOP
                IF pg_catalog.has_table_privilege(v_role, v_rel, 'TRUNCATE')
                   OR pg_catalog.has_table_privilege(v_role, v_rel, 'TRIGGER')
                   OR pg_catalog.has_table_privilege(v_role, v_rel, 'REFERENCES') THEN
                    RAISE EXCEPTION
                        'Permiso estructural inesperado: rol %, tabla %',
                        v_role, v_rel
                        USING ERRCODE = 'P0001';
                END IF;
            END LOOP;
        END LOOP;
        FOREACH v_table IN ARRAY ARRAY['push_subscriptions']
        LOOP
            v_rel := pg_catalog.to_regclass('public.' || v_table);
            IF v_rel IS NOT NULL THEN
                FOREACH v_role IN ARRAY ARRAY[
                    'anon', 'authenticated', 'service_role'
                ]
                LOOP
                    IF pg_catalog.has_table_privilege(v_role, v_rel, 'TRUNCATE')
                       OR pg_catalog.has_table_privilege(v_role, v_rel, 'TRIGGER')
                       OR pg_catalog.has_table_privilege(v_role, v_rel, 'REFERENCES') THEN
                        RAISE EXCEPTION
                            'Permiso estructural inesperado: rol %, tabla %',
                            v_role, v_rel
                            USING ERRCODE = 'P0001';
                    END IF;
                END LOOP;
            END IF;
        END LOOP;

        IF NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = 'public.desplazamientos'::regclass
              AND a.attname = 'formulario_id'
              AND a.attnotnull
              AND NOT a.attisdropped
        ) OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = 'public.gastos_transporte'::regclass
              AND a.attname = 'formulario_id'
              AND a.attnotnull
              AND NOT a.attisdropped
        ) OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = 'public.gastos_dietas'::regclass
              AND a.attname = 'formulario_id'
              AND a.attnotnull
              AND NOT a.attisdropped
        ) THEN
            RAISE EXCEPTION 'No se aplicaron los tres NOT NULL solicitados'
                USING ERRCODE = 'P0001';
        END IF;

        IF NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.eliminar_usuario_seguro(text,text)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.gestionar_estado_usuario_seguro(text,text,text)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.cambiar_rol_usuario_seguro(text,text,text)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND NOT p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.completar_formulario_seguro(bigint,boolean,text)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND NOT p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.eliminar_formulario_seguro(bigint)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND NOT p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           )
           OR NOT EXISTS (
               SELECT 1 FROM pg_catalog.pg_proc p
               WHERE p.oid = pg_catalog.to_regprocedure(
                   'public.registrar_caducidad_justificante(text,bigint,text,text)'
               )
                 AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
                 AND NOT p.prosecdef
                 AND p.proconfig @> ARRAY['search_path=""']::text[]
           ) THEN
            RAISE EXCEPTION 'Owner/SECURITY DEFINER/search_path no validos'
                USING ERRCODE = 'P0001';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM unnest(ARRAY[
                pg_catalog.pg_get_functiondef(
                    'public.registrar_caducidad_justificante(text,bigint,text,text)'::regprocedure
                ),
                pg_catalog.pg_get_functiondef(
                    'public.eliminar_formulario_seguro(bigint)'::regprocedure
                )
            ]) AS definitions(function_def)
            WHERE pg_catalog.strpos(
                      definitions.function_def,
                      'public.configuracion_storage_segura'
                  ) = 0
               OR pg_catalog.regexp_match(
                      definitions.function_def,
                      'https://[A-Za-z0-9.-]+[.]supabase[.]co'
                  ) IS NOT NULL
        ) THEN
            RAISE EXCEPTION
                'Una RPC Storage conserva el dominio fijo o no usa la configuracion'
                USING ERRCODE = 'P0001';
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM pg_catalog.pg_constraint c
            WHERE c.contype = 'f'
              AND c.conrelid = 'public.formularios'::regclass
              AND c.confrelid = 'public.users'::regclass
              AND c.confdeltype = 'r'
              AND c.confupdtype = 'r'
              AND c.convalidated
        ) THEN
            RAISE EXCEPTION 'Falta FK RESTRICT/RESTRICT validada'
                USING ERRCODE = 'P0001';
        END IF;
        IF (
            SELECT pg_catalog.count(*)
            FROM pg_catalog.pg_constraint c
            WHERE c.contype = 'f'
              AND c.confrelid = 'public.formularios'::regclass
              AND c.conrelid IN (
                  'public.desplazamientos'::regclass,
                  'public.gastos_transporte'::regclass,
                  'public.gastos_dietas'::regclass,
                  'public.historial_correcciones'::regclass
              )
              AND c.confdeltype = 'c'
        ) <> 4 THEN
            RAISE EXCEPTION 'No se conservan las cuatro cascadas de formularios'
                USING ERRCODE = 'P0001';
        END IF;

        SELECT pg_catalog.array_agg(u.username ORDER BY u.username),
               pg_catalog.count(*)::integer
        INTO v_before_users, v_initial_users
        FROM public.users u;
        SELECT u.club_code, u.username
        INTO v_club_a, v_leader_a
        FROM public.users u
        WHERE u.role = 'lider'
          AND u.active IS TRUE
          AND u.left_at IS NULL
          AND u.username <> 'superadmin'
          AND public.normalizar_ruta_storage(u.club_code) <>
              public.normalizar_ruta_storage('SUPERADMIN')
        ORDER BY u.club_code, u.username
        LIMIT 1;
        SELECT u.club_code, u.username
        INTO v_club_b, v_leader_b
        FROM public.users u
        WHERE u.role = 'lider'
          AND u.active IS TRUE
          AND u.left_at IS NULL
          AND u.username <> 'superadmin'
          AND public.normalizar_ruta_storage(u.club_code) <>
              public.normalizar_ruta_storage('SUPERADMIN')
          AND u.club_code <> v_club_a
        ORDER BY u.club_code, u.username
        LIMIT 1;
        SELECT u.username INTO v_superadmin
        FROM public.users u
        WHERE u.username = 'superadmin'
          AND u.role = 'lider'
          AND u.club_code = 'SUPERADMIN'
          AND u.active IS TRUE
          AND u.left_at IS NULL;
        SELECT s.origen_publico INTO v_origin
        FROM public.configuracion_storage_segura s
        WHERE s.bucket = 'formularios-archivos';
        v_service_form_id := (
            pg_catalog.current_setting(
                'gestdevol.service_role_rpc_saved', true
            )::jsonb->>'id'
        )::bigint;

        IF v_club_a IS NULL OR v_club_b IS NULL
           OR v_leader_a IS NULL OR v_leader_b IS NULL
           OR v_superadmin IS NULL OR v_origin IS NULL
           OR v_service_form_id IS NULL THEN
            RAISE EXCEPTION
                'Precondicion no disponible: se requieren dos clubes, lideres y SUPERADMIN'
                USING ERRCODE = 'P0001';
        END IF;

        v_suffix := pg_catalog.txid_current()::text || '_' ||
                    pg_catalog.to_hex(
                        pg_catalog.floor(pg_catalog.random() * 2147483647)::bigint
                    );
        v_admin := 'zzrb_' || v_suffix || '_admin';
        v_volunteer_actor := 'zzrb_' || v_suffix || '_actor';
        v_former_volunteer := 'zzrb_' || v_suffix || '_former_vol';
        v_former_for_volunteer := 'zzrb_' || v_suffix || '_former_for_vol';
        v_former_admin := 'zzrb_' || v_suffix || '_former_admin';
        v_former_volunteer_b := 'zzrb_' || v_suffix || '_former_b';
        v_active_volunteer := 'zzrb_' || v_suffix || '_active';
        v_role_target := 'zzrb_' || v_suffix || '_role';
        v_state_target := 'zzrb_' || v_suffix || '_state';
        v_former_with_form := 'zzrb_' || v_suffix || '_with_form';
        v_bad_attachment_user := 'zzrb_' || v_suffix || '_bad_file';
        v_leader_fixture := 'zzrb_' || v_suffix || '_leader';
        v_reserved_probe := 'zzrb_' || v_suffix || '_reserved';
        v_inactive_actor := 'zzrb_' || v_suffix || '_inactive_actor';
        v_former_actor := 'zzrb_' || v_suffix || '_former_actor';
        v_active_former_volunteer := 'zzrb_' || v_suffix || '_active_former';
        v_prequeued_user := 'zzrb_' || v_suffix || '_prequeued';
        v_failure_user := 'zzrb_' || v_suffix || '_failure';
        v_unrelated_user := 'zzrb_' || v_suffix || '_unrelated';

        INSERT INTO public.users (username, role, club_code, active, left_at)
        VALUES
            (v_admin, 'administrador', v_club_a, true, NULL),
            (v_volunteer_actor, 'voluntario', v_club_a, true, NULL),
            (v_former_volunteer, 'voluntario', v_club_a, false, pg_catalog.now()),
            (v_former_for_volunteer, 'voluntario', v_club_a, false, pg_catalog.now()),
            (v_former_admin, 'administrador', v_club_a, false, pg_catalog.now()),
            (v_former_volunteer_b, 'voluntario', v_club_b, false, pg_catalog.now()),
            (v_active_volunteer, 'voluntario', v_club_a, true, NULL),
            (v_role_target, 'voluntario', v_club_a, true, NULL),
            (v_state_target, 'voluntario', v_club_a, true, NULL),
            (v_former_with_form, 'voluntario', v_club_a, false, pg_catalog.now()),
            (v_bad_attachment_user, 'voluntario', v_club_a, false, pg_catalog.now()),
            (v_leader_fixture, 'lider', v_club_a, false, pg_catalog.now()),
            (v_inactive_actor, 'administrador', v_club_a, false, NULL),
            (v_former_actor, 'administrador', v_club_a, true, pg_catalog.now()),
            (v_active_former_volunteer, 'voluntario', v_club_a, true, pg_catalog.now()),
            (v_prequeued_user, 'voluntario', v_club_a, false, pg_catalog.now()),
            (v_failure_user, 'voluntario', v_club_a, false, pg_catalog.now()),
            (v_unrelated_user, 'voluntario', v_club_a, true, NULL);

        -- Ambas RPC rechazan solicitantes inactivos o dados de baja tras el bloqueo.
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.guardar_formulario_con_historial(
                pg_catalog.jsonb_build_object(
                    'username',
                    pg_catalog.current_setting(
                        'gestdevol.service_role_rpc_username', true
                    ),
                    'year', 2099,
                    'month', 1,
                    'asistencia', 0,
                    'semanas', 0,
                    'residence_address', NULL,
                    'residence_km', NULL,
                    'completado', false,
                    'completado_at', NULL,
                    'completado_by', NULL
                ),
                '[]'::jsonb, '[]'::jsonb, '[]'::jsonb,
                v_inactive_actor
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'El guardado acepto un solicitante inactivo'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.guardar_formulario_con_historial(
                pg_catalog.jsonb_build_object(
                    'username',
                    pg_catalog.current_setting(
                        'gestdevol.service_role_rpc_username', true
                    ),
                    'year', 2099,
                    'month', 1,
                    'asistencia', 0,
                    'semanas', 0,
                    'residence_address', NULL,
                    'residence_km', NULL,
                    'completado', false,
                    'completado_at', NULL,
                    'completado_by', NULL
                ),
                '[]'::jsonb, '[]'::jsonb, '[]'::jsonb,
                v_former_actor
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'El guardado acepto un solicitante dado de baja'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.completar_formulario_seguro(
                v_service_form_id, false, v_inactive_actor
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Completar acepto un solicitante inactivo'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.completar_formulario_seguro(
                v_service_form_id, false, v_former_actor
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Completar acepto un solicitante dado de baja'
                USING ERRCODE = 'P0001';
        END IF;

        -- La autorizacion usa el estado actual del solicitante, no claims obsoletos.
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(
                v_inactive_actor, v_former_volunteer
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Se admitio un solicitante inactivo'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(
                v_former_actor, v_former_volunteer
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Se admitio un solicitante dado de baja'
                USING ERRCODE = 'P0001';
        END IF;

        -- Admin: borrar un ex-voluntario propio, con cascadas y cola segura.
        INSERT INTO public.formularios (username, year, month)
        VALUES (v_former_with_form, 2099, 11)
        RETURNING id INTO v_form_id;
        INSERT INTO public.formularios (username, year, month)
        VALUES (v_former_with_form, 2099, 10)
        RETURNING id INTO v_form_id_second;
        INSERT INTO public.desplazamientos (formulario_id, fecha, localidad, lugar, km)
        VALUES (v_form_id, DATE '2099-12-01', 'Fixture', 'Fixture', 1);
        v_transport_path :=
            'clubs/' || public.normalizar_ruta_storage(v_club_a) ||
            '/usuarios/' || public.normalizar_ruta_storage(v_former_with_form) ||
            '/2099/12/transporte/fixture_' || v_suffix || '.png';
        v_diet_path :=
            'clubs/' || public.normalizar_ruta_storage(v_club_a) ||
            '/usuarios/' || public.normalizar_ruta_storage(v_former_with_form) ||
            '/2099/12/dietas/fixture_' || v_suffix || '.png';
        INSERT INTO public.gastos_transporte (
            formulario_id, fecha, concepto, importe, archivo
        )
        VALUES (
            v_form_id,
            DATE '2099-12-01',
            'Fixture',
            1,
            v_origin || '/storage/v1/object/public/formularios-archivos/' ||
            v_transport_path
        )
        RETURNING id INTO v_transport_id;
        INSERT INTO public.gastos_dietas (
            formulario_id, fecha, concepto, importe, archivo
        )
        VALUES (
            v_form_id,
            DATE '2099-12-01',
            'Fixture',
            1,
            v_origin || '/storage/v1/object/public/formularios-archivos/' ||
            v_diet_path
        )
        RETURNING id INTO v_diet_id;
        INSERT INTO public.historial_correcciones (
            formulario_id, username, year, month, modificado_por,
            datos_anteriores, datos_nuevos, estado
        )
        VALUES (
            v_form_id, v_former_with_form, 2099, 11, v_admin,
            '{}'::jsonb, '{}'::jsonb, 'pendiente'
        );

        INSERT INTO public.formularios (username, year, month)
        VALUES (v_unrelated_user, 2099, 9)
        RETURNING id INTO v_bad_form_id;
        INSERT INTO public.historial_correcciones (
            formulario_id, username, year, month, modificado_por,
            datos_anteriores, datos_nuevos, estado
        )
        VALUES (
            v_bad_form_id, v_unrelated_user, 2099, 9, v_admin,
            '{}'::jsonb, '{}'::jsonb, 'pendiente'
        )
        RETURNING id INTO v_unrelated_history_id;

        v_result := public.eliminar_usuario_seguro(v_admin, v_former_with_form);
        IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE
           OR COALESCE((v_result->>'formularios_eliminados')::integer, -1) <> 2
           OR COALESCE((v_result->>'justificantes_en_cola')::integer, -1) <> 2
           OR EXISTS (
                SELECT 1 FROM public.users u
                WHERE u.username = v_former_with_form
           )
           OR NOT EXISTS (
                SELECT 1 FROM public.usernames_retirados r
                WHERE r.username = v_former_with_form
           )
           OR NOT EXISTS (
                SELECT 1 FROM public.cola_eliminacion_justificantes q
                WHERE q.categoria = 'transporte'
                  AND q.gasto_id = v_transport_id
                  AND q.storage_path = v_transport_path
           )
           OR NOT EXISTS (
                SELECT 1 FROM public.cola_eliminacion_justificantes q
                WHERE q.categoria = 'dietas'
                  AND q.gasto_id = v_diet_id
                  AND q.storage_path = v_diet_path
           )
           OR EXISTS (
                SELECT 1
                FROM (
                    SELECT g.archivo FROM public.gastos_transporte g
                    UNION ALL
                    SELECT g.archivo FROM public.gastos_dietas g
                ) referencias
                WHERE pg_catalog.split_part(
                    referencias.archivo,
                    '/storage/v1/object/public/formularios-archivos/',
                    2
                ) IN (v_transport_path, v_diet_path)
           ) THEN
            RAISE EXCEPTION
                'No se verificaron borrado atomico, cascadas, reserva o cola'
                USING ERRCODE = 'P0001';
        END IF;
        IF EXISTS (SELECT 1 FROM public.formularios f WHERE f.id IN (
               v_form_id, v_form_id_second
           ))
           OR EXISTS (
               SELECT 1 FROM public.desplazamientos d
               WHERE d.formulario_id = v_form_id
           )
           OR EXISTS (
               SELECT 1 FROM public.gastos_transporte g
               WHERE g.formulario_id = v_form_id
           )
           OR EXISTS (
               SELECT 1 FROM public.gastos_dietas g
               WHERE g.formulario_id = v_form_id
           )
           OR EXISTS (
               SELECT 1 FROM public.historial_correcciones h
               WHERE h.formulario_id = v_form_id
           ) THEN
            RAISE EXCEPTION 'Persisten hijos despues de eliminar formularios'
                USING ERRCODE = 'P0001';
        END IF;
        IF NOT EXISTS (
            SELECT 1
            FROM public.historial_correcciones h
            WHERE h.id = v_unrelated_history_id
              AND h.username = v_unrelated_user
        ) THEN
            RAISE EXCEPTION 'Se elimino historial de otro usuario'
                USING ERRCODE = 'P0001';
        END IF;
        v_result := public.eliminar_usuario_seguro(v_admin, v_former_volunteer);
        IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
            RAISE EXCEPTION 'Admin no pudo borrar ex-voluntario propio'
                USING ERRCODE = 'P0001';
        END IF;
        v_result := public.eliminar_usuario_seguro(
            v_admin, v_active_former_volunteer
        );
        IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE
           OR EXISTS (
               SELECT 1 FROM public.users u
               WHERE u.username = v_active_former_volunteer
           ) THEN
            RAISE EXCEPTION
                'Se rechazo indebidamente un ex-voluntario con active=true'
                USING ERRCODE = 'P0001';
        END IF;

        -- El trigger falla en el segundo formulario, despues de borrar el primero.
        INSERT INTO public.formularios (username, year, month)
        VALUES (v_failure_user, 2099, 8)
        RETURNING id INTO v_failure_form_first;
        INSERT INTO public.formularios (username, year, month)
        VALUES (v_failure_user, 2099, 9)
        RETURNING id INTO v_failure_form_second;
        v_failure_path :=
            'clubs/' || public.normalizar_ruta_storage(v_club_a) ||
            '/usuarios/' || public.normalizar_ruta_storage(v_failure_user) ||
            '/2099/09/transporte/failure_' || v_suffix || '.png';
        INSERT INTO public.gastos_transporte (
            formulario_id, fecha, concepto, importe, archivo
        )
        VALUES (
            v_failure_form_first,
            DATE '2099-09-01',
            'Failure fixture',
            1,
            v_origin || '/storage/v1/object/public/formularios-archivos/' ||
            v_failure_path
        )
        RETURNING id INTO v_failure_expense_id;
        INSERT INTO public.historial_correcciones (
            formulario_id, username, year, month, modificado_por,
            datos_anteriores, datos_nuevos, estado
        )
        VALUES (
            v_failure_form_first, v_failure_user, 2099, 8, v_admin,
            '{}'::jsonb, '{}'::jsonb, 'pendiente'
        );
        PERFORM pg_catalog.set_config(
            'gestdevol.test_first_form_id',
            v_failure_form_first::text,
            true
        );
        PERFORM pg_catalog.set_config(
            'gestdevol.test_fail_form_id',
            v_failure_form_second::text,
            true
        );
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(v_admin, v_failure_user);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        PERFORM pg_catalog.set_config('gestdevol.test_first_form_id', '', true);
        PERFORM pg_catalog.set_config('gestdevol.test_fail_form_id', '', true);
        IF v_sqlstate IS DISTINCT FROM 'P0001'
           OR NOT EXISTS (
               SELECT 1 FROM public.users u
               WHERE u.username = v_failure_user
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.formularios f
               WHERE f.id = v_failure_form_first
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.formularios f
               WHERE f.id = v_failure_form_second
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.gastos_transporte g
               WHERE g.id = v_failure_expense_id
                 AND g.formulario_id = v_failure_form_first
           )
           OR EXISTS (
               SELECT 1 FROM public.cola_eliminacion_justificantes q
               WHERE q.storage_path = v_failure_path
           )
           OR EXISTS (
               SELECT 1 FROM public.usernames_retirados r
               WHERE r.username = v_failure_user
           ) THEN
            RAISE EXCEPTION
                'El fallo posterior al primer formulario no revirtio todos los cambios'
                USING ERRCODE = 'P0001';
        END IF;

        -- Una ruta ya encolada no debe encolarse ni eliminarse otra vez.
        INSERT INTO public.formularios (username, year, month)
        VALUES (v_prequeued_user, 2099, 7)
        RETURNING id INTO v_prequeued_form_id;
        v_prequeued_path :=
            'clubs/' || public.normalizar_ruta_storage(v_club_a) ||
            '/usuarios/' || public.normalizar_ruta_storage(v_prequeued_user) ||
            '/2099/08/transporte/prequeued_' || v_suffix || '.png';
        INSERT INTO public.gastos_transporte (
            formulario_id, fecha, concepto, importe, archivo
        )
        VALUES (
            v_prequeued_form_id,
            DATE '2099-08-01',
            'Prequeued fixture',
            1,
            v_origin || '/storage/v1/object/public/formularios-archivos/' ||
            v_prequeued_path
        )
        RETURNING id INTO v_prequeued_expense_id;
        INSERT INTO public.cola_eliminacion_justificantes (
            categoria, gasto_id, storage_path
        )
        VALUES ('transporte', v_prequeued_expense_id, v_prequeued_path);
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(v_admin, v_prequeued_user);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514'
           OR NOT EXISTS (
               SELECT 1 FROM public.users u
               WHERE u.username = v_prequeued_user
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.formularios f
               WHERE f.id = v_prequeued_form_id
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.cola_eliminacion_justificantes q
               WHERE q.storage_path = v_prequeued_path
                 AND q.gasto_id = v_prequeued_expense_id
           ) THEN
            RAISE EXCEPTION
                'La referencia previamente encolada no se conservo de forma segura'
                USING ERRCODE = 'P0001';
        END IF;

        -- Reserva exacta, variantes de mayusculas y aliases Storage en el club.
        v_rejected := false;
        BEGIN
            INSERT INTO public.users (username, role, club_code)
            VALUES (v_former_with_form, 'voluntario', v_club_a);
        EXCEPTION WHEN SQLSTATE '23505' THEN
            v_rejected := true;
        END;
        IF NOT v_rejected THEN
            RAISE EXCEPTION 'Se reutilizo username exacto retirado'
                USING ERRCODE = 'P0001';
        END IF;

        v_rejected := false;
        BEGIN
            INSERT INTO public.users (username, role, club_code)
            VALUES (pg_catalog.upper(v_former_with_form), 'voluntario', v_club_b);
        EXCEPTION WHEN SQLSTATE '23505' THEN
            v_rejected := true;
        END;
        IF NOT v_rejected THEN
            RAISE EXCEPTION 'Se reutilizo variante de mayusculas retirada'
                USING ERRCODE = 'P0001';
        END IF;

        v_same_club_alias := pg_catalog.replace(v_former_with_form, '_', '-');
        v_rejected := false;
        BEGIN
            INSERT INTO public.users (username, role, club_code)
            VALUES (v_same_club_alias, 'voluntario', v_club_a);
        EXCEPTION WHEN SQLSTATE '23505' THEN
            v_rejected := true;
        END;
        IF NOT v_rejected THEN
            RAISE EXCEPTION 'Se reutilizo ruta normalizada retirada en el club'
                USING ERRCODE = 'P0001';
        END IF;

        -- La equivalencia de ruta retirada es por club; login sigue exacto.
        v_cross_club_alias := pg_catalog.replace(v_former_with_form, '_', '-');
        INSERT INTO public.users (username, role, club_code)
        VALUES (v_cross_club_alias, 'voluntario', v_club_b);
        v_rejected := false;
        BEGIN
            INSERT INTO public.users (username, role, club_code)
            VALUES (
                pg_catalog.replace(v_active_volunteer, '_', '-'),
                'voluntario',
                v_club_a
            );
        EXCEPTION WHEN SQLSTATE '23505' THEN
            v_rejected := true;
        END;
        IF NOT v_rejected THEN
            RAISE EXCEPTION
                'Se permitio una colision normalizada con usuario existente'
                USING ERRCODE = 'P0001';
        END IF;

        -- La jerarquia y los estados se comprueban dentro de las RPC.
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(v_admin, v_former_admin);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Administrador pudo borrar un ex-administrador'
                USING ERRCODE = 'P0001';
        END IF;

        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(
                v_admin, v_former_volunteer_b
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Administrador pudo actuar sobre otro club'
                USING ERRCODE = 'P0001';
        END IF;

        v_result := public.eliminar_usuario_seguro(
            v_leader_a, v_former_admin
        );
        IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
            RAISE EXCEPTION 'Lider no pudo borrar ex-administrador propio'
                USING ERRCODE = 'P0001';
        END IF;

        v_result := public.eliminar_usuario_seguro(
            v_superadmin, v_former_volunteer_b
        );
        IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE THEN
            RAISE EXCEPTION 'SUPERADMIN no pudo borrar ex-voluntario de otro club'
                USING ERRCODE = 'P0001';
        END IF;

        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(
                v_volunteer_actor, v_former_for_volunteer
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Voluntario pudo eliminar usuarios'
                USING ERRCODE = 'P0001';
        END IF;

        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(v_admin, v_active_volunteer);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514' THEN
            RAISE EXCEPTION 'Se admitio eliminar usuario activo'
                USING ERRCODE = 'P0001';
        END IF;

        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(v_superadmin, v_leader_fixture);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'No se protegio el lider existente'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.gestionar_estado_usuario_seguro(
                v_superadmin, v_leader_fixture, 'readmit'
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Se permitio cambiar el estado de un lider'
                USING ERRCODE = 'P0001';
        END IF;

        v_rejected := false;
        BEGIN
            INSERT INTO public.users (username, role, club_code)
            VALUES (v_reserved_probe, 'voluntario', 'SUPERADMIN');
        EXCEPTION WHEN SQLSTATE '23514' THEN
            v_rejected := true;
        END;
        IF NOT v_rejected THEN
            RAISE EXCEPTION 'Se permitio crear usuario en club reservado'
                USING ERRCODE = 'P0001';
        END IF;

        -- Un fallo de justificante debe revertir toda la eliminacion intentada.
        INSERT INTO public.formularios (username, year, month)
        VALUES (v_bad_attachment_user, 2099, 10)
        RETURNING id INTO v_bad_form_id;
        v_bad_path :=
            'clubs/invalid/usuarios/invalid/2099/11/transporte/bad_' ||
            v_suffix || '.png';
        INSERT INTO public.gastos_transporte (
            formulario_id, fecha, concepto, importe, archivo
        )
        VALUES (
            v_bad_form_id, DATE '2099-11-01', 'Bad fixture', 1,
            v_origin || '/storage/v1/object/public/formularios-archivos/' ||
            v_bad_path
        );
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.eliminar_usuario_seguro(
                v_admin, v_bad_attachment_user
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514'
           OR NOT EXISTS (
               SELECT 1 FROM public.users u
               WHERE u.username = v_bad_attachment_user
           )
           OR NOT EXISTS (
               SELECT 1 FROM public.formularios f
               WHERE f.id = v_bad_form_id
           )
           OR EXISTS (
               SELECT 1 FROM public.cola_eliminacion_justificantes q
               WHERE q.storage_path = v_bad_path
           ) THEN
            RAISE EXCEPTION 'El fallo de ruta no revirtio toda la eliminacion'
                USING ERRCODE = 'P0001';
        END IF;

        -- Transiciones de baja/readmision/acceso y cambio de rol bajo el lock.
        v_result := public.gestionar_estado_usuario_seguro(
            v_admin, v_state_target, 'leave'
        );
        IF COALESCE((v_result->>'success')::boolean, false) IS NOT TRUE
           OR NOT EXISTS (
               SELECT 1 FROM public.users u
               WHERE u.username = v_state_target AND u.left_at IS NOT NULL
           ) THEN
            RAISE EXCEPTION 'Baja segura no actualizo left_at'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.gestionar_estado_usuario_seguro(
                v_admin, v_state_target, 'leave'
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514' THEN
            RAISE EXCEPTION 'La baja duplicada no fue rechazada'
                USING ERRCODE = 'P0001';
        END IF;
        PERFORM public.gestionar_estado_usuario_seguro(
            v_admin, v_state_target, 'readmit'
        );
        IF EXISTS (
            SELECT 1 FROM public.users u
            WHERE u.username = v_state_target AND u.left_at IS NOT NULL
        ) THEN
            RAISE EXCEPTION 'Readmision no limpio left_at'
                USING ERRCODE = 'P0001';
        END IF;
        PERFORM public.gestionar_estado_usuario_seguro(
            v_admin, v_state_target, 'toggle_access'
        );
        IF (SELECT u.active FROM public.users u
            WHERE u.username = v_state_target) IS NOT FALSE THEN
            RAISE EXCEPTION 'Cambio de acceso no alterno active'
                USING ERRCODE = 'P0001';
        END IF;

        PERFORM public.cambiar_rol_usuario_seguro(
            v_leader_a, v_role_target, 'administrador'
        );
        IF (SELECT u.role FROM public.users u
            WHERE u.username = v_role_target) <> 'administrador' THEN
            RAISE EXCEPTION 'Cambio de rol autorizado no se aplico'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            PERFORM public.cambiar_rol_usuario_seguro(
                v_admin, v_state_target, 'administrador'
            );
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '42501' THEN
            RAISE EXCEPTION 'Administrador pudo cambiar roles'
                USING ERRCODE = 'P0001';
        END IF;

        v_sqlstate := NULL;
        BEGIN
            UPDATE public.formularios
            SET username = v_admin
            WHERE id = v_bad_form_id;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514'
           OR NOT EXISTS (
               SELECT 1 FROM public.formularios f
               WHERE f.id = v_bad_form_id
                 AND f.username = v_bad_attachment_user
           ) THEN
            RAISE EXCEPTION 'Se permitio reasignar propietario de formulario'
                USING ERRCODE = 'P0001';
        END IF;

        -- La inmutabilidad DB protege username y club_code ante UPDATE directo.
        v_sqlstate := NULL;
        BEGIN
            UPDATE public.users SET username = username || '_changed'
            WHERE username = v_admin;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514'
           OR NOT EXISTS (
               SELECT 1 FROM public.users u WHERE u.username = v_admin
           ) THEN
            RAISE EXCEPTION 'username no quedo protegido por trigger'
                USING ERRCODE = 'P0001';
        END IF;
        v_sqlstate := NULL;
        BEGIN
            UPDATE public.users SET club_code = v_club_b
            WHERE username = v_admin;
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        END;
        IF v_sqlstate IS DISTINCT FROM '23514'
           OR (SELECT u.club_code FROM public.users u
               WHERE u.username = v_admin) <> v_club_a THEN
            RAISE EXCEPTION 'club_code no quedo protegido por trigger'
                USING ERRCODE = 'P0001';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM unnest(v_before_users) AS before_user(username)
            LEFT JOIN public.users u ON u.username = before_user.username
            WHERE u.username IS NULL
        ) OR EXISTS (
            SELECT 1
            FROM public.formularios f
            LEFT JOIN public.users u ON u.username = f.username
            WHERE u.username IS NULL OR f.username IS NULL
        ) OR EXISTS (
            SELECT 1 FROM public.gastos_transporte g
            LEFT JOIN public.formularios f ON f.id = g.formulario_id
            WHERE g.formulario_id IS NULL OR f.id IS NULL
        ) OR EXISTS (
            SELECT 1 FROM public.gastos_dietas g
            LEFT JOIN public.formularios f ON f.id = g.formulario_id
            WHERE g.formulario_id IS NULL OR f.id IS NULL
        ) OR EXISTS (
            SELECT 1 FROM public.desplazamientos d
            LEFT JOIN public.formularios f ON f.id = d.formulario_id
            WHERE d.formulario_id IS NULL OR f.id IS NULL
        ) OR EXISTS (
            SELECT 1 FROM public.historial_correcciones h
            LEFT JOIN public.formularios f ON f.id = h.formulario_id
            WHERE h.formulario_id IS NULL OR f.id IS NULL
        ) THEN
            RAISE EXCEPTION
                'Se altero usuario inicial o aparecio una referencia huerfana'
                USING ERRCODE = 'P0001';
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'success', true,
            'usuarios_existentes_conservados', v_initial_users,
            'rpcs_como_service_role', pg_catalog.jsonb_build_object(
                'guardado',
                    (pg_catalog.current_setting(
                        'gestdevol.service_role_rpc_saved', true
                    )::jsonb) ? 'id',
                'completado',
                    COALESCE((
                        pg_catalog.current_setting(
                            'gestdevol.service_role_rpc_completed', true
                        )::jsonb->>'success'
                    )::boolean, false)
            ),
            'pruebas_permisos_jerarquia_estados', 'ok',
            'pruebas_username_reservado_y_alias', 'ok',
            'pruebas_cascadas_y_cola', 'ok',
            'pruebas_rollback_errores', 'ok',
            'varios_formularios', 'ok',
            'fallo_despues_del_primer_formulario', 'ok',
            'justificante_previamente_encolado', 'ok',
            'historial_de_otros_usuarios', 'ok',
            'usuario_dado_de_baja_con_active_true', 'ok',
            'push_subscriptions',
                CASE WHEN pg_catalog.to_regclass('public.push_subscriptions')
                     IS NULL THEN 'ausente; verificacion fuera de este esquema'
                     ELSE 'presente; validar columnas y FK antes de produccion'
                END,
            'concurrencia_real',
                'requiere pruebas HTTP multiconexion separadas'
        );
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_sqlstate = RETURNED_SQLSTATE;
        RETURN pg_catalog.jsonb_build_object(
            'success', false,
            'sqlstate', v_sqlstate,
            'error', SQLERRM
        );
    END;
END;
$tests$;

SELECT pg_temp.pruebas_eliminacion_usuarios_rollback();
ROLLBACK;
