-- ============================================================
-- GESTDEVOL 2.0
-- PRUEBAS DE CONFIGURACION ECONOMICA MASIVA
-- ============================================================

BEGIN;

-- Compartir bloqueo con las operaciones existentes.

SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);


-- ============================================================
-- 1. COMPROBAR ESTRUCTURA Y FUNCIONES
-- ============================================================

DO $test$

BEGIN

    IF pg_catalog.to_regprocedure(
        'public.consultar_configuracion_economica_masiva_seguro(text,integer,integer)'
    ) IS NULL THEN

        RAISE EXCEPTION
            'FAIL: No existe la funcion de consulta masiva';

    END IF;


    IF pg_catalog.to_regprocedure(
        'public.configurar_importes_masivos_seguro(text,text[],integer,integer,integer,integer,numeric,boolean,boolean,boolean,boolean,text,boolean)'
    ) IS NULL THEN

        RAISE EXCEPTION
            'FAIL: No existe la funcion de configuracion masiva';

    END IF;


    IF pg_catalog.to_regprocedure(
        'public.obtener_huella_economica_masiva(text,text[],integer,integer,integer,integer,numeric,boolean,boolean,boolean)'
    ) IS NULL THEN

        RAISE EXCEPTION
            'FAIL: No existe la funcion de huella economica';

    END IF;


    RAISE NOTICE
        'PASS 01: Funciones economicas disponibles';

END;

$test$;
-- ============================================================
-- 2. CREAR DATOS TEMPORALES DE PRUEBA
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        'zzeco_' || pg_catalog.txid_current()::TEXT;

    v_club_a TEXT := v_prefijo || '_a';
    v_club_b TEXT := v_prefijo || '_b';

BEGIN

    -- Guardar el prefijo para las siguientes pruebas.

    PERFORM pg_catalog.set_config(
        'gestdevol.test_economico_prefijo',
        v_prefijo,
        TRUE
    );


    -- Crear dos clubes ficticios.

    INSERT INTO public.clubs (
        club_code,
        club_name
    )
    VALUES
        (v_club_a, 'Club economico temporal A'),
        (v_club_b, 'Club economico temporal B');


    -- Crear usuarios ficticios.

    INSERT INTO public.users (
        username,
        full_name,
        role,
        club_code,
        active,
        storage_key
    )
    VALUES
        (
            v_prefijo || '_lider_a',
            'Lider temporal A',
            'lider',
            v_club_a,
            TRUE,
            v_prefijo || '_lider_a'
        ),
        (
            v_prefijo || '_lider_b',
            'Lider temporal B',
            'lider',
            v_club_b,
            TRUE,
            v_prefijo || '_lider_b'
        ),
        (
            v_prefijo || '_admin',
            'Administrador temporal',
            'administrador',
            v_club_a,
            TRUE,
            v_prefijo || '_admin'
        ),
        (
            v_prefijo || '_vol1',
            'Voluntario temporal 1',
            'voluntario',
            v_club_a,
            TRUE,
            v_prefijo || '_vol1'
        ),
        (
            v_prefijo || '_vol2',
            'Voluntario temporal 2',
            'voluntario',
            v_club_a,
            TRUE,
            v_prefijo || '_vol2'
        ),
        (
            v_prefijo || '_vol3',
            'Voluntario temporal 3',
            'voluntario',
            v_club_a,
            TRUE,
            v_prefijo || '_vol3'
        ),
        (
            v_prefijo || '_vol4',
            'Voluntario temporal 4',
            'voluntario',
            v_club_b,
            TRUE,
            v_prefijo || '_vol4'
        );


    RAISE NOTICE
        'PASS 02: Clubes y usuarios temporales creados';

END;

$test$;
-- ============================================================
-- 3. CREAR FORMULARIOS TEMPORALES
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

BEGIN

    INSERT INTO public.formularios (
        username,
        year,
        month,
        asistencia,
        semanas,
        completado,
        completado_at,
        completado_by
    )
    VALUES

        -- Voluntario 1: septiembre completado.

        (
            v_prefijo || '_vol1',
            2026, 8, 8, 4,
            TRUE,
            pg_catalog.clock_timestamp(),
            v_prefijo || '_lider_a'
        ),

        -- Voluntario 1: octubre completado.

        (
            v_prefijo || '_vol1',
            2026, 9, 8, 4,
            TRUE,
            pg_catalog.clock_timestamp(),
            v_prefijo || '_lider_a'
        ),

        -- Voluntario 1: noviembre pendiente.

        (
            v_prefijo || '_vol1',
            2026, 10, 6, 4,
            FALSE, NULL, NULL
        ),

        -- Voluntario 1: febrero pendiente.

        (
            v_prefijo || '_vol1',
            2027, 1, 6, 4,
            FALSE, NULL, NULL
        ),

        -- Voluntario 2: octubre pendiente.

        (
            v_prefijo || '_vol2',
            2026, 9, 6, 4,
            FALSE, NULL, NULL
        ),

        -- Voluntario 2: diciembre completado.

        (
            v_prefijo || '_vol2',
            2026, 11, 8, 4,
            TRUE,
            pg_catalog.clock_timestamp(),
            v_prefijo || '_lider_a'
        ),

        -- Voluntario 4: pertenece a otro club.

        (
            v_prefijo || '_vol4',
            2026, 9, 8, 4,
            FALSE, NULL, NULL
        );


    -- Comprobar que todos tienen el importe inicial.

    IF (
        SELECT COUNT(*)
        FROM public.formularios f
        WHERE f.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2',
            v_prefijo || '_vol3',
            v_prefijo || '_vol4'
        )
    ) <> 7 THEN

        RAISE EXCEPTION
            'FAIL 03: Numero incorrecto de formularios';

    END IF;


    IF EXISTS (
        SELECT 1
        FROM public.formularios f
        WHERE f.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2',
            v_prefijo || '_vol3',
            v_prefijo || '_vol4'
        )
        AND f.importe_semanal_aplicado
            IS DISTINCT FROM 15.00
    ) THEN

        RAISE EXCEPTION
            'FAIL 03: Importe inicial incorrecto';

    END IF;


    RAISE NOTICE
        'PASS 03: Siete formularios temporales creados';

END;

$test$;
-- ============================================================
-- 4. CREAR CONFIGURACIONES ECONOMICAS PREVIAS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

