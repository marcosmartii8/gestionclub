-- GestDeVol 2.0: RPC transaccionales de usuarios y revalidacion de formularios.
-- Requiere haber aplicado migracion_integridad_eliminacion_usuarios.sql.
-- El backend aun debe adaptarse antes de activar las rutas de estado/rol.
BEGIN;

DO $preflight_optional_push$
DECLARE
    v_rel oid;
    v_owner text;
    v_kind "char";
    v_force_rls boolean;
    v_username_att smallint;
    v_users_username_att smallint;
    v_fk_count integer;
    v_fk_ok boolean;
BEGIN
    v_rel := pg_catalog.to_regclass('public.push_subscriptions');
    IF v_rel IS NOT NULL THEN
        SELECT pg_catalog.pg_get_userbyid(c.relowner),
               c.relkind,
               c.relforcerowsecurity
        INTO v_owner, v_kind, v_force_rls
        FROM pg_catalog.pg_class c
        WHERE c.oid = v_rel;
        IF v_owner <> 'postgres'
           OR v_kind NOT IN ('r', 'p')
           OR v_force_rls THEN
            RAISE EXCEPTION
                'push_subscriptions tiene owner, tipo o RLS forzado no verificado';
        END IF;

        SELECT a.attnum INTO v_username_att
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = v_rel
          AND a.attname = 'username'
          AND a.atttypid = 'text'::regtype
          AND a.attnum > 0 AND NOT a.attisdropped;
        SELECT a.attnum INTO v_users_username_att
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = 'public.users'::regclass
          AND a.attname = 'username'
          AND a.attnum > 0 AND NOT a.attisdropped;
        IF v_username_att IS NULL THEN
            RAISE EXCEPTION
                'push_subscriptions debe tener username de tipo text';
        END IF;

        SELECT count(*),
               COALESCE(pg_catalog.bool_and(
                   c.conkey = ARRAY[v_username_att]::smallint[]
                   AND c.confkey = ARRAY[v_users_username_att]::smallint[]
                   AND c.convalidated
               ), false)
        INTO v_fk_count, v_fk_ok
        FROM pg_catalog.pg_constraint c
        WHERE c.contype = 'f'
          AND c.conrelid = v_rel
          AND c.confrelid = 'public.users'::regclass;
        IF v_fk_count <> 1 OR NOT v_fk_ok THEN
            RAISE EXCEPTION
                'push_subscriptions requiere una FK simple username -> users.username';
        END IF;
    END IF;
END;
$preflight_optional_push$;

DO $revoke_optional_push_structural$
DECLARE
    v_role text;
    v_privilege text;
BEGIN
    IF pg_catalog.to_regclass('public.push_subscriptions') IS NOT NULL THEN
        EXECUTE
            'REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE ' ||
            'public.push_subscriptions FROM PUBLIC, anon, authenticated, service_role';
        FOREACH v_role IN ARRAY ARRAY[
            'anon', 'authenticated', 'service_role'
        ]
        LOOP
            FOREACH v_privilege IN ARRAY ARRAY[
                'TRUNCATE', 'TRIGGER', 'REFERENCES'
            ]
            LOOP
                IF pg_catalog.has_table_privilege(
                    v_role, 'public.push_subscriptions', v_privilege
                ) THEN
                    RAISE EXCEPTION
                        'Persiste permiso estructural % para % en push_subscriptions',
                        v_privilege, v_role;
                END IF;
            END LOOP;
        END LOOP;
    END IF;
END;
$revoke_optional_push_structural$;

-- Actualiza las validaciones Storage instaladas sin cambiar sus contratos.
DO $configure_storage_origin$
DECLARE
    v_signature text;
    v_proc oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_origin text;
    v_function_def text;
    v_old_literal text;
    v_new_expression text;
    v_init text;
    v_line_end text;
    v_declare_marker text;
    v_begin_marker text;
    v_occurrences integer;
    v_lock_start integer;
    v_lock_end integer;
    v_lock_statement text;
BEGIN
    SELECT s.origen_publico INTO v_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_origin IS NULL THEN
        RAISE EXCEPTION 'Falta el origen Storage configurado'
            USING ERRCODE = '55000';
    END IF;

    FOREACH v_signature IN ARRAY ARRAY[
        'public.registrar_caducidad_justificante(text,bigint,text,text)',
        'public.eliminar_formulario_seguro(bigint)'
    ]
    LOOP
        v_proc := pg_catalog.to_regprocedure(v_signature);
        IF v_proc IS NULL THEN
            RAISE EXCEPTION 'Falta la RPC instalada %', v_signature;
        END IF;
        SELECT pg_catalog.pg_get_userbyid(p.proowner),
               p.prosecdef,
               p.proconfig
        INTO v_owner, v_security_definer, v_config
        FROM pg_catalog.pg_proc p
        WHERE p.oid = v_proc;
        IF v_owner <> 'postgres'
           OR v_security_definer
           OR NOT COALESCE(
               v_config @> ARRAY['search_path=""']::text[], false
           ) THEN
            RAISE EXCEPTION
                'Propietario/seguridad/search_path inesperado en %',
                v_signature;
        END IF;

        v_function_def := pg_catalog.pg_get_functiondef(v_proc);
        IF v_signature =
           'public.registrar_caducidad_justificante(text,bigint,text,text)' THEN
            v_old_literal := pg_catalog.quote_literal(v_origin);
            v_new_expression := 'v_storage_origin';
        ELSE
            v_old_literal := pg_catalog.quote_literal(
                '^' || pg_catalog.replace(v_origin, '.', '[.]')
            );
            v_new_expression :=
                '(' || pg_catalog.quote_literal('^') ||
                ' || pg_catalog.replace(v_storage_origin, ' ||
                pg_catalog.quote_literal('.') || ', ' ||
                pg_catalog.quote_literal('[.]') || '))';
        END IF;

        v_occurrences :=
            (pg_catalog.length(v_function_def) -
             pg_catalog.length(
                 pg_catalog.replace(v_function_def, v_old_literal, '')
             )) / pg_catalog.length(v_old_literal);
        IF pg_catalog.strpos(v_function_def, E'\r\nDECLARE\r\n') > 0 THEN
            v_line_end := E'\r\n';
        ELSE
            v_line_end := E'\n';
        END IF;
        v_declare_marker := v_line_end || 'DECLARE' || v_line_end;
        v_begin_marker := v_line_end || 'BEGIN' || v_line_end;
        v_lock_statement := (
            pg_catalog.regexp_match(
                v_function_def,
                'PERFORM pg_catalog.pg_advisory_xact_lock[^;]*;'
            )
        )[1];
        IF v_occurrences <> 1
           OR pg_catalog.strpos(v_function_def, v_declare_marker) = 0
           OR pg_catalog.strpos(v_function_def, v_begin_marker) = 0
           OR v_lock_statement IS NULL THEN
            RAISE EXCEPTION
                'La definicion instalada de % no coincide con la estructura revisada',
                v_signature;
        END IF;

        v_function_def := pg_catalog.replace(
            v_function_def, v_old_literal, v_new_expression
        );
        v_function_def := pg_catalog.replace(
            v_function_def,
            v_declare_marker,
            v_declare_marker || '    v_storage_origin text;' || v_line_end
        );
        v_init := v_line_end
            || '    SELECT s.origen_publico INTO v_storage_origin' || v_line_end
            || '    FROM public.configuracion_storage_segura s' || v_line_end
            || '    WHERE s.bucket = ''formularios-archivos'';' || v_line_end
            || '    IF v_storage_origin IS NULL THEN' || v_line_end
            || '        RAISE EXCEPTION ''Falta el origen Storage configurado''' || v_line_end
            || '            USING ERRCODE = ''55000'';' || v_line_end
            || '    END IF;' || v_line_end;

        v_lock_start := pg_catalog.strpos(
            v_function_def, 'PERFORM pg_catalog.pg_advisory_xact_lock'
        );
        v_lock_end := 0;
        IF v_lock_start > 0 THEN
            v_lock_end := v_lock_start +
                pg_catalog.strpos(
                    pg_catalog.substr(v_function_def, v_lock_start), ';'
                ) - 1;
        END IF;
        IF v_lock_start = 0 OR v_lock_end < v_lock_start THEN
            RAISE EXCEPTION
                'No se pudo recalcular el bloqueo en la definicion modificada de %',
                v_signature;
        END IF;

        v_function_def :=
            pg_catalog.substr(v_function_def, 1, v_lock_end)
            || v_init
            || pg_catalog.substr(v_function_def, v_lock_end + 1);
        EXECUTE v_function_def;

        v_function_def := pg_catalog.pg_get_functiondef(v_proc);
        SELECT pg_catalog.pg_get_userbyid(p.proowner),
               p.prosecdef,
               p.proconfig
        INTO v_owner, v_security_definer, v_config
        FROM pg_catalog.pg_proc p
        WHERE p.oid = v_proc;
        IF pg_catalog.strpos(
               v_function_def, 'public.configuracion_storage_segura'
           ) = 0
           OR pg_catalog.strpos(v_function_def, v_origin) > 0 THEN
            RAISE EXCEPTION
                'No se pudo sustituir el origen fijo en %', v_signature;
        END IF;
        IF pg_catalog.to_regprocedure(v_signature)::oid
               IS DISTINCT FROM v_proc
           OR pg_catalog.strpos(v_function_def, v_lock_statement) = 0
           OR v_owner <> 'postgres'
           OR v_security_definer
           OR NOT COALESCE(
               v_config @> ARRAY['search_path=""']::text[], false
           ) THEN
            RAISE EXCEPTION
                'La transformacion altero firma, bloqueo o seguridad de %',
                v_signature;
        END IF;
    END LOOP;
