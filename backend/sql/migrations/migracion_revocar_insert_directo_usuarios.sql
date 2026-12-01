BEGIN;

-- Operational precondition: keep the backend and all other writers stopped
-- until this transaction commits; drain in-flight transactions first.
-- Drain in-flight club and user identity transactions before the final cutover.
SELECT pg_catalog.pg_advisory_xact_lock(20261127, 2);
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

DO $preflight$
DECLARE
    v_function oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_signature text;
BEGIN
    v_signature :=
        'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)';
    v_function := pg_catalog.to_regprocedure(v_signature);
    IF v_function IS NULL THEN
        RAISE EXCEPTION
            'No se puede revocar INSERT: falta crear_usuario_seguro con la firma prevista';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc p
    WHERE p.oid = v_function;
    IF v_owner <> 'postgres'
       OR NOT v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[],
           false
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'crear_usuario_seguro no tiene owner, seguridad o permisos previstos';
    END IF;

    IF NOT pg_catalog.has_table_privilege(
        'service_role', 'public.users', 'SELECT'
    )
       OR NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'full_name', 'UPDATE'
       )
       OR NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'password', 'UPDATE'
       ) THEN
        RAISE EXCEPTION
            'Faltan permisos de lectura o edicion de perfil requeridos';
    END IF;

    IF NOT pg_catalog.has_function_privilege(
           'service_role',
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
       ) THEN
        RAISE EXCEPTION
            'La revocacion no debe continuar: faltan permisos de RPC existentes';
    END IF;
END;
$preflight$;

DO $profile_acl_preflight$
DECLARE
    v_role text;
    v_column record;
    v_profile_columns text[] := ARRAY[
        'password', 'full_name', 'email', 'dni', 'address',
        'phone', 'km', 'city', 'postal_code'
    ];
    v_profile_count integer;
    v_expected boolean;
    v_actual boolean;
BEGIN
    SELECT count(*) INTO v_profile_count
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attnum > 0 AND NOT a.attisdropped
      AND a.attname::text = ANY(v_profile_columns);
    IF v_profile_count <> pg_catalog.cardinality(v_profile_columns) THEN
        RAISE EXCEPTION
            'Falta algun campo de perfil autorizado en public.users';
    END IF;

    FOREACH v_role IN ARRAY ARRAY[
        'anon', 'authenticated', 'service_role'
    ]
    LOOP
        IF pg_catalog.has_table_privilege(
            v_role, 'public.users', 'UPDATE'
        ) THEN
            RAISE EXCEPTION
                'Se esperaba UPDATE solo por columna; privilegio de tabla presente para %',
                v_role;
        END IF;

        FOR v_column IN
            SELECT a.attname
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = 'public.users'::regclass
              AND a.attnum > 0 AND NOT a.attisdropped
        LOOP
            v_expected :=
                v_role = 'service_role'
                AND v_column.attname::text = ANY(v_profile_columns);
            v_actual := pg_catalog.has_column_privilege(
                v_role, 'public.users', v_column.attname, 'UPDATE'
            );
            IF v_actual IS DISTINCT FROM v_expected THEN
                RAISE EXCEPTION
                    'ACL UPDATE previa inesperada: rol=%, columna=%, permitido=%',
                    v_role, v_column.attname, v_actual;
            END IF;
        END LOOP;
    END LOOP;
END;
$profile_acl_preflight$;

REVOKE INSERT ON TABLE public.users
    FROM PUBLIC, anon, authenticated, service_role;

DO $revoke_column_insert$
DECLARE
    v_column record;
BEGIN
    FOR v_column IN
        SELECT a.attname
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = 'public.users'::regclass
          AND a.attnum > 0
          AND NOT a.attisdropped
    LOOP
        EXECUTE pg_catalog.format(
            'REVOKE INSERT (%I) ON TABLE public.users ' ||
            'FROM PUBLIC, anon, authenticated, service_role',
            v_column.attname
        );
    END LOOP;
END;
$revoke_column_insert$;

DO $verify$
DECLARE
    v_role text;
    v_column record;
    v_function oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
BEGIN
    FOREACH v_role IN ARRAY ARRAY[
        'anon', 'authenticated', 'service_role'
    ]
    LOOP
        IF pg_catalog.has_table_privilege(
            v_role, 'public.users', 'INSERT'
        ) THEN
            RAISE EXCEPTION 'Persiste INSERT de tabla para %', v_role;
        END IF;

        FOR v_column IN
            SELECT a.attname
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = 'public.users'::regclass
              AND a.attnum > 0
              AND NOT a.attisdropped
        LOOP
            IF pg_catalog.has_column_privilege(
                v_role, 'public.users', v_column.attname, 'INSERT'
            ) THEN
                RAISE EXCEPTION
                    'Persiste INSERT de columna %.% para %',
                    'users', v_column.attname, v_role;
            END IF;
        END LOOP;
    END LOOP;

    v_function := pg_catalog.to_regprocedure(
        'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)'
    );
    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc p
    WHERE p.oid = v_function;
    IF v_function IS NULL
       OR v_owner <> 'postgres'
       OR NOT v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[],
           false
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'crear_usuario_seguro dejo de tener permisos seguros';
    END IF;

    IF NOT pg_catalog.has_table_privilege(
        'service_role', 'public.users', 'SELECT'
    )
       OR NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'full_name', 'UPDATE'
       )
       OR NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'password', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'username', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'club_code', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'role', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'active', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'left_at', 'UPDATE'
       ) THEN
        RAISE EXCEPTION
            'Se alteraron permisos necesarios o protegidos de users';
    END IF;
END;
$verify$;

DO $verify_profile_update_acl$
DECLARE
    v_role text;
    v_column record;
    v_profile_columns text[] := ARRAY[
        'password', 'full_name', 'email', 'dni', 'address',
        'phone', 'km', 'city', 'postal_code'
    ];
    v_profile_count integer;
    v_expected boolean;
    v_actual boolean;
BEGIN
    SELECT count(*) INTO v_profile_count
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attnum > 0 AND NOT a.attisdropped
      AND a.attname::text = ANY(v_profile_columns);
    IF v_profile_count <> pg_catalog.cardinality(v_profile_columns) THEN
        RAISE EXCEPTION
            'Falta algun campo de perfil autorizado en public.users';
    END IF;

    FOREACH v_role IN ARRAY ARRAY[
        'anon', 'authenticated', 'service_role'
    ]
    LOOP
        IF pg_catalog.has_table_privilege(
            v_role, 'public.users', 'UPDATE'
        ) THEN
            RAISE EXCEPTION
                'UPDATE de tabla inesperado para %', v_role;
        END IF;

        FOR v_column IN
            SELECT a.attname
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = 'public.users'::regclass
              AND a.attnum > 0 AND NOT a.attisdropped
        LOOP
            v_expected :=
                v_role = 'service_role'
                AND v_column.attname::text = ANY(v_profile_columns);
            v_actual := pg_catalog.has_column_privilege(
                v_role, 'public.users', v_column.attname, 'UPDATE'
            );
            IF v_actual IS DISTINCT FROM v_expected THEN
                RAISE EXCEPTION
                    'ACL UPDATE final inesperada: rol=%, columna=%, permitido=%',
                    v_role, v_column.attname, v_actual;
            END IF;
        END LOOP;
    END LOOP;
END;
$verify_profile_update_acl$;

COMMIT;