BEGIN

    INSERT INTO public.importes_semanales_voluntarios (
        club_code,
        storage_key,
        year,
        month,
        importe_semanal,
        modificado_por
    )
    VALUES

        -- Voluntario 1: noviembre a 20 euros.

        (
            v_prefijo || '_a',
            v_prefijo || '_vol1',
            2026, 10, 20.00,
            v_prefijo || '_lider_a'
        ),

        -- Voluntario 1: febrero a 30 euros.

        (
            v_prefijo || '_a',
            v_prefijo || '_vol1',
            2027, 1, 30.00,
            v_prefijo || '_lider_a'
        ),

        -- Voluntario 2: diciembre a 18 euros.

        (
            v_prefijo || '_a',
            v_prefijo || '_vol2',
            2026, 11, 18.00,
            v_prefijo || '_lider_a'
        ),

        -- Voluntario 4: otro club, octubre a 40 euros.

        (
            v_prefijo || '_b',
            v_prefijo || '_vol4',
            2026, 9, 40.00,
            v_prefijo || '_lider_b'
        );


    -- Verificar la configuracion inicial.

    IF public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol1',
        2026, 10
    ) IS DISTINCT FROM 20.00

    OR public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol1',
        2027, 1
    ) IS DISTINCT FROM 30.00

    OR public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol2',
        2027, 1
    ) IS DISTINCT FROM 18.00

    OR public.obtener_importe_semanal_vigente(
        v_prefijo || '_b',
        v_prefijo || '_vol4',
        2026, 9
    ) IS DISTINCT FROM 40.00 THEN

        RAISE EXCEPTION
            'FAIL 04: Configuraciones iniciales incorrectas';

    END IF;


    RAISE NOTICE
        'PASS 04: Configuraciones economicas previas verificadas';

END;

$test$;
-- ============================================================
-- 5. CONSULTAR VOLUNTARIOS Y ESTADOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_vol1 JSONB;
    v_vol2 JSONB;
    v_vol3 JSONB;

BEGIN

    v_resultado :=
        public.consultar_configuracion_economica_masiva_seguro(
            v_prefijo || '_lider_a',
            2026,
            9
        );


    -- Comprobar respuesta y numero de voluntarios.

    IF v_resultado->>'success' IS DISTINCT FROM 'true'
       OR v_resultado->>'club_code'
          IS DISTINCT FROM (v_prefijo || '_a')
       OR pg_catalog.jsonb_array_length(
           v_resultado->'voluntarios'
       ) IS DISTINCT FROM 3 THEN

        RAISE EXCEPTION
            'FAIL 05: Consulta de voluntarios incorrecta';

    END IF;


    -- Obtener los tres voluntarios del club.

    SELECT x
    INTO v_vol1
    FROM pg_catalog.jsonb_array_elements(
        v_resultado->'voluntarios'
    ) AS t(x)
    WHERE x->>'username' = v_prefijo || '_vol1';


    SELECT x
    INTO v_vol2
    FROM pg_catalog.jsonb_array_elements(
        v_resultado->'voluntarios'
    ) AS t(x)
    WHERE x->>'username' = v_prefijo || '_vol2';


    SELECT x
    INTO v_vol3
    FROM pg_catalog.jsonb_array_elements(
        v_resultado->'voluntarios'
    ) AS t(x)
    WHERE x->>'username' = v_prefijo || '_vol3';


    -- Comprobar los tres estados.

    IF v_vol1->>'estado'
           IS DISTINCT FROM 'completado'

       OR v_vol2->>'estado'
           IS DISTINCT FROM 'pendiente'

       OR v_vol3->>'estado'
           IS DISTINCT FROM 'sin_realizar' THEN

        RAISE EXCEPTION
            'FAIL 05: Estados incorrectos';

    END IF;


    -- Comprobar importes configurados y aplicados.

    IF (v_vol1->>'importe_semanal')::NUMERIC
           IS DISTINCT FROM 15.00

       OR (v_vol1->>'importe_semanal_aplicado')::NUMERIC
           IS DISTINCT FROM 15.00

       OR (v_vol2->>'importe_semanal_aplicado')::NUMERIC
           IS DISTINCT FROM 15.00

       OR (v_vol3->>'importe_semanal')::NUMERIC
           IS DISTINCT FROM 15.00

       OR v_vol3->>'formulario_id' IS NOT NULL

       OR v_vol3->>'importe_semanal_aplicado'
           IS NOT NULL THEN

        RAISE EXCEPTION
            'FAIL 05: Importes economicos incorrectos';

    END IF;


    -- Comprobar aislamiento entre clubes.

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(
            v_resultado->'voluntarios'
        ) AS t(x)
        WHERE x->>'username' = v_prefijo || '_vol4'
    ) THEN

        RAISE EXCEPTION
            'FAIL 05: Voluntario de otro club visible';

    END IF;


    RAISE NOTICE
        'PASS 05: Consulta, estados e aislamiento correctos';

END;

$test$;
-- ============================================================
-- 6. VISTA PREVIA SIN MODIFICACION DE DATOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;

    v_estado_anterior JSONB;
    v_estado_posterior JSONB;

BEGIN

    -- Guardar el estado anterior.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_anterior;


    -- Consultar la vista previa de octubre a enero.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            25.00,

            TRUE,
            TRUE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );


    -- Comprobar los resultados de la vista previa.

    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR v_resultado->>'vista_previa'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'voluntarios_seleccionados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'pendientes_afectados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'completados_afectados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'sin_realizar')::INTEGER
           IS DISTINCT FROM 4

       OR (v_resultado->>'formularios_afectados')::INTEGER
           IS DISTINCT FROM 4

       OR v_resultado->>'huella' IS NULL

       OR (v_resultado->>'huella') !~ '^[0-9a-f]{64}$' THEN

        RAISE EXCEPTION
            'FAIL 06: Vista previa incorrecta: %',
            v_resultado;

    END IF;


    -- Obtener el estado posterior.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_posterior;


    -- Garantizar que no se ha modificado ningun dato.

    IF v_estado_anterior
       IS DISTINCT FROM v_estado_posterior THEN

        RAISE EXCEPTION
            'FAIL 06: La vista previa ha modificado datos';

    END IF;


    -- Guardar la huella para la siguiente prueba.

    PERFORM pg_catalog.set_config(
        'gestdevol.test_economico_huella',
        v_resultado->>'huella',
        TRUE
    );


    RAISE NOTICE
        'PASS 06: Vista previa correcta y sin modificaciones';

END;

$test$;
-- ============================================================
-- 7. CONFIRMAR MODIFICACION ECONOMICA MASIVA
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_huella TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_huella'
        );

    v_resultado JSONB;

    v_operacion_id UUID;

    v_formularios_antes JSONB;
    v_formularios_despues JSONB;