END;
$configure_storage_origin$;

-- Reemplazos literales de las definiciones instaladas, con comprobaciones del
-- actor y propietario dentro del bloqueo.
CREATE OR REPLACE FUNCTION public.guardar_formulario_con_historial(p_formulario jsonb, p_desplazamientos jsonb, p_gastos_transporte jsonb, p_gastos_dietas jsonb, p_modificado_por text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_formulario_id BIGINT;
    v_formulario_anterior JSONB;
    v_datos_anteriores JSONB;
    v_datos_nuevos JSONB;
    v_hay_correcciones BOOLEAN := FALSE;
    v_resultado JSONB;
    v_ruta_esperada TEXT;
    v_actor_username TEXT;
    v_username_objetivo TEXT;
    v_usuario public.users%ROWTYPE;
    v_actor public.users%ROWTYPE;
    v_propietario public.users%ROWTYPE;
    v_es_superadmin BOOLEAN := FALSE;
    v_storage_origin TEXT;

    -- Gestión de justificantes caducados
    v_transporte_anterior JSONB := '[]'::JSONB;
    v_dietas_anteriores JSONB := '[]'::JSONB;
BEGIN
    -- Coordinar el guardado con la caducidad de justificantes
    PERFORM pg_catalog.pg_advisory_xact_lock(
        20261125, 1
    );
    IF p_formulario IS NULL
       OR pg_catalog.jsonb_typeof(p_formulario) <> 'object'
       OR NULLIF(pg_catalog.btrim(p_modificado_por), '') IS NULL
       OR NULLIF(pg_catalog.btrim(p_formulario->>'username'), '') IS NULL THEN
        RAISE EXCEPTION 'Formulario o solicitante no valido'
            USING ERRCODE = '22023';
    END IF;
    v_actor_username := p_modificado_por;
    v_username_objetivo := p_formulario->>'username';

    FOR v_usuario IN
        SELECT u.*
        FROM public.users u
        WHERE u.username IN (v_actor_username, v_username_objetivo)
        ORDER BY u.username
        FOR UPDATE
    LOOP
        IF v_usuario.username = v_actor_username THEN
            v_actor := v_usuario;
        END IF;
        IF v_usuario.username = v_username_objetivo THEN
            v_propietario := v_usuario;
        END IF;
    END LOOP;

    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitante no autorizado o inactivo'
            USING ERRCODE = '42501';
    END IF;
    IF v_propietario.username IS NULL THEN
        RAISE EXCEPTION 'Propietario del formulario no encontrado'
            USING ERRCODE = '23503';
    END IF;

    v_es_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = 'SUPERADMIN';
    IF v_actor.username <> v_propietario.username
       AND (
           v_actor.role NOT IN ('lider', 'administrador')
           OR (NOT v_es_superadmin
               AND v_actor.club_code <> v_propietario.club_code)
       ) THEN
        RAISE EXCEPTION 'Solicitante no autorizado para este formulario'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.origen_publico INTO v_storage_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_storage_origin IS NULL THEN
        RAISE EXCEPTION 'Falta el origen Storage configurado'
            USING ERRCODE = '55000';
    END IF;
    -- Evitar guardados simultáneos de la misma liquidación
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            (p_formulario->>'username') || ':' ||
            (p_formulario->>'year') || ':' ||
            (p_formulario->>'month'),
            0
        )
    );
    -- Recuperar y bloquear el formulario anterior
    SELECT to_jsonb(f)
    INTO v_formulario_anterior
    FROM public.formularios AS f
    WHERE f.username = p_formulario->>'username'
      AND f.year = (p_formulario->>'year')::INTEGER
      AND f.month = (p_formulario->>'month')::INTEGER
    FOR UPDATE;
       -- Recuperar el estado anterior de la liquidación
    IF v_formulario_anterior IS NOT NULL THEN
        SELECT jsonb_build_object(
            'asistencia', f.asistencia,
            'semanas', f.semanas,
            'residence_address', f.residence_address,
            'residence_km', f.residence_km,
            'completado', f.completado,
            'desplazamientos', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'fecha', d.fecha,
                    'localidad', d.localidad,
                    'lugar', d.lugar,
                    'km', d.km
                ))
                FROM public.desplazamientos d
                WHERE d.formulario_id = f.id
            ), '[]'::jsonb),
            'gastos_transporte', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'fecha', g.fecha,
                    'concepto', g.concepto,
                    'importe', g.importe,
                    'archivo', g.archivo,
'justificante_caducado_at', g.justificante_caducado_at
                ))
                FROM public.gastos_transporte g
                WHERE g.formulario_id = f.id
            ), '[]'::jsonb),
            'gastos_dietas', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'fecha', g.fecha,
                    'concepto', g.concepto,
                    'importe', g.importe,
                    'archivo', g.archivo,
