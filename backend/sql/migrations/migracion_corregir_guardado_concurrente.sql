BEGIN;

-- Operational precondition: keep the backend and all other writers stopped
-- until this transaction commits; drain in-flight transactions first.
-- Serializa el cambio con guardados, completados y eliminaciones de usuario.
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

DO $patch_guardar_formulario$
DECLARE
    v_function oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_definition text;
    v_patched text;
    v_missing_owner_old text :=
        $old$RAISE EXCEPTION 'Propietario del formulario no encontrado'
            USING ERRCODE = '23503';$old$;
    v_missing_owner_new text :=
        $new$RAISE EXCEPTION 'Propietario del formulario no encontrado'
            USING ERRCODE = 'P0002';$new$;
    v_form_old text := $old_form$'formulario', v_datos_nuevos$old_form$;
    v_form_new text :=
        $new_form$'formulario', (
            SELECT pg_catalog.to_jsonb(f)
            FROM public.formularios AS f
            WHERE f.id = v_formulario_id
        )$new_form$;
BEGIN
    v_function := pg_catalog.to_regprocedure(
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'
    );
    IF v_function IS NULL THEN
        RAISE EXCEPTION
            'Falta guardar_formulario_con_historial con la firma esperada';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc p
    WHERE p.oid = v_function;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[],
           false
       ) THEN
        RAISE EXCEPTION
            'La RPC de guardado tiene owner, modo o search_path inesperado';
    END IF;
    IF NOT pg_catalog.has_function_privilege(
           'service_role', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'La ACL de guardar_formulario_con_historial no coincide con la aplicada';
    END IF;

    v_definition := pg_catalog.pg_get_functiondef(v_function);
    IF pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_missing_owner_old, ''
           )) <> pg_catalog.length(v_missing_owner_old)
       OR pg_catalog.length(v_definition) -
           pg_catalog.length(pg_catalog.replace(
               v_definition, v_form_old, ''
           )) <> pg_catalog.length(v_form_old) THEN
        RAISE EXCEPTION
            'La definicion instalada no coincide con la version revisada; no se modifica';
    END IF;

    v_patched := pg_catalog.replace(
        v_definition,
        v_missing_owner_old,
        v_missing_owner_new
    );
    v_patched := pg_catalog.replace(
        v_patched,
        v_form_old,
        v_form_new
    );
    IF pg_catalog.strpos(v_patched, v_missing_owner_old) > 0
       OR pg_catalog.strpos(v_patched, v_form_old) > 0 THEN
        RAISE EXCEPTION 'No se aplicaron todas las sustituciones previstas';
    END IF;

    EXECUTE v_patched;

    v_definition := pg_catalog.pg_get_functiondef(v_function);
    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc p
    WHERE p.oid = v_function;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[],
           false
       )
       OR pg_catalog.strpos(v_definition, v_missing_owner_old) > 0
       OR pg_catalog.strpos(v_definition, v_form_old) > 0
       OR pg_catalog.strpos(v_definition, v_missing_owner_new) = 0
       OR pg_catalog.strpos(v_definition, v_form_new) = 0 THEN
        RAISE EXCEPTION
            'La verificacion posterior de la RPC de guardado fallo';
    END IF;

    IF NOT pg_catalog.has_function_privilege(
        'service_role', v_function, 'EXECUTE'
    )
       OR pg_catalog.has_function_privilege(
           'anon', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'La ACL final de guardar_formulario_con_historial no coincide con la aplicada';
    END IF;
END;
$patch_guardar_formulario$;

COMMIT;