BEGIN

    -- Guardar los formularios antes de la operacion,
    -- excluyendo los dos campos que pueden modificarse.

    SELECT pg_catalog.jsonb_agg(
        (
            pg_catalog.to_jsonb(f)
            - 'importe_semanal_aplicado'
            - 'updated_at'
        )
        ORDER BY f.id
    )
    INTO v_formularios_antes
    FROM public.formularios f;


    -- Confirmar la operacion masiva.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            25.00,

            TRUE,
            TRUE,
            TRUE, -- p_actualizar_configuracion
            TRUE,
            v_huella,
            FALSE
        );


    -- Comprobar el resultado.

    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'voluntarios_seleccionados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'pendientes_actualizados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'completados_actualizados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'formularios_actualizados')::INTEGER
           IS DISTINCT FROM 4

       OR v_resultado->>'operacion_id' IS NULL THEN

        RAISE EXCEPTION
            'FAIL 07: Resultado masivo incorrecto: %',
            v_resultado;

    END IF;


    -- Comprobar los importes de los formularios afectados.

    IF (
        SELECT COUNT(*)
        FROM public.formularios f
        WHERE f.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2'
        )
        AND (f.year, f.month) >= (2026, 9)
        AND (f.year, f.month) <= (2027, 0)
        AND f.importe_semanal_aplicado = 25.00
    ) <> 4 THEN

        RAISE EXCEPTION
            'FAIL 07: Formularios no actualizados correctamente';

    END IF;


    -- Comprobar que los formularios restantes no cambian.

    IF EXISTS (
        SELECT 1
        FROM public.formularios f
        WHERE f.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2',
            v_prefijo || '_vol3',
            v_prefijo || '_vol4'
        )
        AND NOT (
            f.username IN (
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            )
            AND (f.year, f.month) >= (2026, 9)
            AND (f.year, f.month) <= (2027, 0)
        )
        AND f.importe_semanal_aplicado
            IS DISTINCT FROM 15.00
    ) THEN

        RAISE EXCEPTION
            'FAIL 07: Se han modificado formularios no seleccionados';

    END IF;


    -- Comprobar que no se han modificado otros campos.

    SELECT pg_catalog.jsonb_agg(
        (
            pg_catalog.to_jsonb(f)
            - 'importe_semanal_aplicado'
            - 'updated_at'
        )
        ORDER BY f.id
    )
    INTO v_formularios_despues
    FROM public.formularios f;


    IF v_formularios_antes
       IS DISTINCT FROM v_formularios_despues THEN

        RAISE EXCEPTION
            'FAIL 07: Se han alterado datos ajenos al importe';

    END IF;


    -- Guardar el identificador para las pruebas de auditoria.

    v_operacion_id :=
        (v_resultado->>'operacion_id')::UUID;

    PERFORM pg_catalog.set_config(
        'gestdevol.test_economico_operacion',
        v_operacion_id::TEXT,
        TRUE
    );


    RAISE NOTICE
        'PASS 07: Modificacion masiva e integridad correctas';

END;

$test$;
-- ============================================================
-- 8. VERIFICAR INTERVALOS Y RESTAURACION DE IMPORTES
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_fila RECORD;
    v_importe NUMERIC;

BEGIN

    FOR v_fila IN

        SELECT *
        FROM (
            VALUES

                -- Voluntario 1.

                ('vol1', 2026, 8, 15.00),
                ('vol1', 2026, 9, 25.00),
                ('vol1', 2026, 10, 25.00),
                ('vol1', 2026, 11, 25.00),
                ('vol1', 2027, 0, 25.00),
                ('vol1', 2027, 1, 30.00),
                ('vol1', 2027, 2, 30.00),

                -- Voluntario 2.

                ('vol2', 2026, 8, 15.00),
                ('vol2', 2026, 9, 25.00),
                ('vol2', 2026, 10, 25.00),
                ('vol2', 2026, 11, 25.00),
                ('vol2', 2027, 0, 25.00),
                ('vol2', 2027, 1, 18.00),
                ('vol2', 2027, 2, 18.00),

                -- Voluntario no seleccionado.

                ('vol3', 2026, 9, 15.00),
                ('vol3', 2027, 0, 15.00),
                ('vol3', 2027, 1, 15.00),

                -- Voluntario de otro club.

                ('vol4', 2026, 8, 15.00),
                ('vol4', 2026, 9, 40.00),
                ('vol4', 2027, 0, 40.00),
                ('vol4', 2027, 1, 40.00)

        ) AS esperado(
            voluntario,
            year,
            month,
            importe
        )

    LOOP

        v_importe :=
            public.obtener_importe_semanal_vigente(

                CASE
                    WHEN v_fila.voluntario = 'vol4'
                    THEN v_prefijo || '_b'
                    ELSE v_prefijo || '_a'
                END,

                v_prefijo || '_' || v_fila.voluntario,

                v_fila.year,
                v_fila.month

            );


        IF v_importe
           IS DISTINCT FROM v_fila.importe THEN

            RAISE EXCEPTION
                'FAIL 08: Usuario %, periodo %/%, esperado %, obtenido %',
                v_fila.voluntario,
                v_fila.year,
                v_fila.month + 1,
                v_fila.importe,
                v_importe;

        END IF;

    END LOOP;


    RAISE NOTICE
        'PASS 08: Intervalos y 21 importes verificados';

END;

$test$;
-- ============================================================
-- 9. VERIFICAR HISTORIAL Y AUDITORIA
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_operacion UUID :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_operacion'
        )::UUID;

BEGIN

    -- Debe existir un registro economico por voluntario.

    IF (
        SELECT COUNT(*)
        FROM public.historial_configuracion_economica h
        WHERE h.operacion_id = v_operacion
    ) <> 2 THEN

        RAISE EXCEPTION
            'FAIL 09: Numero incorrecto de registros economicos';

    END IF;


    -- Comprobar los datos de auditoria.

    IF EXISTS (
        SELECT 1
        FROM public.historial_configuracion_economica h
        WHERE h.operacion_id = v_operacion
        AND (
            h.club_code
                IS DISTINCT FROM (v_prefijo || '_a')

            OR h.username_en_el_cambio NOT IN (
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            )

            OR h.modificado_por
                IS DISTINCT FROM (v_prefijo || '_lider_a')

            OR h.year IS DISTINCT FROM 2026
            OR h.month IS DISTINCT FROM 9

            OR h.year_fin IS DISTINCT FROM 2027
            OR h.month_fin IS DISTINCT FROM 0

            OR h.importe_anterior IS DISTINCT FROM 15.00
            OR h.importe_nuevo IS DISTINCT FROM 25.00

            OR h.actualizar_pendientes IS DISTINCT FROM TRUE
            OR h.actualizar_completados IS DISTINCT FROM TRUE

            OR h.formularios_actualizados IS DISTINCT FROM 2

            OR h.formularios_pendientes_actualizados
                IS DISTINCT FROM 1

            OR h.formularios_completados_actualizados
                IS DISTINCT FROM 1

            OR h.configuracion_anterior IS NULL
            OR h.configuracion_nueva IS NULL

            OR h.configuracion_anterior
                IS NOT DISTINCT FROM h.configuracion_nueva
        )
    ) THEN

        RAISE EXCEPTION
            'FAIL 09: Auditoria economica incorrecta';

    END IF;


    -- Debe existir una correccion por formulario modificado.

    IF (
        SELECT COUNT(*)
        FROM public.historial_correcciones h
        WHERE h.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2'
        )
    ) <> 4 THEN

        RAISE EXCEPTION
            'FAIL 09: Numero incorrecto de correcciones';

    END IF;


    -- Comprobar los importes anteriores y nuevos.

    IF EXISTS (
        SELECT 1
        FROM public.historial_correcciones h
        JOIN public.formularios f
            ON f.id = h.formulario_id
        WHERE h.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2'
        )
        AND (
            h.modificado_por
                IS DISTINCT FROM (v_prefijo || '_lider_a')

            OR (h.datos_anteriores
                ->>'importe_semanal_aplicado')::NUMERIC
                IS DISTINCT FROM 15.00

            OR (h.datos_nuevos
                ->>'importe_semanal_aplicado')::NUMERIC
                IS DISTINCT FROM 25.00

            OR (h.datos_anteriores->>'completado')::BOOLEAN
                IS DISTINCT FROM f.completado

            OR (h.datos_nuevos->>'completado')::BOOLEAN
                IS DISTINCT FROM f.completado

            OR (
                h.datos_anteriores
                - 'importe_semanal_aplicado'
            ) IS DISTINCT FROM (
                h.datos_nuevos
                - 'importe_semanal_aplicado'
            )

            OR h.estado IS DISTINCT FROM 'pendiente'
        )
    ) THEN

        RAISE EXCEPTION
            'FAIL 09: Historial de correcciones incorrecto';

    END IF;


    RAISE NOTICE
        'PASS 09: Historial economico y correcciones correctos';

