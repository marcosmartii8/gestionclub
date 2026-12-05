-- BLOQUE 5.2: PRUEBAS DE CONFIGURACION ECONOMICA
-- Ejecutar exclusivamente en GestDeVol-Pruebas.
-- Requiere la migracion economica previamente aplicada.
-- Todas las modificaciones se revierten mediante ROLLBACK.
-- No ejecutar parcialmente ni en produccion.

BEGIN;

SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

-- PRUEBA 01: Estructura e importe predeterminado.

DO $test$
BEGIN
    IF pg_catalog.to_regclass(
        'public.importes_semanales_voluntarios'
    ) IS NULL THEN
        RAISE EXCEPTION 'FAIL 01: Falta tabla de importes';
    END IF;

    IF pg_catalog.to_regclass(
        'public.historial_configuracion_economica'
    ) IS NULL THEN
        RAISE EXCEPTION 'FAIL 01: Falta tabla de historial';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger
        WHERE tgname = 'proteger_importe_semanal_formulario_trg'
          AND tgrelid = 'public.formularios'::regclass
          AND tgenabled IN ('O', 'A')
          AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'FAIL 01: Falta trigger activo';
    END IF;

    RAISE NOTICE 'PASS 01: Estructura economica correcta';
END;
$test$;


-- PRUEBA 02: Importe predeterminado de 15 euros.

DO $test$
BEGIN
    IF public.obtener_importe_semanal_vigente(
        'CLUB_A',
        'voluntario_prueba',
        2026,
        11
    ) IS DISTINCT FROM 15.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 02: Importe vigente incorrecto';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND username = 'voluntario_rename_625'
          AND importe_semanal_aplicado = 15.00
          AND completado IS FALSE
    ) THEN
        RAISE EXCEPTION 'FAIL 02: Formulario original incorrecto';
    END IF;

    RAISE NOTICE 'PASS 02: Importe predeterminado correcto';
END;
$test$;


-- PRUEBA 03: Configuracion sin actualizar pendientes.

DO $test$
DECLARE
    v_resultado JSONB;
BEGIN
    v_resultado :=
        public.configurar_importe_semanal_seguro(
            'lider_prueba_a',
            'voluntario_rename_625',
            2026,
            11,
            20.00,
            FALSE
        );

    IF (v_resultado->>'success')::BOOLEAN
        IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FAIL 03: Configuracion rechazada';
    END IF;

    IF (v_resultado->>'formularios_actualizados')::INTEGER
        IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'FAIL 03: Formularios modificados';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A',
        'voluntario_prueba',
        2026,
        11
    ) IS DISTINCT FROM 20.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 03: Importe no actualizado';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 15.00
    ) THEN
        RAISE EXCEPTION 'FAIL 03: Formulario original modificado';
    END IF;

    RAISE NOTICE 'PASS 03: Configuracion sin modificar pendientes';
END;
$test$;
-- PRUEBA 04: Actualizar formularios pendientes.

DO $test$
DECLARE
    v_resultado JSONB;
    v_fecha_anterior TIMESTAMPTZ;
    v_snapshot_anterior JSONB;
    v_snapshot_nuevo JSONB;
BEGIN
    SELECT updated_at
    INTO v_fecha_anterior
    FROM public.formularios
    WHERE id = 93;

    v_snapshot_anterior :=
        public.obtener_snapshot_economico(93);

    v_resultado :=
        public.configurar_importe_semanal_seguro(
            'lider_prueba_a',
            'voluntario_rename_625',
            2026,
            11,
            25.00,
            TRUE
        );

    IF (v_resultado->>'success')::BOOLEAN
        IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FAIL 04: Configuracion rechazada';
    END IF;

    IF (v_resultado->>'formularios_actualizados')::INTEGER
        IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'FAIL 04: Numero de formularios incorrecto';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 25.00
          AND completado IS FALSE
          AND updated_at > v_fecha_anterior
    ) THEN
        RAISE EXCEPTION 'FAIL 04: Formulario no actualizado';
    END IF;

    v_snapshot_nuevo :=
        public.obtener_snapshot_economico(93);

    IF v_snapshot_nuevo IS DISTINCT FROM
        pg_catalog.jsonb_set(
            v_snapshot_anterior,
            '{importe_semanal_aplicado}',
            '25.00'::JSONB,
            FALSE
        ) THEN
        RAISE EXCEPTION 'FAIL 04: Se han alterado otros datos';
    END IF;

    RAISE NOTICE 'PASS 04: Actualizacion de pendientes correcta';

    -- PRUEBA 05: Historial completo de correcciones.

    IF NOT EXISTS (
        SELECT 1
        FROM public.historial_correcciones
        WHERE formulario_id = 93
          AND modificado_por = 'lider_prueba_a'
          AND datos_anteriores = v_snapshot_anterior
          AND datos_nuevos = v_snapshot_nuevo
          AND estado = 'pendiente'
    ) THEN
        RAISE EXCEPTION 'FAIL 05: Historial de correcciones incorrecto';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.historial_configuracion_economica
        WHERE club_code = 'CLUB_A'
          AND storage_key = 'voluntario_prueba'
          AND username_en_el_cambio = 'voluntario_rename_625'
          AND year = 2026
          AND month = 11
          AND importe_anterior = 20.00
          AND importe_nuevo = 25.00
          AND modificado_por = 'lider_prueba_a'
          AND actualizar_pendientes IS TRUE
          AND formularios_actualizados = 1
    ) THEN
        RAISE EXCEPTION 'FAIL 05: Historial economico incorrecto';
    END IF;

    RAISE NOTICE 'PASS 05: Historial completo correcto';
