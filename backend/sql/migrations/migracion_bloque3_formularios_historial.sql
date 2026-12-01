BEGIN;

-- Aplicar despues de las migraciones validadas de los bloques 1 y 2 y de
-- migracion_corregir_guardado_concurrente.sql. Detener los escritores locales
-- y esperar a que terminen las transacciones en curso antes de instalarla.
-- Instalarla antes de desplegar el server.js que envia expected_updated_at.
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

DO $migracion_bloque3$
DECLARE
    v_save_function oid;
    v_completion_function oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_definition text;
    v_patched text;
    v_save_old_decl text := $old_decl$v_formulario_anterior JSONB;$old_decl$;
    v_save_new_decl text :=
        $new_decl$v_formulario_anterior JSONB;
    v_expected_updated_at TIMESTAMPTZ;$new_decl$;
    v_save_old_lock text :=
        $old_lock$    SELECT to_jsonb(f)
    INTO v_formulario_anterior
    FROM public.formularios AS f
    WHERE f.username = p_formulario->>'username'
      AND f.year = (p_formulario->>'year')::INTEGER
      AND f.month = (p_formulario->>'month')::INTEGER
    FOR UPDATE;$old_lock$;
    v_save_new_lock text :=
        $new_lock$    SELECT to_jsonb(f)
    INTO v_formulario_anterior
    FROM public.formularios AS f
    WHERE f.username = p_formulario->>'username'
      AND f.year = (p_formulario->>'year')::INTEGER
      AND f.month = (p_formulario->>'month')::INTEGER
    FOR UPDATE;

    v_expected_updated_at :=
        NULLIF(p_formulario->>'expected_updated_at', '')::TIMESTAMPTZ;
    IF (
        v_formulario_anterior IS NULL
        AND v_expected_updated_at IS NOT NULL
    ) OR (
        v_formulario_anterior IS NOT NULL
        AND (
            v_expected_updated_at IS NULL
            OR v_expected_updated_at IS DISTINCT FROM
                (v_formulario_anterior->>'updated_at')::TIMESTAMPTZ
        )
    ) THEN
        RAISE EXCEPTION 'Formulario obsoleto'
            USING ERRCODE = '40001';
    END IF;$new_lock$;
    v_save_old_insert_status text :=
        $old_insert_status$        (p_formulario->>'completado')::BOOLEAN,
        (p_formulario->>'completado_at')::TIMESTAMPTZ,
        p_formulario->>'completado_by',$old_insert_status$;
    v_save_new_insert_status text :=
        $new_insert_status$        CASE
            WHEN COALESCE(
                (p_formulario->>'completion_requested')::BOOLEAN,
                FALSE
            ) THEN (p_formulario->>'completado')::BOOLEAN
            ELSE FALSE
        END,
        CASE
            WHEN COALESCE(
                (p_formulario->>'completion_requested')::BOOLEAN,
                FALSE
            ) THEN (p_formulario->>'completado_at')::TIMESTAMPTZ
            ELSE NULL
        END,
        CASE
            WHEN COALESCE(
                (p_formulario->>'completion_requested')::BOOLEAN,
                FALSE
            ) THEN p_formulario->>'completado_by'
            ELSE NULL
        END,$new_insert_status$;
    v_save_old_update_status text :=
        $old_update_status$        completado = EXCLUDED.completado,
        completado_at = EXCLUDED.completado_at,
        completado_by = EXCLUDED.completado_by,$old_update_status$;
    v_save_new_update_status text :=
        $new_update_status$        completado = CASE
            WHEN COALESCE(
                (p_formulario->>'completion_requested')::BOOLEAN,
                FALSE
            ) THEN EXCLUDED.completado
            ELSE formularios.completado
        END,
        completado_at = CASE
            WHEN COALESCE(
                (p_formulario->>'completion_requested')::BOOLEAN,
                FALSE
            ) THEN EXCLUDED.completado_at
            ELSE formularios.completado_at
        END,
        completado_by = CASE
            WHEN COALESCE(
                (p_formulario->>'completion_requested')::BOOLEAN,
                FALSE
            ) THEN EXCLUDED.completado_by
            ELSE formularios.completado_by
        END,$new_update_status$;
    v_save_old_insert_time text :=
        $old_insert_time$        NOW()
    )
    ON CONFLICT (username, year, month)$old_insert_time$;
    v_save_new_insert_time text :=
        $new_insert_time$        clock_timestamp()
    )
    ON CONFLICT (username, year, month)$new_insert_time$;
    v_save_old_update_time text :=
        $old_update_time$        updated_at = NOW()$old_update_time$;
    v_save_new_update_time text :=
        $new_update_time$        updated_at = clock_timestamp()$new_update_time$;
    v_completion_old_time text :=
        $old_completion_time$        updated_at = NOW()$old_completion_time$;
    v_completion_new_time text :=
        $new_completion_time$        updated_at = clock_timestamp()$new_completion_time$;
    v_persisted_response text :=
        $response$'formulario', (
            SELECT pg_catalog.to_jsonb(f)
            FROM public.formularios AS f
            WHERE f.id = v_formulario_id
        )$response$;