END;

$test$;
-- ============================================================
-- 10. CREAR FORMULARIOS CON LOS NUEVOS IMPORTES
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_fila RECORD;
    v_importe NUMERIC;

BEGIN

    FOR v_fila IN

        SELECT *
        FROM (
            VALUES

                -- Dentro del intervalo modificado.

                ('vol1', 2026, 11, 25.00),
                ('vol1', 2027, 0, 25.00),
                ('vol2', 2026, 10, 25.00),
                ('vol2', 2027, 0, 25.00),

                -- Despues del intervalo.

                ('vol1', 2027, 2, 30.00),
                ('vol2', 2027, 1, 18.00),

                -- Antes del intervalo.

                ('vol2', 2026, 8, 15.00),

                -- Voluntario no seleccionado.

                ('vol3', 2027, 0, 15.00),

                -- Voluntario de otro club.

                ('vol4', 2027, 0, 40.00)

        ) AS esperado(
            voluntario,
            year,
            month,
            importe
        )

    LOOP

        INSERT INTO public.formularios (
            username,
            year,
            month,
            asistencia,
            semanas,
            completado,
            importe_semanal_aplicado
        )
        VALUES (
            v_prefijo || '_' || v_fila.voluntario,
            v_fila.year,
            v_fila.month,
            8,
            4,
            FALSE,
            999.00
        )
        RETURNING importe_semanal_aplicado
        INTO v_importe;


        IF v_importe
           IS DISTINCT FROM v_fila.importe THEN

            RAISE EXCEPTION
                'FAIL 10: Usuario %, periodo %/%, esperado %, obtenido %',
                v_fila.voluntario,
                v_fila.year,
                v_fila.month + 1,
                v_fila.importe,
                v_importe;

        END IF;

    END LOOP;


    RAISE NOTICE
        'PASS 10: Nueve formularios nuevos con importes correctos';

END;

$test$;
-- ============================================================
-- 11. RECHAZAR VISTAS PREVIAS OBSOLETAS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_huella TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_huella'
        );

    v_estado_anterior JSONB;
    v_estado_posterior JSONB;

BEGIN

    -- Guardar el estado actual.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_anterior;


    -- Intentar reutilizar la huella anterior.

    BEGIN

        PERFORM public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            25.00,

            TRUE,
            TRUE,
            TRUE, -- p_actualizar_configuracion
            TRUE,
            v_huella,
            FALSE
        );


        RAISE EXCEPTION
            'FAIL 11: Se ha aceptado una huella obsoleta';


    EXCEPTION

        WHEN SQLSTATE 'PT409' THEN

            RAISE NOTICE
                'Conflicto de version detectado correctamente';

    END;


    -- Comprobar el estado posterior.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_posterior;


    IF v_estado_anterior
       IS DISTINCT FROM v_estado_posterior THEN

        RAISE EXCEPTION
            'FAIL 11: El conflicto ha modificado datos';

    END IF;


    RAISE NOTICE
        'PASS 11: Huella obsoleta rechazada sin modificaciones';

END;

$test$;
-- ============================================================
-- 12. EXIGIR CONFIRMACION PARA FORMULARIOS COMPLETADOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_huella TEXT;

    v_estado_anterior JSONB;
    v_estado_posterior JSONB;

BEGIN

    -- Obtener una vista previa actualizada.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            35.00,

            TRUE,
            TRUE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );


    v_huella := v_resultado->>'huella';


    IF v_huella IS NULL

       OR (v_resultado->>'completados_afectados')::INTEGER
           IS DISTINCT FROM 2 THEN

        RAISE EXCEPTION
            'FAIL 12: Vista previa incorrecta';

    END IF;


    -- Guardar el estado anterior.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_anterior;


    -- Intentar modificar sin confirmar los completados.

    BEGIN

        PERFORM public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            35.00,

            TRUE,
            TRUE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            v_huella,
            FALSE
        );


        RAISE EXCEPTION
            'FAIL 12: Se han permitido cambios sin confirmacion';


    EXCEPTION

        WHEN SQLSTATE '22023' THEN

            RAISE NOTICE
                'Confirmacion obligatoria exigida correctamente';

    END;


    -- Obtener el estado posterior.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_posterior;


    IF v_estado_anterior
       IS DISTINCT FROM v_estado_posterior THEN

        RAISE EXCEPTION
            'FAIL 12: Se han modificado datos sin confirmacion';

    END IF;


    RAISE NOTICE
        'PASS 12: Confirmacion obligatoria e integridad correctas';

END;

$test$;
-- ============================================================
-- 13. MODIFICAR EXCLUSIVAMENTE FORMULARIOS PENDIENTES
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_huella TEXT;

    v_completados_antes JSONB;
    v_completados_despues JSONB;