END;
$test$;
-- PRUEBA 06: Permitir un importe de cero euros.

DO $test$
DECLARE
    v_resultado JSONB;
BEGIN
    v_resultado :=
        public.configurar_importe_semanal_seguro(
            'lider_prueba_a',
            'voluntario_rename_625',
            2026,
            11,
            0.00,
            TRUE
        );

    IF (v_resultado->>'success')::BOOLEAN
        IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FAIL 06: Importe cero rechazado';
    END IF;

    IF (v_resultado->>'formularios_actualizados')::INTEGER
        IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'FAIL 06: Numero de actualizados incorrecto';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A',
        'voluntario_prueba',
        2026,
        11
    ) IS DISTINCT FROM 0.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 06: Configuracion cero incorrecta';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 0.00
    ) THEN
        RAISE EXCEPTION 'FAIL 06: Formulario no actualizado a cero';
    END IF;

    RAISE NOTICE 'PASS 06: Importe cero permitido';
END;
$test$;


-- PRUEBA 07: Rechazar importes invalidos.

DO $test$
DECLARE
    v_importe NUMERIC;
    v_rechazado BOOLEAN;
BEGIN
    FOREACH v_importe IN ARRAY ARRAY[
        -1.00::NUMERIC,
        15.123::NUMERIC,
        100000000.00::NUMERIC,
        'NaN'::NUMERIC,
        'Infinity'::NUMERIC,
        '-Infinity'::NUMERIC,
        NULL::NUMERIC
    ]
    LOOP
        v_rechazado := FALSE;

        BEGIN
            PERFORM public.configurar_importe_semanal_seguro(
                'lider_prueba_a',
                'voluntario_rename_625',
                2026,
                11,
                v_importe,
                TRUE
            );

        EXCEPTION
            WHEN SQLSTATE '22023' THEN
                v_rechazado := TRUE;
        END;

        IF NOT v_rechazado THEN
            RAISE EXCEPTION
                'FAIL 07: Importe invalido aceptado: %',
                v_importe;
        END IF;
    END LOOP;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A',
        'voluntario_prueba',
        2026,
        11
    ) IS DISTINCT FROM 0.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 07: Configuracion alterada';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 0.00
    ) THEN
        RAISE EXCEPTION 'FAIL 07: Formulario alterado';
    END IF;

    RAISE NOTICE 'PASS 07: Importes invalidos rechazados';
END;
$test$;
-- PRUEBA 08: Proteger formularios completados.

DO $test$
DECLARE
    v_resultado JSONB;
    v_fecha_anterior TIMESTAMPTZ;
BEGIN
    UPDATE public.formularios
    SET completado = TRUE,
        completado_at = pg_catalog.clock_timestamp(),
        completado_by = 'lider_prueba_a'
    WHERE id = 93;

    SELECT updated_at
    INTO v_fecha_anterior
    FROM public.formularios
    WHERE id = 93;

    v_resultado :=
        public.configurar_importe_semanal_seguro(
            'lider_prueba_a',
            'voluntario_rename_625',
            2026,
            11,
            30.00,
            TRUE
        );

    IF (v_resultado->>'formularios_actualizados')::INTEGER
        IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'FAIL 08: Formulario completado actualizado';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 0.00
          AND completado IS TRUE
          AND updated_at IS NOT DISTINCT FROM v_fecha_anterior
    ) THEN
        RAISE EXCEPTION 'FAIL 08: Formulario completado alterado';
    END IF;

    RAISE NOTICE 'PASS 08: Formulario completado protegido';

    -- Recuperar el estado pendiente para las siguientes pruebas.
    UPDATE public.formularios
    SET completado = FALSE,
        completado_at = NULL,
        completado_by = NULL
    WHERE id = 93;