BEGIN
    v_save_function := pg_catalog.to_regprocedure(
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'
    );
    v_completion_function := pg_catalog.to_regprocedure(
        'public.completar_formulario_seguro(bigint,boolean,text)'
    );

    IF v_save_function IS NULL OR v_completion_function IS NULL THEN
        RAISE EXCEPTION 'Faltan las RPC instaladas de guardado o completado';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = v_save_function;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], FALSE)
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_save_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_save_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_save_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'Propietario, modo, search_path o permisos inesperados en la RPC de guardado';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = v_completion_function;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], FALSE)
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_completion_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_completion_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_completion_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'Propietario, modo, search_path o permisos inesperados en la RPC de completado';
    END IF;

    v_definition := pg_catalog.pg_get_functiondef(v_save_function);
    IF pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_persisted_response, ''
           )) <> pg_catalog.length(v_persisted_response)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_old_decl, ''
           )) <> pg_catalog.length(v_save_old_decl)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_old_lock, ''
           )) <> pg_catalog.length(v_save_old_lock)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_old_insert_status, ''
           )) <> pg_catalog.length(v_save_old_insert_status)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_old_update_status, ''
           )) <> pg_catalog.length(v_save_old_update_status)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_old_insert_time, ''
           )) <> pg_catalog.length(v_save_old_insert_time)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_old_update_time, ''
           )) <> pg_catalog.length(v_save_old_update_time) THEN
        RAISE EXCEPTION
            'La definicion instalada del guardado no coincide con la version revisada';
    END IF;

    v_patched := pg_catalog.replace(
        v_definition, v_save_old_decl, v_save_new_decl
    );
    v_patched := pg_catalog.replace(
        v_patched, v_save_old_lock, v_save_new_lock
    );
    v_patched := pg_catalog.replace(
        v_patched, v_save_old_insert_status, v_save_new_insert_status
    );
    v_patched := pg_catalog.replace(
        v_patched, v_save_old_update_status, v_save_new_update_status
    );
    v_patched := pg_catalog.replace(
        v_patched, v_save_old_insert_time, v_save_new_insert_time
    );
    v_patched := pg_catalog.replace(
        v_patched, v_save_old_update_time, v_save_new_update_time
    );
    EXECUTE v_patched;

    v_definition := pg_catalog.pg_get_functiondef(v_completion_function);
    IF pg_catalog.strpos(v_definition, v_completion_old_time) = 0 THEN
        RAISE EXCEPTION
            'La definicion instalada del completado no coincide con la version revisada';
    END IF;
    EXECUTE pg_catalog.replace(
        v_definition, v_completion_old_time, v_completion_new_time
    );

    v_definition := pg_catalog.pg_get_functiondef(v_save_function);
    -- La declaracion y el bloqueo antiguos permanecen como prefijo de los nuevos.
    IF pg_catalog.strpos(v_definition, v_save_old_insert_status) > 0
       OR pg_catalog.strpos(v_definition, v_save_old_update_status) > 0
       OR pg_catalog.strpos(v_definition, v_save_old_insert_time) > 0
       OR pg_catalog.strpos(v_definition, v_save_old_update_time) > 0
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_new_decl, ''
           )) <> pg_catalog.length(v_save_new_decl)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_new_lock, ''
           )) <> pg_catalog.length(v_save_new_lock)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_new_insert_status, ''
           )) <> pg_catalog.length(v_save_new_insert_status)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_new_update_status, ''
           )) <> pg_catalog.length(v_save_new_update_status)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_new_insert_time, ''
           )) <> pg_catalog.length(v_save_new_insert_time)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_save_new_update_time, ''
           )) <> pg_catalog.length(v_save_new_update_time)
       OR pg_catalog.strpos(v_definition, v_persisted_response) = 0
       OR pg_catalog.strpos(v_definition, 'USING ERRCODE = ''40001''') = 0
       OR pg_catalog.strpos(v_definition, 'clock_timestamp()') = 0 THEN
        RAISE EXCEPTION 'La verificacion posterior de la RPC de guardado fallo';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = v_save_function;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], FALSE) THEN
        RAISE EXCEPTION
            'Propietario, modo o search_path de la RPC de guardado cambiaron';
    END IF;

    v_definition := pg_catalog.pg_get_functiondef(v_completion_function);
    IF pg_catalog.strpos(v_definition, v_completion_old_time) > 0
       OR pg_catalog.strpos(v_definition, v_completion_new_time) = 0 THEN
        RAISE EXCEPTION 'La verificacion posterior de la RPC de completado fallo';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = v_completion_function;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], FALSE) THEN
        RAISE EXCEPTION
            'Propietario, modo o search_path de la RPC de completado cambiaron';
    END IF;

    IF NOT pg_catalog.has_function_privilege(
           'service_role', v_save_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_save_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_save_function, 'EXECUTE'
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_completion_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_completion_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_completion_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION 'La ACL de las RPC cambio durante la migracion';
    END IF;
END;
$migracion_bloque3$;

COMMIT;