BEGIN

    -- Guardar los formularios completados.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_completados_antes
    FROM public.formularios f
    WHERE f.completado IS TRUE;


    -- Obtener vista previa.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            28.00,

            TRUE,
            FALSE,
            FALSE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );


    IF (v_resultado->>'pendientes_afectados')::INTEGER
           IS DISTINCT FROM 6

       OR (v_resultado->>'completados_afectados')::INTEGER
           IS DISTINCT FROM 0

       OR v_resultado->>'huella' IS NULL THEN

        RAISE EXCEPTION
            'FAIL 13: Vista previa incorrecta: %',
            v_resultado;

    END IF;


    v_huella := v_resultado->>'huella';


    -- Confirmar exclusivamente los pendientes.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            28.00,

            TRUE,
            FALSE,
            FALSE, -- p_actualizar_configuracion
            FALSE,
            v_huella,
            FALSE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'pendientes_actualizados')::INTEGER
           IS DISTINCT FROM 6

       OR (v_resultado->>'completados_actualizados')::INTEGER
           IS DISTINCT FROM 0

       OR (v_resultado->>'formularios_actualizados')::INTEGER
           IS DISTINCT FROM 6 THEN

        RAISE EXCEPTION
            'FAIL 13: Actualizacion incorrecta: %',
            v_resultado;

    END IF;


    -- Comprobar el importe de los pendientes.

    IF (
        SELECT COUNT(*)
        FROM public.formularios f
        WHERE f.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2'
        )
        AND (f.year, f.month) >= (2026, 9)
        AND (f.year, f.month) <= (2027, 0)
        AND f.completado IS FALSE
        AND f.importe_semanal_aplicado = 28.00
    ) <> 6 THEN

        RAISE EXCEPTION
            'FAIL 13: Importes pendientes incorrectos';

    END IF;


    -- Verificar que los completados siguen intactos.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_completados_despues
    FROM public.formularios f
    WHERE f.completado IS TRUE;


    IF v_completados_antes
       IS DISTINCT FROM v_completados_despues THEN

        RAISE EXCEPTION
            'FAIL 13: Se han modificado formularios completados';

    END IF;


    RAISE NOTICE
        'PASS 13: Modificacion exclusiva de pendientes correcta';

END;

$test$;
-- ============================================================
-- 14. MODIFICAR EXCLUSIVAMENTE FORMULARIOS COMPLETADOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_huella TEXT;

    v_pendientes_antes JSONB;
    v_pendientes_despues JSONB;

    v_completados_antes JSONB;
    v_completados_despues JSONB;

BEGIN

    -- Guardar los formularios pendientes.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_pendientes_antes
    FROM public.formularios f
    WHERE f.completado IS FALSE;


    -- Guardar los datos protegidos de los completados.

    SELECT pg_catalog.jsonb_agg(
        (
            pg_catalog.to_jsonb(f)
            - 'importe_semanal_aplicado'
            - 'updated_at'
        )
        ORDER BY f.id
    )
    INTO v_completados_antes
    FROM public.formularios f
    WHERE f.completado IS TRUE;


    -- Obtener vista previa.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            32.00,

            FALSE,
            TRUE,
            FALSE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );


    IF (v_resultado->>'pendientes_afectados')::INTEGER
           IS DISTINCT FROM 0

       OR (v_resultado->>'completados_afectados')::INTEGER
           IS DISTINCT FROM 2

       OR v_resultado->>'huella' IS NULL THEN

        RAISE EXCEPTION
            'FAIL 14: Vista previa incorrecta: %',
            v_resultado;

    END IF;


    v_huella := v_resultado->>'huella';


    -- Confirmar exclusivamente los completados.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            32.00,

            FALSE,
            TRUE,
            FALSE, -- p_actualizar_configuracion
            TRUE,
            v_huella,
            FALSE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'pendientes_actualizados')::INTEGER
           IS DISTINCT FROM 0

       OR (v_resultado->>'completados_actualizados')::INTEGER
           IS DISTINCT FROM 2

       OR (v_resultado->>'formularios_actualizados')::INTEGER
           IS DISTINCT FROM 2 THEN

        RAISE EXCEPTION
            'FAIL 14: Actualizacion incorrecta: %',
            v_resultado;

    END IF;


    -- Comprobar los nuevos importes.

    IF (
        SELECT COUNT(*)
        FROM public.formularios f
        WHERE f.username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2'
        )
        AND (f.year, f.month) >= (2026, 9)
        AND (f.year, f.month) <= (2027, 0)
        AND f.completado IS TRUE
        AND f.importe_semanal_aplicado = 32.00
    ) <> 2 THEN

        RAISE EXCEPTION
            'FAIL 14: Importes completados incorrectos';

    END IF;


    -- Comprobar que los pendientes siguen intactos.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_pendientes_despues
    FROM public.formularios f
    WHERE f.completado IS FALSE;


    IF v_pendientes_antes
       IS DISTINCT FROM v_pendientes_despues THEN

        RAISE EXCEPTION
            'FAIL 14: Se han modificado formularios pendientes';

    END IF;


    -- Comprobar que los completados no se han reabierto.

    SELECT pg_catalog.jsonb_agg(
        (
            pg_catalog.to_jsonb(f)
            - 'importe_semanal_aplicado'
            - 'updated_at'
        )
        ORDER BY f.id
    )
    INTO v_completados_despues
    FROM public.formularios f
    WHERE f.completado IS TRUE;


    IF v_completados_antes
       IS DISTINCT FROM v_completados_despues THEN

        RAISE EXCEPTION
            'FAIL 14: Se han alterado datos protegidos';

    END IF;


    RAISE NOTICE
        'PASS 14: Modificacion exclusiva de completados correcta';

END;

$test$;
-- ============================================================
-- 15. MODIFICAR SOLO LA CONFIGURACION ECONOMICA
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_huella TEXT;

    v_formularios_antes JSONB;
    v_formularios_despues JSONB;

    v_correcciones_antes BIGINT;
    v_correcciones_despues BIGINT;

BEGIN

    -- Guardar los formularios existentes.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_formularios_antes
    FROM public.formularios f;


    SELECT COUNT(*)
    INTO v_correcciones_antes
    FROM public.historial_correcciones;


    -- Obtener vista previa.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            36.00,

            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );


    IF (v_resultado->>'formularios_afectados')::INTEGER
           IS DISTINCT FROM 0

       OR v_resultado->>'huella' IS NULL THEN

        RAISE EXCEPTION
            'FAIL 15: Vista previa incorrecta: %',
            v_resultado;

    END IF;


    v_huella := v_resultado->>'huella';


    -- Confirmar el cambio de configuracion.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol1',
                v_prefijo || '_vol2'
            ],

            2026, 9,
            2027, 0,

            36.00,

            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            v_huella,
            FALSE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'formularios_actualizados')::INTEGER
           IS DISTINCT FROM 0 THEN

        RAISE EXCEPTION
            'FAIL 15: Resultado incorrecto: %',
            v_resultado;

    END IF;


    -- Comprobar la nueva configuracion.

    IF public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol1',
        2026, 9
    ) IS DISTINCT FROM 36.00

    OR public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol2',
        2027, 0
    ) IS DISTINCT FROM 36.00 THEN

        RAISE EXCEPTION
            'FAIL 15: Configuracion no actualizada';

    END IF;


    -- Comprobar que los formularios siguen intactos.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_formularios_despues
    FROM public.formularios f;


    IF v_formularios_antes
       IS DISTINCT FROM v_formularios_despues THEN

        RAISE EXCEPTION
            'FAIL 15: Se han modificado formularios existentes';

    END IF;


    -- No deben generarse correcciones de formularios.

    SELECT COUNT(*)
    INTO v_correcciones_despues
    FROM public.historial_correcciones;


    IF v_correcciones_antes
       IS DISTINCT FROM v_correcciones_despues THEN

        RAISE EXCEPTION
            'FAIL 15: Se han generado correcciones indebidas';

    END IF;


    RAISE NOTICE
        'PASS 15: Configuracion actualizada sin alterar formularios';