END;
$test$;


-- PRUEBA 09: Respetar configuraciones futuras.

DO $test$
BEGIN
    PERFORM public.configurar_importe_semanal_seguro(
        'lider_prueba_a',
        'voluntario_rename_625',
        2027,
        2,
        40.00,
        FALSE
    );

    PERFORM public.configurar_importe_semanal_seguro(
        'lider_prueba_a',
        'voluntario_rename_625',
        2026,
        11,
        35.00,
        TRUE
    );

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A', 'voluntario_prueba', 2026, 10
    ) IS DISTINCT FROM 15.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 09: Periodo anterior alterado';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A', 'voluntario_prueba', 2026, 11
    ) IS DISTINCT FROM 35.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 09: Diciembre incorrecto';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A', 'voluntario_prueba', 2027, 0
    ) IS DISTINCT FROM 35.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 09: Enero incorrecto';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A', 'voluntario_prueba', 2027, 1
    ) IS DISTINCT FROM 35.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 09: Febrero incorrecto';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A', 'voluntario_prueba', 2027, 2
    ) IS DISTINCT FROM 40.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 09: Configuracion futura alterada';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A', 'voluntario_prueba', 2027, 3
    ) IS DISTINCT FROM 40.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 09: Continuidad futura incorrecta';
    END IF;

    RAISE NOTICE 'PASS 09: Configuraciones futuras respetadas';
END;
$test$;
-- PRUEBA 10: Impedir modificaciones directas del importe.

DO $test$
DECLARE
    v_rechazado BOOLEAN := FALSE;
BEGIN
    BEGIN
        UPDATE public.formularios
        SET importe_semanal_aplicado = 99.00
        WHERE id = 93;

    EXCEPTION
        WHEN SQLSTATE '42501' THEN
            v_rechazado := TRUE;
    END;

    IF NOT v_rechazado THEN
        RAISE EXCEPTION 'FAIL 10: Modificacion directa permitida';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 35.00
    ) THEN
        RAISE EXCEPTION 'FAIL 10: Importe original alterado';
    END IF;

    RAISE NOTICE 'PASS 10: Modificacion directa bloqueada';
END;
$test$;


-- PRUEBA 11: Rechazar actores no autorizados.

DO $test$
DECLARE
    v_actor TEXT;
    v_rechazado BOOLEAN;
BEGIN
    FOREACH v_actor IN ARRAY ARRAY[
        'lider_prueba_b',
        'admin_prueba_a',
        'voluntario_rename_625',
        'superadmin',
        'usuario_inexistente_625'
    ]
    LOOP
        v_rechazado := FALSE;

        BEGIN
            PERFORM public.configurar_importe_semanal_seguro(
                v_actor,
                'voluntario_rename_625',
                2026,
                11,
                99.00,
                TRUE
            );

        EXCEPTION
            WHEN SQLSTATE '42501' THEN
                v_rechazado := TRUE;
        END;

        IF NOT v_rechazado THEN
            RAISE EXCEPTION
                'FAIL 11: Actor no autorizado aceptado: %',
                v_actor;
        END IF;
    END LOOP;

    IF public.obtener_importe_semanal_vigente(
        'CLUB_A',
        'voluntario_prueba',
        2026,
        11
    ) IS DISTINCT FROM 35.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 11: Configuracion alterada';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = 93
          AND importe_semanal_aplicado = 35.00
    ) THEN
        RAISE EXCEPTION 'FAIL 11: Formulario alterado';
    END IF;

    RAISE NOTICE 'PASS 11: Actores no autorizados rechazados';
END;
$test$;
-- PRUEBA 12: Permisos de acceso a tablas y funciones.

DO $test$
DECLARE
    v_rol TEXT;
    v_tabla TEXT;
    v_privilegio TEXT;
    v_funcion TEXT;