'justificante_caducado_at', g.justificante_caducado_at
                ))
                FROM public.gastos_dietas g
                WHERE g.formulario_id = f.id
            ), '[]'::jsonb)
        )
        INTO v_datos_anteriores
        FROM public.formularios f
        WHERE f.id = (v_formulario_anterior->>'id')::BIGINT;
    END IF;
        -- Crear o actualizar el formulario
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
        p_formulario->>'username',
        (p_formulario->>'year')::INTEGER,
        (p_formulario->>'month')::INTEGER,
        (p_formulario->>'asistencia')::INTEGER,
        (p_formulario->>'semanas')::INTEGER,
        p_formulario->>'residence_address',
        (p_formulario->>'residence_km')::INTEGER,
        (p_formulario->>'completado')::BOOLEAN,
        (p_formulario->>'completado_at')::TIMESTAMPTZ,
        p_formulario->>'completado_by',
        '[]'::JSONB,
        '[]'::JSONB,
        '[]'::JSONB,
        NOW()
    )
    ON CONFLICT (username, year, month)
    DO UPDATE SET
        asistencia = EXCLUDED.asistencia,
        semanas = EXCLUDED.semanas,
        residence_address = EXCLUDED.residence_address,
        residence_km = EXCLUDED.residence_km,
        completado = EXCLUDED.completado,
        completado_at = EXCLUDED.completado_at,
        completado_by = EXCLUDED.completado_by,
        desplazamientos = '[]'::JSONB,
        gastos_transporte = '[]'::JSONB,
        gastos_dietas = '[]'::JSONB,
        updated_at = NOW()
    RETURNING id INTO v_formulario_id;
    -- Sustituir los desplazamientos de la liquidación
    DELETE FROM public.desplazamientos
    WHERE formulario_id = v_formulario_id;

    -- Insertar los desplazamientos actualizados
    INSERT INTO public.desplazamientos (
        formulario_id,
        fecha,
        localidad,
        lugar,
        km,
        created_at
    )
    SELECT
        v_formulario_id,
        d.fecha,
        COALESCE(d.localidad, ''),
        COALESCE(d.lugar, ''),
        COALESCE(d.km, 0),
        NOW()
    FROM jsonb_to_recordset(
        COALESCE(p_desplazamientos, '[]'::jsonb)
    ) AS d(
        fecha DATE,
        localidad TEXT,
        lugar TEXT,
        km NUMERIC
    );
    -- Bloquear los gastos originales durante el guardado
    PERFORM g.id
    FROM public.gastos_transporte g
    WHERE g.formulario_id = v_formulario_id
    ORDER BY g.id
    FOR UPDATE;

    PERFORM g.id
    FROM public.gastos_dietas g
    WHERE g.formulario_id = v_formulario_id
    ORDER BY g.id
    FOR UPDATE;
	    -- Recuperar los gastos originales y su caducidad
    SELECT COALESCE(jsonb_agg(to_jsonb(g)), '[]'::JSONB)
    INTO v_transporte_anterior
    FROM public.gastos_transporte g
    WHERE g.formulario_id = v_formulario_id;

    SELECT COALESCE(jsonb_agg(to_jsonb(g)), '[]'::JSONB)
    INTO v_dietas_anteriores
    FROM public.gastos_dietas g
    WHERE g.formulario_id = v_formulario_id;
    -- Validar los identificadores de transporte
    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(
            COALESCE(p_gastos_transporte, '[]'::JSONB)
        ) AS g(id BIGINT)
        WHERE g.id IS NOT NULL
          AND NOT EXISTS (
              SELECT 1
              FROM jsonb_array_elements(
                  v_transporte_anterior
              ) AS anterior
              WHERE (anterior->>'id')::BIGINT = g.id
          )
    ) THEN
        RAISE EXCEPTION 'Identificador de transporte no válido';
    END IF;

    -- Evitar identificadores de transporte duplicados
    IF EXISTS (
        SELECT g.id
        FROM jsonb_to_recordset(
            COALESCE(p_gastos_transporte, '[]'::JSONB)
        ) AS g(id BIGINT)
        WHERE g.id IS NOT NULL
        GROUP BY g.id
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION 'Identificador de transporte duplicado';
    END IF;
    -- Validar los identificadores de dietas
    IF EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(
            COALESCE(p_gastos_dietas, '[]'::JSONB)
        ) AS g(id BIGINT)
        WHERE g.id IS NOT NULL
          AND NOT EXISTS (
              SELECT 1
              FROM jsonb_array_elements(
                  v_dietas_anteriores
              ) AS anterior
              WHERE (anterior->>'id')::BIGINT = g.id
          )
    ) THEN
        RAISE EXCEPTION 'Identificador de dieta no válido';
    END IF;

    -- Evitar identificadores de dietas duplicados
    IF EXISTS (
        SELECT g.id
        FROM jsonb_to_recordset(
            COALESCE(p_gastos_dietas, '[]'::JSONB)
        ) AS g(id BIGINT)
        WHERE g.id IS NOT NULL
        GROUP BY g.id
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION 'Identificador de dieta duplicado';
    END IF;
    -- Impedir la reutilización de justificantes caducados
    IF EXISTS (
        SELECT 1
        FROM (
            SELECT g.archivo
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_transporte, '[]'::JSONB)
            ) AS g(archivo TEXT)

            UNION ALL

            SELECT g.archivo
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_dietas, '[]'::JSONB)
            ) AS g(archivo TEXT)
        ) AS archivos
        JOIN public.cola_eliminacion_justificantes c
          ON split_part(
              split_part(archivos.archivo, '?', 1),
              '/storage/v1/object/public/formularios-archivos/',
              2
          ) = c.storage_path
    ) THEN
        RAISE EXCEPTION
            'Un justificante ha caducado. Actualiza el formulario antes de guardarlo.';
    END IF;
    -- Comprobar que los justificantes existen en Storage
    IF EXISTS (
        SELECT 1
        FROM (
            SELECT g.archivo
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_transporte, '[]'::JSONB)
            ) AS g(archivo TEXT)

            UNION ALL

            SELECT g.archivo
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_dietas, '[]'::JSONB)
            ) AS g(archivo TEXT)
        ) AS archivos
        WHERE NULLIF(BTRIM(archivos.archivo), '') IS NOT NULL
          AND NOT EXISTS (
              SELECT 1
              FROM storage.objects s
              WHERE s.bucket_id = 'formularios-archivos'
                AND s.name = split_part(
                    archivos.archivo,
                    '/storage/v1/object/public/formularios-archivos/',
                    2
                )
          )
    ) THEN
        RAISE EXCEPTION
            'Uno de los justificantes no existe en Storage.';
    END IF;
    -- Obtener la ruta autorizada del formulario
    SELECT
        'clubs/' ||
        public.normalizar_ruta_storage(u.club_code) ||
        '/usuarios/' ||
        public.normalizar_ruta_storage(f.username) ||
        '/' || f.year::TEXT ||
        '/' || LPAD((f.month + 1)::TEXT, 2, '0') ||
        '/'
    INTO v_ruta_esperada
    FROM public.formularios f
    JOIN public.users u
        ON u.username = f.username
    WHERE f.id = v_formulario_id;

    IF v_ruta_esperada IS NULL THEN
        RAISE EXCEPTION
            'No se ha podido identificar al propietario del formulario.';
    END IF;
    -- Evitar rutas ambiguas entre clubes y usuarios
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
        RAISE EXCEPTION
            'Existe una colisión en las rutas de almacenamiento.';
    END IF;
    -- Validar la pertenencia y categoría de los justificantes
    IF EXISTS (
        SELECT 1
        FROM (
            SELECT g.archivo, 'transporte' AS categoria
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_transporte, '[]'::JSONB)
            ) AS g(archivo TEXT)

            UNION ALL

            SELECT g.archivo, 'dietas' AS categoria
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_dietas, '[]'::JSONB)
            ) AS g(archivo TEXT)
        ) AS archivos
        WHERE NULLIF(BTRIM(archivos.archivo), '') IS NOT NULL
          AND (
              split_part(
                  archivos.archivo,
                  '/storage/v1/object/public/formularios-archivos/',
                  2
              ) !~ (
                  '^' || v_ruta_esperada ||
                  archivos.categoria ||
                  '/[a-zA-Z0-9_.-]+$'
              )
              OR split_part(
    archivos.archivo,
    '/storage/v1/object/public/formularios-archivos/',
    1
) IS DISTINCT FROM
    v_storage_origin

OR split_part(
    split_part(
        archivos.archivo,
        '/storage/v1/object/public/formularios-archivos/',
        2
    ),
    '/',
    8
) IN ('.', '..')

OR archivos.archivo IS DISTINCT FROM (
    v_storage_origin ||
    '/storage/v1/object/public/formularios-archivos/' ||
    split_part(
        archivos.archivo,
        '/storage/v1/object/public/formularios-archivos/',
        2
    )
)
          )
    ) THEN
        RAISE EXCEPTION
            'El justificante no pertenece al formulario o categoría correspondiente.';
    END IF;
    -- Evitar reutilizar un justificante en varios gastos
    IF EXISTS (
        SELECT archivos.archivo
        FROM (
            SELECT g.archivo
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_transporte, '[]'::JSONB)
            ) AS g(archivo TEXT)

            UNION ALL

            SELECT g.archivo
            FROM jsonb_to_recordset(
                COALESCE(p_gastos_dietas, '[]'::JSONB)
            ) AS g(archivo TEXT)
        ) AS archivos
        WHERE NULLIF(BTRIM(archivos.archivo), '') IS NOT NULL
        GROUP BY archivos.archivo
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION
            'No se puede utilizar el mismo justificante en varios gastos.';
    END IF;
        -- Eliminar únicamente los gastos de transporte retirados
    DELETE FROM public.gastos_transporte AS anterior
    WHERE anterior.formulario_id = v_formulario_id
      AND NOT EXISTS (
          SELECT 1
          FROM jsonb_to_recordset(
              COALESCE(p_gastos_transporte, '[]'::JSONB)
          ) AS g(id BIGINT)
          WHERE g.id = anterior.id
      );
    -- Actualizar los gastos de transporte existentes
    UPDATE public.gastos_transporte AS anterior
    SET
        fecha = g.fecha,
        concepto = COALESCE(g.concepto, ''),
        importe = COALESCE(g.importe, 0),
        archivo = NULLIF(BTRIM(g.archivo), ''),
        justificante_caducado_at = CASE
            WHEN NULLIF(BTRIM(g.archivo), '') IS NULL
             AND anterior.fecha IS NOT DISTINCT FROM g.fecha
             AND anterior.concepto IS NOT DISTINCT FROM COALESCE(g.concepto, '')
             AND anterior.importe IS NOT DISTINCT FROM COALESCE(g.importe, 0)
            THEN anterior.justificante_caducado_at
            ELSE NULL
        END
    FROM jsonb_to_recordset(
        COALESCE(p_gastos_transporte, '[]'::JSONB)
    ) AS g(
        id BIGINT,
        fecha DATE,
        concepto TEXT,
        importe NUMERIC,
        archivo TEXT
    )
    WHERE anterior.id = g.id
      AND anterior.formulario_id = v_formulario_id;

    -- Insertar únicamente los gastos de transporte nuevos
    INSERT INTO public.gastos_transporte (
        formulario_id,
        fecha,
        concepto,
        importe,
        archivo,
        justificante_caducado_at,
        created_at
    )
    SELECT
        v_formulario_id,
        g.fecha,
        COALESCE(g.concepto, ''),
        COALESCE(g.importe, 0),
        NULLIF(BTRIM(g.archivo), ''),
        NULL,
        NOW()
    FROM jsonb_to_recordset(
        COALESCE(p_gastos_transporte, '[]'::JSONB)
    ) AS g(
        id BIGINT,
        fecha DATE,
        concepto TEXT,
        importe NUMERIC,
        archivo TEXT
    )
    WHERE g.id IS NULL;
       -- Eliminar únicamente los gastos de dietas retirados
    DELETE FROM public.gastos_dietas AS anterior
    WHERE anterior.formulario_id = v_formulario_id
      AND NOT EXISTS (
          SELECT 1
          FROM jsonb_to_recordset(
              COALESCE(p_gastos_dietas, '[]'::JSONB)
          ) AS g(id BIGINT)
          WHERE g.id = anterior.id
      );
    -- Actualizar los gastos de dietas existentes
    UPDATE public.gastos_dietas AS anterior
    SET
        fecha = g.fecha,
        concepto = COALESCE(g.concepto, ''),
        importe = COALESCE(g.importe, 0),
        archivo = NULLIF(BTRIM(g.archivo), ''),
        justificante_caducado_at = CASE
            WHEN NULLIF(BTRIM(g.archivo), '') IS NULL
             AND anterior.fecha IS NOT DISTINCT FROM g.fecha
             AND anterior.concepto IS NOT DISTINCT FROM COALESCE(g.concepto, '')
             AND anterior.importe IS NOT DISTINCT FROM COALESCE(g.importe, 0)
            THEN anterior.justificante_caducado_at
            ELSE NULL
        END
    FROM jsonb_to_recordset(
        COALESCE(p_gastos_dietas, '[]'::JSONB)
    ) AS g(
        id BIGINT,
        fecha DATE,
        concepto TEXT,
        importe NUMERIC,
        archivo TEXT
    )
    WHERE anterior.id = g.id
      AND anterior.formulario_id = v_formulario_id;
       -- Insertar únicamente los gastos de dietas nuevos
    INSERT INTO public.gastos_dietas (
        formulario_id,
        fecha,
        concepto,
        importe,
        archivo,
        justificante_caducado_at,
        created_at
    )
    SELECT
        v_formulario_id,
        g.fecha,
        COALESCE(g.concepto, ''),
        COALESCE(g.importe, 0),
        NULLIF(BTRIM(g.archivo), ''),
        NULL,
        NOW()
    FROM jsonb_to_recordset(
        COALESCE(p_gastos_dietas, '[]'::JSONB)
    ) AS g(
        id BIGINT,
        fecha DATE,
        concepto TEXT,
        importe NUMERIC,
        archivo TEXT
    )
    WHERE g.id IS NULL;
    -- Registrar los justificantes retirados o sustituidos
    INSERT INTO public.cola_eliminacion_justificantes (
        categoria,
        gasto_id,
        storage_path
    )
    SELECT
        anterior.categoria,
        anterior.id,
        split_part(
            anterior.archivo,
            '/storage/v1/object/public/formularios-archivos/',
            2
        )
    FROM (
        SELECT
            'transporte' AS categoria,
            (g->>'id')::BIGINT AS id,
            g->>'archivo' AS archivo
        FROM jsonb_array_elements(v_transporte_anterior) AS g

        UNION ALL

        SELECT
            'dietas' AS categoria,
            (g->>'id')::BIGINT AS id,
            g->>'archivo' AS archivo
        FROM jsonb_array_elements(v_dietas_anteriores) AS g
    ) AS anterior
    WHERE anterior.archivo IS NOT NULL

      -- Validar el dominio y la ruta del archivo anterior
      AND anterior.archivo ~ (
          '^' || pg_catalog.replace(v_storage_origin, '.', '[.]') ||
          '/storage/v1/object/public/formularios-archivos/' ||
          v_ruta_esperada ||
          anterior.categoria ||
          '/[a-zA-Z0-9_.-]+$'
      )

      AND split_part(
          split_part(
              anterior.archivo,
              '/storage/v1/object/public/formularios-archivos/',
              2
          ),
          '/',
          8
      ) NOT IN ('.', '..')

      -- Comprobar que ningún gasto conserva el justificante
      AND NOT EXISTS (
          SELECT 1
          FROM public.gastos_transporte g
          WHERE g.archivo = anterior.archivo
      )

      AND NOT EXISTS (
          SELECT 1
          FROM public.gastos_dietas g
          WHERE g.archivo = anterior.archivo
      )

    ON CONFLICT (storage_path) DO NOTHING;
    -- Validar los justificantes obligatorios
    IF EXISTS (
        SELECT 1
        FROM public.gastos_transporte
        WHERE formulario_id = v_formulario_id
          AND NULLIF(BTRIM(archivo), '') IS NULL
          AND justificante_caducado_at IS NULL
    ) OR EXISTS (
        SELECT 1
        FROM public.gastos_dietas
        WHERE formulario_id = v_formulario_id
          AND NULLIF(BTRIM(archivo), '') IS NULL
          AND justificante_caducado_at IS NULL
    ) THEN
        UPDATE public.formularios
        SET completado = FALSE,
            completado_at = NULL,
            completado_by = NULL
        WHERE id = v_formulario_id;
    END IF;
    -- Preparar el estado nuevo para el historial
    SELECT jsonb_build_object(
        'asistencia', f.asistencia,
        'semanas', f.semanas,
        'residence_address', f.residence_address,
        'residence_km', f.residence_km,
        'completado', f.completado,
        'desplazamientos', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'fecha', d.fecha,
        'localidad', d.localidad,
        'lugar', d.lugar,
        'km', d.km
    ))
    FROM public.desplazamientos d
    WHERE d.formulario_id = f.id
), '[]'::jsonb),