END;

$test$;
-- ============================================================
-- 16. CONFIGURACION ECONOMICA POR PERIODO INDEFINIDO
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_huella TEXT;

    v_formularios_antes JSONB;
    v_formularios_despues JSONB;

BEGIN

    -- Guardar los formularios existentes.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_formularios_antes
    FROM public.formularios f;


    -- Vista previa sin fecha de finalizacion.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol3'
            ],

            2027, 3,
            NULL, NULL,

            45.00,

            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR v_resultado->>'periodo_indefinido'
           IS DISTINCT FROM 'true'

       OR v_resultado->>'huella' IS NULL THEN

        RAISE EXCEPTION
            'FAIL 16: Vista previa indefinida incorrecta: %',
            v_resultado;

    END IF;


    v_huella := v_resultado->>'huella';


    -- Confirmar configuracion indefinida.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',

            ARRAY[
                v_prefijo || '_vol3'
            ],

            2027, 3,
            NULL, NULL,

            45.00,

            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            v_huella,
            FALSE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'formularios_actualizados')::INTEGER
           IS DISTINCT FROM 0 THEN

        RAISE EXCEPTION
            'FAIL 16: Configuracion indefinida incorrecta';

    END IF;


    -- Comprobar el mes anterior.

    IF public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol3',
        2027, 2
    ) IS DISTINCT FROM 15.00 THEN

        RAISE EXCEPTION
            'FAIL 16: Se ha modificado un mes anterior';

    END IF;


    -- Comprobar el inicio y los periodos posteriores.

    IF public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol3',
        2027, 3
    ) IS DISTINCT FROM 45.00

    OR public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol3',
        2028, 0
    ) IS DISTINCT FROM 45.00

    OR public.obtener_importe_semanal_vigente(
        v_prefijo || '_a',
        v_prefijo || '_vol3',
        2050, 0
    ) IS DISTINCT FROM 45.00 THEN

        RAISE EXCEPTION
            'FAIL 16: Importe indefinido incorrecto';

    END IF;


    -- Comprobar que los formularios siguen intactos.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_formularios_despues
    FROM public.formularios f;


    IF v_formularios_antes
       IS DISTINCT FROM v_formularios_despues THEN

        RAISE EXCEPTION
            'FAIL 16: Se han alterado formularios existentes';

    END IF;


    RAISE NOTICE
        'PASS 16: Configuracion indefinida correcta';

END;

$test$;
-- ============================================================
-- 17. IMPORTES DE CERO Y OPERACIONES SIN CAMBIOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_resultado JSONB;
    v_huella TEXT;

    v_estado_anterior JSONB;
    v_estado_posterior JSONB;

BEGIN

    -- Obtener vista previa para establecer 0 euros.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',
            ARRAY[v_prefijo || '_vol3'],
            2027, 3,
            NULL, NULL,
            0.00,
            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );

    v_huella := v_resultado->>'huella';


    -- Confirmar el importe de cero euros.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',
            ARRAY[v_prefijo || '_vol3'],
            2027, 3,
            NULL, NULL,
            0.00,
            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            v_huella,
            FALSE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR public.obtener_importe_semanal_vigente(
           v_prefijo || '_a',
           v_prefijo || '_vol3',
           2027, 3
       ) IS DISTINCT FROM 0.00

       OR public.obtener_importe_semanal_vigente(
           v_prefijo || '_a',
           v_prefijo || '_vol3',
           2028, 0
       ) IS DISTINCT FROM 0.00

       OR public.obtener_importe_semanal_vigente(
           v_prefijo || '_a',
           v_prefijo || '_vol3',
           2027, 2
       ) IS DISTINCT FROM 15.00 THEN

        RAISE EXCEPTION
            'FAIL 17: Importe de cero euros incorrecto';

    END IF;


    -- Guardar el estado antes de repetir la operacion.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_anterior;


    -- Obtener una nueva vista previa con el mismo importe.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',
            ARRAY[v_prefijo || '_vol3'],
            2027, 3,
            NULL, NULL,
            0.00,
            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            NULL,
            TRUE
        );

    v_huella := v_resultado->>'huella';


    -- Repetir exactamente la misma operacion.

    v_resultado :=
        public.configurar_importes_masivos_seguro(
            v_prefijo || '_lider_a',
            ARRAY[v_prefijo || '_vol3'],
            2027, 3,
            NULL, NULL,
            0.00,
            FALSE,
            FALSE,
            TRUE, -- p_actualizar_configuracion
            FALSE,
            v_huella,
            FALSE
        );


    IF v_resultado->>'success'
           IS DISTINCT FROM 'true'

       OR (v_resultado->>'formularios_actualizados')::INTEGER
           IS DISTINCT FROM 0 THEN

        RAISE EXCEPTION
            'FAIL 17: Operacion repetida incorrecta';

    END IF;


    -- Comprobar que no se han generado cambios innecesarios.

    SELECT pg_catalog.jsonb_build_object(

        'configuraciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i) ORDER BY i.id
            )
            FROM public.importes_semanales_voluntarios i
        ),

        'formularios', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(f) ORDER BY f.id
            )
            FROM public.formularios f
        ),

        'historial_economico', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_configuracion_economica h
        ),

        'historial_correcciones', (
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(h) ORDER BY h.id
            )
            FROM public.historial_correcciones h
        )

    )
    INTO v_estado_posterior;


    IF v_estado_anterior
       IS DISTINCT FROM v_estado_posterior THEN

        RAISE EXCEPTION
            'FAIL 17: Operacion sin cambios ha modificado datos';

    END IF;


    RAISE NOTICE
        'PASS 17: Importe cero y operaciones sin cambios correctos';

END;

$test$;
-- ============================================================
-- 18. VALIDAR PARAMETROS INCORRECTOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_caso RECORD;
    v_total INTEGER := 0;