BEGIN
    FOREACH v_rol IN ARRAY ARRAY[
        'anon', 'authenticated', 'service_role'
    ]
    LOOP
        FOREACH v_tabla IN ARRAY ARRAY[
            'public.importes_semanales_voluntarios',
            'public.historial_configuracion_economica'
        ]
        LOOP
            FOREACH v_privilegio IN ARRAY ARRAY[
                'SELECT', 'INSERT', 'UPDATE', 'DELETE',
                'TRUNCATE', 'REFERENCES', 'TRIGGER'
            ]
            LOOP
                IF pg_catalog.has_table_privilege(
                    v_rol, v_tabla, v_privilegio
                ) THEN
                    RAISE EXCEPTION
                        'FAIL 12: Permiso indebido: %, %, %',
                        v_rol, v_tabla, v_privilegio;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;

    FOREACH v_funcion IN ARRAY ARRAY[
        'public.configurar_importe_semanal_seguro(text,text,integer,integer,numeric,boolean)',
        'public.consultar_importes_semanales_seguro(text,integer,integer)',
        'public.obtener_importe_semanal_vigente(text,text,integer,integer)'
    ]
    LOOP
        FOREACH v_rol IN ARRAY ARRAY[
            'anon', 'authenticated'
        ]
        LOOP
            IF pg_catalog.has_function_privilege(
                v_rol, v_funcion, 'EXECUTE'
            ) THEN
                RAISE EXCEPTION
                    'FAIL 12: Acceso indebido: %, %',
                    v_rol, v_funcion;
            END IF;
        END LOOP;

        IF NOT pg_catalog.has_function_privilege(
            'service_role', v_funcion, 'EXECUTE'
        ) THEN
            RAISE EXCEPTION
                'FAIL 12: Falta permiso service_role: %',
                v_funcion;
        END IF;
    END LOOP;

    FOREACH v_rol IN ARRAY ARRAY[
        'anon', 'authenticated', 'service_role'
    ]
    LOOP
        IF pg_catalog.has_function_privilege(
            v_rol,
            'public.obtener_snapshot_economico(bigint)',
            'EXECUTE'
        ) THEN
            RAISE EXCEPTION
                'FAIL 12: Acceso indebido a snapshot: %',
                v_rol;
        END IF;
    END LOOP;

    RAISE NOTICE 'PASS 12: Permisos correctos';
END;
$test$;


-- PRUEBA 13: Consulta economica del propio club.

DO $test$
DECLARE
    v_resultado JSONB;
    v_actor TEXT;
    v_rechazado BOOLEAN;
BEGIN
    v_resultado :=
        public.consultar_importes_semanales_seguro(
            'lider_prueba_a',
            2026,
            11
        );

    IF (v_resultado->>'success')::BOOLEAN
        IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FAIL 13: Consulta rechazada';
    END IF;

    IF v_resultado->>'club_code'
        IS DISTINCT FROM 'CLUB_A' THEN
        RAISE EXCEPTION 'FAIL 13: Club incorrecto';
    END IF;

    IF pg_catalog.jsonb_array_length(
        v_resultado->'voluntarios'
    ) IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'FAIL 13: Numero de voluntarios incorrecto';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(
            v_resultado->'voluntarios'
        ) AS v
        WHERE v->>'username' = 'voluntario_rename_625'
          AND (v->>'importe_semanal')::NUMERIC = 35.00
    ) THEN
        RAISE EXCEPTION 'FAIL 13: Importe incorrecto';
    END IF;

    v_resultado :=
        public.consultar_importes_semanales_seguro(
            'lider_prueba_b',
            2026,
            11
        );

    IF v_resultado->'voluntarios'
        IS DISTINCT FROM '[]'::JSONB THEN
        RAISE EXCEPTION 'FAIL 13: Datos de otro club visibles';
    END IF;

    FOREACH v_actor IN ARRAY ARRAY[
        'admin_prueba_a',
        'voluntario_rename_625',
        'superadmin'
    ]
    LOOP
        v_rechazado := FALSE;

        BEGIN
            PERFORM public.consultar_importes_semanales_seguro(
                v_actor, 2026, 11
            );
        EXCEPTION
            WHEN SQLSTATE '42501' THEN
                v_rechazado := TRUE;
        END;

        IF NOT v_rechazado THEN
            RAISE EXCEPTION
                'FAIL 13: Consulta no autorizada: %',
                v_actor;
        END IF;
    END LOOP;

    RAISE NOTICE 'PASS 13: Consulta economica segura';
END;
$test$;
-- PRUEBA 14: Asignacion automatica del importe
-- y respeto de los periodos futuros.

DO $test$
DECLARE
    v_enero BIGINT;
    v_marzo BIGINT;
    v_otro BIGINT;
    v_resultado JSONB;