'gastos_transporte', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'fecha', g.fecha,
        'concepto', g.concepto,
        'importe', g.importe,
        'archivo', g.archivo,
'justificante_caducado_at', g.justificante_caducado_at
    ))
    FROM public.gastos_transporte g
    WHERE g.formulario_id = f.id
), '[]'::jsonb),

'gastos_dietas', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'fecha', g.fecha,
        'concepto', g.concepto,
        'importe', g.importe,
        'archivo', g.archivo,
'justificante_caducado_at', g.justificante_caducado_at
    ))
    FROM public.gastos_dietas g
    WHERE g.formulario_id = f.id
), '[]'::jsonb)
    )
    INTO v_datos_nuevos
    FROM public.formularios f
    WHERE f.id = v_formulario_id;
        -- Comparar los datos generales y los registros,
    -- independientemente del orden de las listas
    SELECT
        v_datos_anteriores IS NOT NULL
        AND (
            (v_datos_anteriores - 'desplazamientos'
                                 - 'gastos_transporte'
                                 - 'gastos_dietas')
            IS DISTINCT FROM
            (v_datos_nuevos - 'desplazamientos'
                            - 'gastos_transporte'
                            - 'gastos_dietas')

            OR (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_anteriores->'desplazamientos'
                ) AS x(valor)
            ) IS DISTINCT FROM (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_nuevos->'desplazamientos'
                ) AS x(valor)
            )

            OR (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_anteriores->'gastos_transporte'
                ) AS x(valor)
            ) IS DISTINCT FROM (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_nuevos->'gastos_transporte'
                ) AS x(valor)
            )

            OR (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_anteriores->'gastos_dietas'
                ) AS x(valor)
            ) IS DISTINCT FROM (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_nuevos->'gastos_dietas'
                ) AS x(valor)
            )
        )
    INTO v_hay_correcciones;
    -- Registrar únicamente las modificaciones reales
    IF v_hay_correcciones THEN
        INSERT INTO public.historial_correcciones (
            formulario_id,
            username,
            year,
            month,
            modificado_por,
            datos_anteriores,
            datos_nuevos,
            estado
        )
        VALUES (
            v_formulario_id,
            p_formulario->>'username',
            (p_formulario->>'year')::INTEGER,
            (p_formulario->>'month')::INTEGER,
            p_modificado_por,
            v_datos_anteriores,
            v_datos_nuevos,
            'pendiente'
        );
    END IF;
    -- Preparar el resultado del guardado
    v_resultado := jsonb_build_object(
        'id', v_formulario_id,
        'correccion_registrada', v_hay_correcciones,
        'formulario', v_datos_nuevos
    );
    RETURN v_resultado;