BEGIN

    FOR v_caso IN

        SELECT *
        FROM (
            VALUES

                -- Importes incorrectos.

                ('Importe negativo',
                 2026, 9, 2027, 0, -5.00::NUMERIC),

                ('Tres decimales',
                 2026, 9, 2027, 0, 15.123::NUMERIC),

                ('Importe excesivo',
                 2026, 9, 2027, 0, 100000000::NUMERIC),

                ('Importe NaN',
                 2026, 9, 2027, 0, 'NaN'::NUMERIC),

                ('Importe infinito',
                 2026, 9, 2027, 0, 'Infinity'::NUMERIC),

                ('Importe infinito negativo',
                 2026, 9, 2027, 0, '-Infinity'::NUMERIC),

                ('Importe nulo',
                 2026, 9, 2027, 0, NULL::NUMERIC),

                -- Fechas incorrectas.

                ('Mes inicial negativo',
                 2026, -1, 2027, 0, 25.00),

                ('Mes inicial superior a 11',
                 2026, 12, 2027, 0, 25.00),

                ('Mes final incorrecto',
                 2026, 9, 2027, 12, 25.00),

                ('Anio inicial incorrecto',
                 1999, 9, 2027, 0, 25.00),

                ('Anio final incorrecto',
                 2026, 9, 2101, 0, 25.00),

                ('Intervalo invertido',
                 2027, 0, 2026, 9, 25.00),

                ('Fecha final incompleta',
                 2026, 9, 2027, NULL, 25.00),

                ('Fecha final sin anio',
                 2026, 9, NULL, 0, 25.00),

                ('Anio inicial nulo',
                 NULL, 9, 2027, 0, 25.00),

                ('Mes inicial nulo',
                 2026, NULL, 2027, 0, 25.00)

        ) AS casos(
            nombre,
            year_inicio,
            month_inicio,
            year_fin,
            month_fin,
            importe
        )

    LOOP

        BEGIN

            PERFORM public.configurar_importes_masivos_seguro(
                v_prefijo || '_lider_a',

                ARRAY[v_prefijo || '_vol1'],

                v_caso.year_inicio,
                v_caso.month_inicio,

                v_caso.year_fin,
                v_caso.month_fin,

                v_caso.importe,

                TRUE,
                FALSE,
                TRUE, -- p_actualizar_configuracion
                FALSE,
                NULL,
                TRUE
            );


            RAISE EXCEPTION
                'FAIL 18: Parametro incorrecto aceptado: %',
                v_caso.nombre;


        EXCEPTION

            WHEN SQLSTATE '22023' THEN

                v_total := v_total + 1;

                RAISE NOTICE
                    'Parametro rechazado correctamente: %',
                    v_caso.nombre;

        END;

    END LOOP;


    IF v_total <> 17 THEN

        RAISE EXCEPTION
            'FAIL 18: Numero incorrecto de validaciones';

    END IF;


    RAISE NOTICE
        'PASS 18: Los 17 parametros incorrectos fueron rechazados';

END;

$test$;
-- ============================================================
-- 19. VALIDAR USUARIOS SELECCIONADOS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_caso RECORD;
    v_total INTEGER := 0;
    v_error TEXT;

BEGIN

    FOR v_caso IN

        SELECT *
        FROM (
            VALUES

                (
                    'Seleccion vacia',
                    ARRAY[]::TEXT[],
                    '22023'
                ),

                (
                    'Seleccion nula',
                    NULL::TEXT[],
                    '22023'
                ),

                (
                    'Usuario nulo',
                    ARRAY[NULL::TEXT],
                    '22023'
                ),

                (
                    'Usuario vacio',
                    ARRAY[''],
                    '22023'
                ),

                (
                    'Usuario duplicado',
                    ARRAY[
                        v_prefijo || '_vol1',
                        v_prefijo || '_vol1'
                    ],
                    '22023'
                ),

                (
                    'Usuario inexistente',
                    ARRAY[
                        v_prefijo || '_inexistente'
                    ],
                    '42501'
                ),

                (
                    'Voluntario de otro club',
                    ARRAY[
                        v_prefijo || '_vol4'
                    ],
                    '42501'
                ),

                (
                    'Seleccion mixta entre clubes',
                    ARRAY[
                        v_prefijo || '_vol1',
                        v_prefijo || '_vol4'
                    ],
                    '42501'
                ),

                (
                    'Administrador seleccionado',
                    ARRAY[
                        v_prefijo || '_admin'
                    ],
                    '42501'
                ),

                (
                    'Lider seleccionado',
                    ARRAY[
                        v_prefijo || '_lider_a'
                    ],
                    '42501'
                )

        ) AS casos(
            nombre,
            usuarios,
            codigo_esperado
        )

    LOOP

        v_error := NULL;

        BEGIN

            PERFORM public.configurar_importes_masivos_seguro(
                v_prefijo || '_lider_a',

                v_caso.usuarios,

                2026, 9,
                2027, 0,

                50.00,

                TRUE,
                FALSE,
                TRUE, -- p_actualizar_configuracion
                FALSE,
                NULL,
                TRUE
            );

        EXCEPTION

            WHEN OTHERS THEN

                GET STACKED DIAGNOSTICS
                    v_error = RETURNED_SQLSTATE;

        END;


        IF v_error
           IS DISTINCT FROM v_caso.codigo_esperado THEN

            RAISE EXCEPTION
                'FAIL 19: Caso %, esperado %, obtenido %',
                v_caso.nombre,
                v_caso.codigo_esperado,
                v_error;

        END IF;


        v_total := v_total + 1;

        RAISE NOTICE
            'Seleccion rechazada correctamente: %',
            v_caso.nombre;

    END LOOP;


    IF v_total <> 10 THEN

        RAISE EXCEPTION
            'FAIL 19: Numero incorrecto de validaciones';

    END IF;


    RAISE NOTICE
        'PASS 19: Diez selecciones incorrectas rechazadas';

END;

$test$;
-- ============================================================
-- 20. SEGURIDAD DE ROLES Y PERMISOS RPC
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_actor TEXT;
    v_rol TEXT;
    v_funcion TEXT;
    v_resultado JSONB;