BEGIN
    INSERT INTO public.formularios (
        username, year, month,
        asistencia, semanas, completado
    )
    VALUES (
        'voluntario_rename_625',
        2027, 0, 0, 1, FALSE
    )
    RETURNING id INTO v_enero;

    INSERT INTO public.formularios (
        username, year, month,
        asistencia, semanas, completado
    )
    VALUES (
        'voluntario_rename_625',
        2027, 2, 0, 1, FALSE
    )
    RETURNING id INTO v_marzo;

    INSERT INTO public.formularios (
        username, year, month,
        asistencia, semanas, completado
    )
    VALUES (
        'vol_test20_1',
        2027, 0, 0, 1, FALSE
    )
    RETURNING id INTO v_otro;

    IF NOT EXISTS (
        SELECT 1 FROM public.formularios
        WHERE id = v_enero
          AND importe_semanal_aplicado = 35.00
    ) THEN
        RAISE EXCEPTION 'FAIL 14: Importe automatico de enero incorrecto';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.formularios
        WHERE id = v_marzo
          AND importe_semanal_aplicado = 40.00
    ) THEN
        RAISE EXCEPTION 'FAIL 14: Importe automatico de marzo incorrecto';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.formularios
        WHERE id = v_otro
          AND importe_semanal_aplicado = 15.00
    ) THEN
        RAISE EXCEPTION 'FAIL 14: Importe de otro voluntario incorrecto';
    END IF;

    v_resultado :=
        public.configurar_importe_semanal_seguro(
            'lider_prueba_a',
            'voluntario_rename_625',
            2026,
            11,
            36.00,
            TRUE
        );

    IF (v_resultado->>'formularios_actualizados')::INTEGER
        IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'FAIL 14: Numero de actualizados incorrecto';
    END IF;

    IF (
        SELECT COUNT(*)
        FROM public.formularios
        WHERE id IN (93, v_enero)
          AND importe_semanal_aplicado = 36.00
    ) <> 2 THEN
        RAISE EXCEPTION 'FAIL 14: Pendientes no actualizados';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.formularios
        WHERE id = v_marzo
          AND importe_semanal_aplicado = 40.00
    ) THEN
        RAISE EXCEPTION 'FAIL 14: Periodo futuro alterado';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.formularios
        WHERE id = v_otro
          AND importe_semanal_aplicado = 15.00
    ) THEN
        RAISE EXCEPTION 'FAIL 14: Otro voluntario alterado';
    END IF;

    RAISE NOTICE 'PASS 14: Asignacion automatica e independencia correctas';
END;
$test$;
-- PRUEBA 15: Conservar la configuracion al cambiar
-- el username y eliminarla al borrar el usuario.

DO $test$
BEGIN
    PERFORM public.configurar_importe_semanal_seguro(
        'lider_test20_1',
        'vol_test20_2',
        2026,
        11,
        22.00,
        FALSE
    );

    PERFORM public.cambiar_username_usuario_seguro(
        'lider_test20_1',
        'vol_test20_2',
        'vol_economico_test_625'
    );

    IF NOT EXISTS (
        SELECT 1
        FROM public.users
        WHERE username = 'vol_economico_test_625'
          AND storage_key = 'vol_test20_2'
          AND club_code = 'TEST20'
    ) THEN
        RAISE EXCEPTION 'FAIL 15: Identidad estable alterada';
    END IF;

    IF public.obtener_importe_semanal_vigente(
        'TEST20',
        'vol_test20_2',
        2026,
        11
    ) IS DISTINCT FROM 22.00::NUMERIC THEN
        RAISE EXCEPTION 'FAIL 15: Configuracion perdida tras renombrar';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.historial_configuracion_economica
        WHERE club_code = 'TEST20'
          AND storage_key = 'vol_test20_2'
          AND username_en_el_cambio = 'vol_test20_2'
          AND importe_nuevo = 22.00
    ) THEN
        RAISE EXCEPTION 'FAIL 15: Historial economico alterado';
    END IF;

    -- Simular la baja previa a la eliminacion definitiva.
    UPDATE public.users
    SET active = FALSE,
        left_at = pg_catalog.clock_timestamp()
    WHERE username = 'vol_economico_test_625';

    PERFORM public.eliminar_usuario_seguro(
        'lider_test20_1',
        'vol_economico_test_625'
    );

    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE club_code = 'TEST20'
          AND storage_key = 'vol_test20_2'
    ) THEN
        RAISE EXCEPTION 'FAIL 15: Usuario no eliminado';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.importes_semanales_voluntarios
        WHERE club_code = 'TEST20'
          AND storage_key = 'vol_test20_2'
    ) THEN
        RAISE EXCEPTION 'FAIL 15: Configuracion economica residual';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.historial_configuracion_economica
        WHERE club_code = 'TEST20'
          AND storage_key = 'vol_test20_2'
    ) THEN
        RAISE EXCEPTION 'FAIL 15: Historial economico residual';
    END IF;

    RAISE NOTICE 'PASS 15: Cambio de username y eliminacion correctos';
END;
$test$;

SELECT '15 BLOQUES DE PRUEBAS SUPERADOS' AS resultado;

ROLLBACK;