END;
$function$;

CREATE OR REPLACE FUNCTION public.completar_formulario_seguro(p_formulario_id bigint, p_completado boolean, p_modificado_por text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_transporte_pendiente BIGINT;
    v_dietas_pendientes BIGINT;
    v_formulario JSONB;
    v_actor_username TEXT;
    v_username_objetivo TEXT;
    v_usuario public.users%ROWTYPE;
    v_actor public.users%ROWTYPE;
    v_propietario public.users%ROWTYPE;
    v_es_superadmin BOOLEAN := FALSE;
BEGIN
    -- Compartir bloqueo con guardado, caducidad y eliminación.
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    -- Validar parámetros.
    IF p_completado IS NULL THEN
        RAISE EXCEPTION 'Estado de completado no válido';
    END IF;

    IF NULLIF(BTRIM(p_modificado_por), '') IS NULL THEN
        RAISE EXCEPTION 'Usuario modificador no válido';
    END IF;

    -- Bloquear el formulario durante la operación.
    v_actor_username := p_modificado_por;
    SELECT f.username INTO v_username_objetivo
    FROM public.formularios f
    WHERE f.id = p_formulario_id;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'success', FALSE,
            'codigo', 'FORMULARIO_NO_ENCONTRADO'
        );
    END IF;

    FOR v_usuario IN
        SELECT u.*
        FROM public.users u
        WHERE u.username IN (v_actor_username, v_username_objetivo)
        ORDER BY u.username
        FOR UPDATE
    LOOP
        IF v_usuario.username = v_actor_username THEN
            v_actor := v_usuario;
        END IF;
        IF v_usuario.username = v_username_objetivo THEN
            v_propietario := v_usuario;
        END IF;
    END LOOP;

    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitante no autorizado o inactivo'
            USING ERRCODE = '42501';
    END IF;
    IF v_propietario.username IS NULL THEN
        RETURN pg_catalog.jsonb_build_object(
            'success', FALSE,
            'codigo', 'FORMULARIO_NO_ENCONTRADO'
        );
    END IF;

    v_es_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = 'SUPERADMIN';
    IF v_actor.username <> v_propietario.username
       AND (
           v_actor.role NOT IN ('lider', 'administrador')
           OR (NOT v_es_superadmin
               AND v_actor.club_code <> v_propietario.club_code)
       ) THEN
        RAISE EXCEPTION 'Solicitante no autorizado para este formulario'
            USING ERRCODE = '42501';
    END IF;
    PERFORM id
    FROM public.formularios
    WHERE id = p_formulario_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'success', FALSE,
            'codigo', 'FORMULARIO_NO_ENCONTRADO'
        );
    END IF;

    -- Comprobar justificantes al marcar como completado.
    IF p_completado THEN

        SELECT COUNT(*)
        INTO v_transporte_pendiente
        FROM public.gastos_transporte
        WHERE formulario_id = p_formulario_id
          AND NULLIF(BTRIM(archivo), '') IS NULL
          AND justificante_caducado_at IS NULL;

        SELECT COUNT(*)
        INTO v_dietas_pendientes
        FROM public.gastos_dietas
        WHERE formulario_id = p_formulario_id
          AND NULLIF(BTRIM(archivo), '') IS NULL
          AND justificante_caducado_at IS NULL;

        IF v_transporte_pendiente > 0
           OR v_dietas_pendientes > 0 THEN

            RETURN jsonb_build_object(
                'success', FALSE,
                'codigo', 'JUSTIFICANTES_PENDIENTES',
                'transporte_pendiente', v_transporte_pendiente,
                'dietas_pendientes', v_dietas_pendientes
            );

        END IF;
    END IF;

    -- Actualizar el estado dentro de la misma transacción.
    UPDATE public.formularios AS f
    SET
        completado = p_completado,
        completado_at = CASE
            WHEN p_completado THEN NOW()
            ELSE NULL
        END,
        completado_by = CASE
            WHEN p_completado THEN p_modificado_por
            ELSE NULL
        END,
        updated_at = NOW()
    WHERE f.id = p_formulario_id
    RETURNING jsonb_build_object(
        'username', f.username,
        'year', f.year,
        'month', f.month,
        'completado', f.completado,
        'completado_at', f.completado_at,
        'completado_by', f.completado_by
    )
    INTO v_formulario;

    RETURN jsonb_build_object(
        'success', TRUE,
        'formulario', v_formulario
    );
END;
$function$;