BEGIN

    -- Comprobar actores no autorizados.

    FOREACH v_actor IN ARRAY ARRAY[
        v_prefijo || '_admin',
        v_prefijo || '_vol1',
        v_prefijo || '_inexistente',
        'superadmin'
    ]

    LOOP

        -- Rechazar consulta economica.

        BEGIN

            PERFORM
                public.consultar_configuracion_economica_masiva_seguro(
                    v_actor,
                    2026,
                    9
                );

            RAISE EXCEPTION
                'FAIL 20: Consulta permitida al actor %',
                v_actor;

        EXCEPTION

            WHEN SQLSTATE '42501' THEN
                NULL;

        END;


        -- Rechazar configuracion economica.

        BEGIN

            PERFORM public.configurar_importes_masivos_seguro(
                v_actor,
                ARRAY[v_prefijo || '_vol1'],
                2026, 9,
                2027, 0,
                50.00,
                TRUE,
                FALSE,
                TRUE, -- p_actualizar_configuracion
                FALSE,
                NULL,
                TRUE
            );

            RAISE EXCEPTION
                'FAIL 20: Configuracion permitida al actor %',
                v_actor;

        EXCEPTION

            WHEN SQLSTATE '42501' THEN
                NULL;

        END;

    END LOOP;


    -- Comprobar que el lider B solo consulta su club.

    v_resultado :=
        public.consultar_configuracion_economica_masiva_seguro(
            v_prefijo || '_lider_b',
            2026,
            9
        );

    IF v_resultado->>'club_code'
           IS DISTINCT FROM (v_prefijo || '_b')

       OR pg_catalog.jsonb_array_length(
           v_resultado->'voluntarios'
       ) IS DISTINCT FROM 1

       OR v_resultado->'voluntarios'->0->>'username'
           IS DISTINCT FROM (v_prefijo || '_vol4') THEN

        RAISE EXCEPTION
            'FAIL 20: Aislamiento del lider B incorrecto';

    END IF;


    -- Comprobar permisos de las funciones publicas.

    FOREACH v_funcion IN ARRAY ARRAY[

        'public.consultar_configuracion_economica_masiva_seguro(text,integer,integer)',

        'public.configurar_importes_masivos_seguro(text,text[],integer,integer,integer,integer,numeric,boolean,boolean,boolean,boolean,text,boolean)'

    ]

    LOOP

        FOREACH v_rol IN ARRAY ARRAY[
            'anon',
            'authenticated'
        ]

        LOOP

            IF pg_catalog.has_function_privilege(
                v_rol,
                v_funcion,
                'EXECUTE'
            ) THEN

                RAISE EXCEPTION
                    'FAIL 20: Permiso indebido para % en %',
                    v_rol,
                    v_funcion;

            END IF;

        END LOOP;


        IF NOT pg_catalog.has_function_privilege(
            'service_role',
            v_funcion,
            'EXECUTE'
        ) THEN

            RAISE EXCEPTION
                'FAIL 20: service_role no puede ejecutar %',
                v_funcion;

        END IF;

    END LOOP;


    -- Comprobar que la funcion interna de huella
    -- no puede ejecutarse directamente.

    FOREACH v_rol IN ARRAY ARRAY[
        'anon',
        'authenticated',
        'service_role'
    ]

    LOOP

        IF pg_catalog.has_function_privilege(
            v_rol,
            'public.obtener_huella_economica_masiva(text,text[],integer,integer,integer,integer,numeric,boolean,boolean,boolean)',
            'EXECUTE'
        ) THEN

            RAISE EXCEPTION
                'FAIL 20: Acceso indebido a huella por %',
                v_rol;

        END IF;

    END LOOP;


    RAISE NOTICE
        'PASS 20: Roles, aislamiento y permisos RPC correctos';

END;

$test$;

-- ============================================================
-- 21. PROTEGER EL IMPORTE CONTRA MODIFICACIONES DIRECTAS
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

    v_formulario RECORD;
    v_total INTEGER := 0;

    v_estado_anterior JSONB;
    v_estado_posterior JSONB;

BEGIN

    -- Guardar el estado inicial.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_estado_anterior
    FROM public.formularios f;


    -- Eliminar temporalmente cualquier autorizacion economica.

    PERFORM pg_catalog.set_config(
        'gestdevol.economic_update',
        '',
        TRUE
    );


    -- Probar un formulario completado y otro pendiente.

    FOR v_formulario IN

        SELECT f.id, f.completado
        FROM public.formularios f
        WHERE f.username = v_prefijo || '_vol1'
        AND f.year = 2026
        AND f.month IN (9, 10)
        ORDER BY f.id

    LOOP

        BEGIN

            UPDATE public.formularios
            SET importe_semanal_aplicado = 999.00
            WHERE id = v_formulario.id;


            RAISE EXCEPTION
                'FAIL 21: Modificacion directa permitida';


        EXCEPTION

            WHEN SQLSTATE '42501' THEN

                v_total := v_total + 1;

                RAISE NOTICE
                    'Modificacion directa rechazada: formulario %',
                    v_formulario.id;

        END;

    END LOOP;


    IF v_total <> 2 THEN

        RAISE EXCEPTION
            'FAIL 21: Numero incorrecto de comprobaciones';

    END IF;


    -- Verificar que ningun formulario ha cambiado.

    SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(f) ORDER BY f.id
    )
    INTO v_estado_posterior
    FROM public.formularios f;


    IF v_estado_anterior
       IS DISTINCT FROM v_estado_posterior THEN

        RAISE EXCEPTION
            'FAIL 21: Se han modificado datos protegidos';

    END IF;


    RAISE NOTICE
        'PASS 21: Modificaciones directas rechazadas';

END;

$test$;
-- ============================================================
-- 22. COMPROBACION FINAL DE INTEGRIDAD
-- ============================================================

DO $test$

DECLARE

    v_prefijo TEXT :=
        pg_catalog.current_setting(
            'gestdevol.test_economico_prefijo'
        );

BEGIN

    -- Comprobar los dos clubes temporales.

    IF (
        SELECT COUNT(*)
        FROM public.clubs
        WHERE club_code IN (
            v_prefijo || '_a',
            v_prefijo || '_b'
        )
    ) <> 2 THEN

        RAISE EXCEPTION
            'FAIL 22: Numero incorrecto de clubes';

    END IF;


    -- Comprobar los siete usuarios temporales.

    IF (
        SELECT COUNT(*)
        FROM public.users
        WHERE club_code IN (
            v_prefijo || '_a',
            v_prefijo || '_b'
        )
    ) <> 7 THEN

        RAISE EXCEPTION
            'FAIL 22: Numero incorrecto de usuarios';

    END IF;


    -- Comprobar los dieciseis formularios temporales.

    IF (
        SELECT COUNT(*)
        FROM public.formularios
        WHERE username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2',
            v_prefijo || '_vol3',
            v_prefijo || '_vol4'
        )
    ) <> 16 THEN

        RAISE EXCEPTION
            'FAIL 22: Numero incorrecto de formularios';

    END IF;


    -- Comprobar la integridad de los estados.

    IF (
        SELECT COUNT(*)
        FROM public.formularios
        WHERE username IN (
            v_prefijo || '_vol1',
            v_prefijo || '_vol2',
            v_prefijo || '_vol3',
            v_prefijo || '_vol4'
        )
        AND completado IS TRUE
    ) <> 3 THEN

        RAISE EXCEPTION
            'FAIL 22: Estados de formularios alterados';

    END IF;


    RAISE NOTICE
        'PASS 22: Integridad final correcta';

END;

$test$;


-- ============================================================
-- RESULTADO FINAL
-- ============================================================

SELECT
    'PASS: 22 bloques de pruebas superados'
    AS resultado;


-- ============================================================
-- DESHACER TODOS LOS CAMBIOS DE PRUEBA
-- ============================================================

ROLLBACK;