CREATE FUNCTION public.eliminar_usuario_seguro(
    p_solicitante text,
    p_username text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_usuario public.users%ROWTYPE;
    v_actor public.users%ROWTYPE;
    v_objetivo public.users%ROWTYPE;
    v_es_superadmin boolean := false;
    v_club_reservado text := 'SUPERADMIN';
    v_storage_origin text;
    v_expire_def text;
    v_delete_def text;
    v_form_id bigint;
    v_lock_id bigint;
    v_formularios_eliminados integer := 0;
    v_justificantes_en_cola integer := 0;
    v_archivos jsonb := '[]'::jsonb;
    v_archivo record;
    v_referencias bigint;
    v_referencias_validas boolean;
    v_push_rel oid;
    v_push_username_att smallint;
    v_push_username_type oid;
    v_users_username_att smallint;
    v_push_fk_count integer;
    v_push_fk_ok boolean;
    v_deleted integer;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    IF p_solicitante IS NULL OR p_username IS NULL
       OR p_solicitante = '' OR p_username = ''
       OR p_solicitante <> pg_catalog.btrim(p_solicitante)
       OR p_username <> pg_catalog.btrim(p_username) THEN
        RAISE EXCEPTION 'Solicitante o username no valido'
            USING ERRCODE = '22023';
    END IF;

    FOR v_usuario IN
        SELECT u.*
        FROM public.users u
        WHERE u.username IN (p_solicitante, p_username)
        ORDER BY u.username
        FOR UPDATE
    LOOP
        IF v_usuario.username = p_solicitante THEN
            v_actor := v_usuario;
        END IF;
        IF v_usuario.username = p_username THEN
            v_objetivo := v_usuario;
        END IF;
    END LOOP;

    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM true
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitante no autorizado o inactivo'
            USING ERRCODE = '42501';
    END IF;
    IF v_objetivo.username IS NULL THEN
        RAISE EXCEPTION 'Usuario no encontrado' USING ERRCODE = 'P0002';
    END IF;
    IF p_solicitante = p_username THEN
        RAISE EXCEPTION 'No se permite la autoeliminacion'
            USING ERRCODE = '42501';
    END IF;
    IF v_objetivo.left_at IS NULL THEN
        RAISE EXCEPTION 'Solo se pueden eliminar usuarios dados de baja'
            USING ERRCODE = '23514';
    END IF;
    IF lower(v_objetivo.username) = 'superadmin'
       OR v_objetivo.role = 'lider'
       OR public.normalizar_ruta_storage(v_objetivo.club_code) =
          public.normalizar_ruta_storage(v_club_reservado)
       OR v_objetivo.role NOT IN ('administrador', 'voluntario') THEN
        RAISE EXCEPTION 'Usuario protegido frente a eliminacion'
            USING ERRCODE = '42501';
    END IF;

    v_es_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = v_club_reservado;
    IF NOT v_es_superadmin THEN
        IF v_actor.role = 'lider' THEN
            IF v_objetivo.role NOT IN ('administrador', 'voluntario')
               OR v_actor.club_code <> v_objetivo.club_code THEN
                RAISE EXCEPTION 'No autorizado para este usuario'
                    USING ERRCODE = '42501';
            END IF;
        ELSIF v_actor.role = 'administrador' THEN
            IF v_objetivo.role <> 'voluntario'
               OR v_actor.club_code <> v_objetivo.club_code THEN
                RAISE EXCEPTION 'No autorizado para este usuario'
                    USING ERRCODE = '42501';
            END IF;
        ELSE
            RAISE EXCEPTION 'Los voluntarios no pueden eliminar usuarios'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    IF v_objetivo.role NOT IN ('administrador', 'voluntario') THEN
        RAISE EXCEPTION 'Rol destinatario no admitido'
            USING ERRCODE = '42501';
    END IF;

    -- Evitar borrar historiales push automaticamente; cualquier FK requiere
    -- una decision de retencion antes de habilitar la eliminacion.
    IF EXISTS (
           SELECT 1
           FROM pg_catalog.pg_constraint c
           WHERE c.contype = 'f'
             AND c.conrelid =
                 pg_catalog.to_regclass('public.push_reminder_log')
             AND c.confrelid = 'public.users'::regclass
       ) THEN
        RAISE EXCEPTION
            'push_reminder_log referencia users; falta decidir su retencion'
            USING ERRCODE = '55000';
    END IF;

    -- Rechazar referencias desconocidas hacia users en vez de cascadas sorpresa.
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint c
        WHERE c.contype = 'f'
          AND c.confrelid = 'public.users'::regclass
          AND c.conrelid <> 'public.formularios'::regclass
          AND c.conrelid IS DISTINCT FROM
              pg_catalog.to_regclass('public.push_subscriptions')
          AND c.conrelid IS DISTINCT FROM
              pg_catalog.to_regclass('public.push_reminder_log')
    ) THEN
        RAISE EXCEPTION 'Existe una FK entrante no revisada hacia users'
            USING ERRCODE = '55000';
    END IF;

    SELECT s.origen_publico INTO v_storage_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_storage_origin IS NULL THEN
        RAISE EXCEPTION 'Falta el origen Storage configurado'
            USING ERRCODE = '55000';
    END IF;
    v_expire_def := pg_catalog.pg_get_functiondef(
        'public.registrar_caducidad_justificante(text,bigint,text,text)'::regprocedure
    );
    v_delete_def := pg_catalog.pg_get_functiondef(
        'public.eliminar_formulario_seguro(bigint)'::regprocedure
    );
    IF pg_catalog.strpos(
           v_expire_def, 'public.configuracion_storage_segura'
       ) = 0
       OR pg_catalog.strpos(
           v_delete_def, 'public.configuracion_storage_segura'
       ) = 0
       OR pg_catalog.strpos(v_expire_def, 'v_storage_origin') = 0
       OR pg_catalog.strpos(v_delete_def, 'v_storage_origin') = 0
       OR pg_catalog.regexp_match(
           v_expire_def,
           'https://[A-Za-z0-9.-]+[.]supabase[.]co'
       ) IS NOT NULL
       OR pg_catalog.regexp_match(
           v_delete_def,
           'https://[A-Za-z0-9.-]+[.]supabase[.]co'
       ) IS NOT NULL THEN
        RAISE EXCEPTION
            'Las RPC de Storage no usan exclusivamente el origen configurado'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.desplazamientos d
        WHERE d.formulario_id IS NULL
        UNION ALL
        SELECT 1 FROM public.gastos_transporte g
        WHERE g.formulario_id IS NULL
        UNION ALL
        SELECT 1 FROM public.gastos_dietas g
        WHERE g.formulario_id IS NULL
        UNION ALL
        SELECT 1 FROM public.historial_correcciones h
        WHERE h.formulario_id IS NULL
    ) THEN
        RAISE EXCEPTION
            'Hay filas sin formulario asociado; eliminar usuarios queda bloqueado'
            USING ERRCODE = '55000';
    END IF;

    -- Bloquear formularios e hijos en orden determinista antes del snapshot.
    FOR v_lock_id IN
        SELECT f.id
        FROM public.formularios f
        WHERE f.username = p_username
        ORDER BY f.id
        FOR UPDATE
    LOOP
        NULL;
    END LOOP;
    FOR v_lock_id IN
        SELECT g.id FROM public.desplazamientos g
        JOIN public.formularios f ON f.id = g.formulario_id
        WHERE f.username = p_username ORDER BY g.id FOR UPDATE
    LOOP
        NULL;
    END LOOP;
    FOR v_lock_id IN
        SELECT g.id FROM public.gastos_transporte g
        JOIN public.formularios f ON f.id = g.formulario_id
        WHERE f.username = p_username ORDER BY g.id FOR UPDATE
    LOOP
        NULL;
    END LOOP;
    FOR v_lock_id IN
        SELECT g.id FROM public.gastos_dietas g
        JOIN public.formularios f ON f.id = g.formulario_id
        WHERE f.username = p_username ORDER BY g.id FOR UPDATE
    LOOP
        NULL;
    END LOOP;
    FOR v_lock_id IN
        SELECT h.id FROM public.historial_correcciones h
        JOIN public.formularios f ON f.id = h.formulario_id
        WHERE f.username = p_username ORDER BY h.id FOR UPDATE
    LOOP
        NULL;
    END LOOP;

    SELECT pg_catalog.count(*) INTO v_formularios_eliminados
    FROM public.formularios f WHERE f.username = p_username;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'formulario_id', a.formulario_id,
            'categoria', a.categoria,
            'gasto_id', a.gasto_id,
            'archivo', a.archivo,
            'storage_path', pg_catalog.split_part(
                a.archivo,
                '/storage/v1/object/public/formularios-archivos/',
                2
            ),
            'year', a.year,
            'month', a.month
        )),
        '[]'::jsonb
    )
    INTO v_archivos
    FROM (
        SELECT f.id AS formulario_id, 'transporte'::text AS categoria,
               g.id AS gasto_id, g.archivo, f.year, f.month
        FROM public.formularios f
        JOIN public.gastos_transporte g ON g.formulario_id = f.id
        WHERE f.username = p_username
          AND g.archivo IS NOT NULL
        UNION ALL
        SELECT f.id, 'dietas'::text, g.id, g.archivo, f.year, f.month
        FROM public.formularios f
        JOIN public.gastos_dietas g ON g.formulario_id = f.id
        WHERE f.username = p_username
          AND g.archivo IS NOT NULL
    ) a;

    -- Validar todas las rutas antes de borrar el primer formulario.
    FOR v_archivo IN
        SELECT * FROM pg_catalog.jsonb_to_recordset(v_archivos) AS x(
            formulario_id bigint,
            categoria text,
            gasto_id bigint,
            archivo text,
            storage_path text,
            year integer,
            month integer
        )
    LOOP
        IF v_archivo.archivo IS DISTINCT FROM
             v_storage_origin ||
             '/storage/v1/object/public/formularios-archivos/' ||
             v_archivo.storage_path
           OR v_archivo.categoria NOT IN ('transporte', 'dietas')
           OR v_archivo.storage_path !~ (
               '^clubs/' ||
               public.normalizar_ruta_storage(v_objetivo.club_code) ||
               '/usuarios/' ||
               public.normalizar_ruta_storage(v_objetivo.username) ||
               '/' || v_archivo.year::text ||
               '/' || pg_catalog.lpad((v_archivo.month + 1)::text, 2, '0') ||
               '/' || v_archivo.categoria ||
               '/[A-Za-z0-9_.-]+$'
           )
           OR pg_catalog.split_part(v_archivo.storage_path, '/', 8)
                IN ('.', '..') THEN
            RAISE EXCEPTION
                'Justificante no valido; se revierte la eliminacion'
                USING ERRCODE = '23514';
        END IF;
        IF EXISTS (
            SELECT 1
            FROM public.cola_eliminacion_justificantes q
            WHERE q.storage_path = v_archivo.storage_path
        ) THEN
            RAISE EXCEPTION
                'El justificante ya esta en cola y no puede reutilizarse'
                USING ERRCODE = '23514';
        END IF;
    END LOOP;

    -- Si push_subscriptions existe, solo se admite el esquema username text.
    v_push_rel := pg_catalog.to_regclass('public.push_subscriptions');
    IF v_push_rel IS NOT NULL THEN
        SELECT a.attnum, a.atttypid INTO v_push_username_att, v_push_username_type
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = v_push_rel
          AND a.attname = 'username'
          AND a.attnum > 0 AND NOT a.attisdropped;
        IF v_push_username_att IS NULL OR v_push_username_type <> 'text'::regtype THEN
            RAISE EXCEPTION
                'push_subscriptions existe con esquema no verificado'
                USING ERRCODE = '55000';
        END IF;
        SELECT a.attnum INTO v_users_username_att
        FROM pg_catalog.pg_attribute a
        WHERE a.attrelid = 'public.users'::regclass
          AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;
        SELECT count(*),
               COALESCE(pg_catalog.bool_and(
                   c.conkey = ARRAY[v_push_username_att]::smallint[]
                   AND c.confkey = ARRAY[v_users_username_att]::smallint[]
                   AND c.convalidated
               ), false)
        INTO v_push_fk_count, v_push_fk_ok
        FROM pg_catalog.pg_constraint c
        WHERE c.contype = 'f'
          AND c.conrelid = v_push_rel
          AND c.confrelid = 'public.users'::regclass;
        IF v_push_fk_count <> 1 OR NOT v_push_fk_ok THEN
            RAISE EXCEPTION
                'FK de push_subscriptions no verificada; revisar antes de eliminar'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    FOR v_form_id IN
        SELECT f.id
        FROM public.formularios f
        WHERE f.username = p_username
        ORDER BY f.id
    LOOP
        IF NOT public.eliminar_formulario_seguro(v_form_id) THEN
            RAISE EXCEPTION 'No se pudo eliminar formulario %', v_form_id
                USING ERRCODE = '23514';
        END IF;
    END LOOP;

    -- Cada archivo debe estar en cola o conservar referencias todas validas.
    FOR v_archivo IN
        SELECT DISTINCT x.archivo, x.storage_path
        FROM pg_catalog.jsonb_to_recordset(v_archivos) AS x(
            archivo text, storage_path text
        )
        ORDER BY x.storage_path
    LOOP
        IF EXISTS (
            SELECT 1
            FROM public.cola_eliminacion_justificantes q
            WHERE q.storage_path = v_archivo.storage_path
              AND NOT EXISTS (
                  SELECT 1
                  FROM pg_catalog.jsonb_to_recordset(v_archivos) AS expected(
                      storage_path text,
                      categoria text,
                      gasto_id bigint
                  )
                  WHERE expected.storage_path = q.storage_path
                    AND expected.categoria = q.categoria
                    AND expected.gasto_id = q.gasto_id
              )
        ) THEN
            RAISE EXCEPTION
                'La cola no corresponde a una referencia del snapshot: %',
                v_archivo.storage_path
                USING ERRCODE = '23514';
        END IF;
        SELECT pg_catalog.count(*),
               COALESCE(pg_catalog.bool_and(
                   u.username IS NOT NULL
                   AND f.id IS NOT NULL
                   AND r.archivo = v_storage_origin ||
                       '/storage/v1/object/public/formularios-archivos/' ||
                       pg_catalog.split_part(
                           r.archivo,
                           '/storage/v1/object/public/formularios-archivos/',
                           2
                       )
                   AND pg_catalog.split_part(
                           r.archivo,
                           '/storage/v1/object/public/formularios-archivos/',
                           2
                       ) ~ (
                           '^clubs/' ||
                           public.normalizar_ruta_storage(u.club_code) ||
                           '/usuarios/' ||
                           public.normalizar_ruta_storage(f.username) ||
                           '/' || f.year::text ||
                           '/' || pg_catalog.lpad((f.month + 1)::text, 2, '0') ||
                           '/' || r.categoria || '/[A-Za-z0-9_.-]+$'
                       )
                   AND pg_catalog.split_part(
                           pg_catalog.split_part(
                               r.archivo,
                               '/storage/v1/object/public/formularios-archivos/',
                               2
                           ),
                           '/',
                           8
                       ) NOT IN ('.', '..')
               ), false)
          INTO v_referencias, v_referencias_validas
        FROM (
            SELECT g.archivo, g.formulario_id, 'transporte'::text AS categoria
            FROM public.gastos_transporte g
            WHERE g.archivo = v_archivo.archivo
            UNION ALL
            SELECT g.archivo, g.formulario_id, 'dietas'::text
            FROM public.gastos_dietas g
            WHERE g.archivo = v_archivo.archivo
        ) r
        LEFT JOIN public.formularios f ON f.id = r.formulario_id
        LEFT JOIN public.users u ON u.username = f.username;

        IF EXISTS (
            SELECT 1 FROM public.cola_eliminacion_justificantes q
            WHERE q.storage_path = v_archivo.storage_path
        ) THEN
            IF v_referencias > 0 THEN
                RAISE EXCEPTION
                    'El justificante esta en cola y aun conserva referencias activas: %',
                    v_archivo.storage_path
                    USING ERRCODE = '23514';
            END IF;
            v_justificantes_en_cola := v_justificantes_en_cola + 1;
            CONTINUE;
        END IF;

        IF v_referencias = 0 OR NOT v_referencias_validas THEN
            RAISE EXCEPTION
                'Justificante sin cola ni referencia restante valida: %',
                v_archivo.storage_path
                USING ERRCODE = '23514';
        END IF;
    END LOOP;

    IF v_push_rel IS NOT NULL THEN
        EXECUTE 'DELETE FROM public.push_subscriptions WHERE username = $1'
            USING p_username;
    END IF;

    DELETE FROM public.users WHERE username = p_username;
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    IF v_deleted <> 1 THEN
        RAISE EXCEPTION 'Se esperaba eliminar exactamente un usuario; filas=%',
            v_deleted USING ERRCODE = '23514';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'codigo', 'ELIMINADO',
        'formularios_eliminados', v_formularios_eliminados,
        'justificantes_en_cola', v_justificantes_en_cola
    );
END;
$function$;
ALTER FUNCTION public.eliminar_usuario_seguro(text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.eliminar_usuario_seguro(text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.eliminar_usuario_seguro(text, text)
    TO service_role;

CREATE FUNCTION public.gestionar_estado_usuario_seguro(
    p_solicitante text,
    p_username text,
    p_accion text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_usuario public.users%ROWTYPE;
    v_actor public.users%ROWTYPE;
    v_objetivo public.users%ROWTYPE;
    v_es_superadmin boolean := false;
    v_left_at timestamptz;
    v_active boolean;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    IF p_solicitante IS NULL OR p_username IS NULL
       OR p_solicitante = '' OR p_username = '' THEN
        RAISE EXCEPTION 'Solicitante o username no valido'
            USING ERRCODE = '22023';
    END IF;
    IF p_accion IS NULL
       OR p_accion NOT IN ('leave', 'readmit', 'toggle_access') THEN
        RAISE EXCEPTION 'Accion no valida' USING ERRCODE = '22023';
    END IF;

    FOR v_usuario IN
        SELECT u.* FROM public.users u
        WHERE u.username IN (p_solicitante, p_username)
        ORDER BY u.username FOR UPDATE
    LOOP
        IF v_usuario.username = p_solicitante THEN v_actor := v_usuario; END IF;
        IF v_usuario.username = p_username THEN v_objetivo := v_usuario; END IF;
    END LOOP;
    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM true
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitante no autorizado o inactivo'
            USING ERRCODE = '42501';
    END IF;
    IF v_objetivo.username IS NULL THEN
        RAISE EXCEPTION 'Usuario no encontrado' USING ERRCODE = 'P0002';
    END IF;
    IF p_solicitante = p_username THEN
        RAISE EXCEPTION 'No se permiten autoacciones' USING ERRCODE = '42501';
    END IF;
    IF lower(v_objetivo.username) = 'superadmin'
       OR v_objetivo.role = 'lider'
       OR public.normalizar_ruta_storage(v_objetivo.club_code) =
          public.normalizar_ruta_storage('SUPERADMIN')
       OR v_objetivo.role NOT IN ('administrador', 'voluntario') THEN
        RAISE EXCEPTION 'Usuario protegido frente a cambios de estado'
            USING ERRCODE = '42501';
    END IF;

    v_es_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = 'SUPERADMIN';
    IF NOT v_es_superadmin THEN
        IF v_actor.role = 'lider' THEN
            IF v_actor.club_code <> v_objetivo.club_code THEN
                RAISE EXCEPTION 'Club no autorizado' USING ERRCODE = '42501';
            END IF;
        ELSIF v_actor.role = 'administrador' THEN
            IF v_objetivo.role <> 'voluntario'
               OR v_actor.club_code <> v_objetivo.club_code THEN
                RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE = '42501';
            END IF;
        ELSE
            RAISE EXCEPTION 'Rol no autorizado' USING ERRCODE = '42501';
        END IF;
    END IF;

    IF p_accion = 'leave' THEN
        IF v_objetivo.left_at IS NOT NULL THEN
            RAISE EXCEPTION 'Usuario ya esta dado de baja'
                USING ERRCODE = '23514';
        END IF;
        v_left_at := (
            ((pg_catalog.now() AT TIME ZONE 'Europe/Madrid')::date)::timestamp
            AT TIME ZONE 'Europe/Madrid'
        );
        UPDATE public.users SET left_at = v_left_at
        WHERE username = p_username;
    ELSIF p_accion = 'readmit' THEN
        IF v_objetivo.left_at IS NULL THEN
            RAISE EXCEPTION 'Usuario no esta dado de baja'
                USING ERRCODE = '23514';
        END IF;
        UPDATE public.users SET left_at = NULL
        WHERE username = p_username;
    ELSE
        IF v_objetivo.left_at IS NOT NULL THEN
            RAISE EXCEPTION 'Readmita al usuario antes de cambiar su acceso'
                USING ERRCODE = '23514';
        END IF;
        UPDATE public.users SET active = NOT v_objetivo.active
        WHERE username = p_username;
    END IF;

    SELECT u.active, u.left_at INTO v_active, v_left_at
    FROM public.users u WHERE u.username = p_username;
    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'codigo', upper(p_accion),
        'active', v_active,
        'left_at', v_left_at
    );
END;
$function$;
ALTER FUNCTION public.gestionar_estado_usuario_seguro(text, text, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.gestionar_estado_usuario_seguro(text, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gestionar_estado_usuario_seguro(text, text, text)
    TO service_role;

CREATE FUNCTION public.cambiar_rol_usuario_seguro(
    p_solicitante text,
    p_username text,
    p_nuevo_rol text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_usuario public.users%ROWTYPE;
    v_actor public.users%ROWTYPE;
    v_objetivo public.users%ROWTYPE;
    v_es_superadmin boolean := false;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    IF p_solicitante IS NULL OR p_username IS NULL
       OR p_solicitante = '' OR p_username = ''
       OR p_nuevo_rol IS NULL
       OR p_nuevo_rol NOT IN ('lider', 'administrador', 'voluntario') THEN
        RAISE EXCEPTION 'Parametros de cambio de rol no validos'
            USING ERRCODE = '22023';
    END IF;

    FOR v_usuario IN
        SELECT u.* FROM public.users u
        WHERE u.username IN (p_solicitante, p_username)
        ORDER BY u.username FOR UPDATE
    LOOP
        IF v_usuario.username = p_solicitante THEN v_actor := v_usuario; END IF;
        IF v_usuario.username = p_username THEN v_objetivo := v_usuario; END IF;
    END LOOP;
    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM true
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitante no autorizado o inactivo'
            USING ERRCODE = '42501';
    END IF;
    IF v_objetivo.username IS NULL THEN
        RAISE EXCEPTION 'Usuario no encontrado' USING ERRCODE = 'P0002';
    END IF;
    IF p_solicitante = p_username
       OR v_objetivo.role = 'lider'
       OR lower(v_objetivo.username) = 'superadmin'
       OR public.normalizar_ruta_storage(v_objetivo.club_code) =
          public.normalizar_ruta_storage('SUPERADMIN') THEN
        RAISE EXCEPTION 'Objetivo protegido para cambio de rol'
            USING ERRCODE = '42501';
    END IF;

    v_es_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = 'SUPERADMIN';
    IF NOT v_es_superadmin THEN
        IF v_actor.role <> 'lider'
           OR v_actor.club_code <> v_objetivo.club_code
           OR p_nuevo_rol = 'lider' THEN
            RAISE EXCEPTION 'No autorizado para cambiar este rol'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    UPDATE public.users SET role = p_nuevo_rol
    WHERE username = p_username
    RETURNING * INTO v_objetivo;
    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'username', v_objetivo.username,
        'role', v_objetivo.role
    );
END;
$function$;
ALTER FUNCTION public.cambiar_rol_usuario_seguro(text, text, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.cambiar_rol_usuario_seguro(text, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cambiar_rol_usuario_seguro(text, text, text)
    TO service_role;

-- Conservar las ACL de las RPC existentes (ya son solo service_role y owner).
-- Las funciones nuevas quedan privadas y con owner postgres/search_path vacio.
DO $verify_existing_rpc_security$
DECLARE
    v_sig text;
    v_proc oid;
    v_owner oid;
    v_definer boolean;
    v_config text[];
BEGIN
    FOREACH v_sig IN ARRAY ARRAY[
        'public.registrar_caducidad_justificante(text,bigint,text,text)',
        'public.eliminar_formulario_seguro(bigint)',
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)',
        'public.completar_formulario_seguro(bigint,boolean,text)'
    ]
    LOOP
        v_proc := pg_catalog.to_regprocedure(v_sig);
        SELECT p.proowner, p.prosecdef, p.proconfig
        INTO v_owner, v_definer, v_config
        FROM pg_catalog.pg_proc p WHERE p.oid = v_proc;
        IF v_proc IS NULL
           OR pg_catalog.pg_get_userbyid(v_owner) <> 'postgres'
           OR v_definer
           OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], false)
           OR pg_catalog.has_function_privilege('anon', v_proc, 'EXECUTE')
           OR pg_catalog.has_function_privilege(
               'authenticated', v_proc, 'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role', v_proc, 'EXECUTE'
           ) THEN
            RAISE EXCEPTION
                'Propietario, ACL o contexto de seguridad no valido para %',
                v_sig;
        END IF;
    END LOOP;
END;
$verify_existing_rpc_security$;

DO $verify_rpc_security$
DECLARE
    v_sig text;
    v_proc oid;
    v_owner oid;
    v_definer boolean;
    v_config text[];
BEGIN
    FOREACH v_sig IN ARRAY ARRAY[
        'public.eliminar_usuario_seguro(text,text)',
        'public.gestionar_estado_usuario_seguro(text,text,text)',
        'public.cambiar_rol_usuario_seguro(text,text,text)'
    ]
    LOOP
        v_proc := pg_catalog.to_regprocedure(v_sig);
        SELECT p.proowner, p.prosecdef, p.proconfig
        INTO v_owner, v_definer, v_config
        FROM pg_catalog.pg_proc p WHERE p.oid = v_proc;
        IF v_proc IS NULL
           OR pg_catalog.pg_get_userbyid(v_owner) <> 'postgres'
           OR NOT v_definer
           OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], false)
           OR pg_catalog.has_function_privilege('anon', v_proc, 'EXECUTE')
           OR pg_catalog.has_function_privilege(
               'authenticated', v_proc, 'EXECUTE'
           )
           OR NOT pg_catalog.has_function_privilege(
               'service_role', v_proc, 'EXECUTE'
           ) THEN
            RAISE EXCEPTION 'ACL/seguridad no valida para %', v_sig;
        END IF;
    END LOOP;
END;
$verify_rpc_security$;

COMMIT;
