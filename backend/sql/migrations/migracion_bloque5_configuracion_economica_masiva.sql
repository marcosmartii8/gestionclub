-- ============================================================
-- GESTDEVOL 2.0
-- BLOQUE 5: CONFIGURACION ECONOMICA MASIVA
-- ============================================================

BEGIN;

-- Compartir bloqueo con las operaciones existentes.
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

-- ============================================================
-- A. AMPLIACION DEL HISTORIAL ECONOMICO
-- ============================================================

ALTER TABLE public.historial_configuracion_economica

    ADD COLUMN IF NOT EXISTS year_fin INTEGER,

    ADD COLUMN IF NOT EXISTS month_fin INTEGER,

    ADD COLUMN IF NOT EXISTS actualizar_completados
        BOOLEAN NOT NULL DEFAULT FALSE,

    ADD COLUMN IF NOT EXISTS actualizar_configuracion
        BOOLEAN NOT NULL DEFAULT TRUE,

    ADD COLUMN IF NOT EXISTS formularios_pendientes_actualizados
        INTEGER NOT NULL DEFAULT 0,

    ADD COLUMN IF NOT EXISTS formularios_completados_actualizados
        INTEGER NOT NULL DEFAULT 0,

    ADD COLUMN IF NOT EXISTS operacion_id UUID,

    ADD COLUMN IF NOT EXISTS configuracion_anterior JSONB,

    ADD COLUMN IF NOT EXISTS configuracion_nueva JSONB;


-- Adaptar los registros históricos existentes.

UPDATE public.historial_configuracion_economica
SET formularios_pendientes_actualizados =
    formularios_actualizados
WHERE operacion_id IS NULL
  AND actualizar_pendientes IS TRUE;


-- Validar los intervalos temporales.

ALTER TABLE public.historial_configuracion_economica

    ADD CONSTRAINT historial_economico_intervalo_ck
    CHECK (
        (
            year_fin IS NULL
            AND month_fin IS NULL
        )
        OR
        (
            year_fin IS NOT NULL
            AND month_fin IS NOT NULL
            AND year_fin BETWEEN 2000 AND 2100
            AND month_fin BETWEEN 0 AND 11
            AND (year_fin, month_fin) >= (year, month)
        )
    ),

    ADD CONSTRAINT historial_economico_recuentos_ck
    CHECK (
        formularios_pendientes_actualizados >= 0
        AND formularios_completados_actualizados >= 0
        AND (operacion_id IS NULL OR formularios_actualizados =
            formularios_pendientes_actualizados + formularios_completados_actualizados)
    );


-- Facilitar la consulta de operaciones masivas.

CREATE INDEX IF NOT EXISTS
    historial_economico_operacion_idx
ON public.historial_configuracion_economica (operacion_id)
WHERE operacion_id IS NOT NULL;
-- ============================================================
-- B. CONSULTA DE VOLUNTARIOS Y ESTADOS DE FORMULARIOS
-- ============================================================

CREATE OR REPLACE FUNCTION
public.consultar_configuracion_economica_masiva_seguro(
    p_actor TEXT,
    p_year INTEGER,
    p_month INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$

DECLARE
    v_actor public.users%ROWTYPE;
    v_resultado JSONB;

BEGIN

    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    -- Validar parametros.

    IF p_actor IS NULL
       OR pg_catalog.btrim(p_actor) = ''
       OR p_year IS NULL
       OR p_year NOT BETWEEN 2000 AND 2100
       OR p_month IS NULL
       OR p_month NOT BETWEEN 0 AND 11 THEN

        RAISE EXCEPTION 'Parametros no validos'
            USING ERRCODE = '22023';

    END IF;


    -- Comprobar identidad y permisos.

    SELECT u.*
    INTO v_actor
    FROM public.users u
    WHERE u.username = p_actor
    FOR UPDATE;

    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL
       OR v_actor.role <> 'lider'
       OR v_actor.club_code = 'SUPERADMIN'
       OR pg_catalog.lower(v_actor.username) = 'superadmin' THEN

        RAISE EXCEPTION 'Solicitante no autorizado'
            USING ERRCODE = '42501';

    END IF;


    -- Consultar voluntarios y formularios del periodo.

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(

                'username', u.username,

                'full_name', u.full_name,

                'year', p_year,

                'month', p_month,

                'importe_semanal',
                    public.obtener_importe_semanal_vigente(
                        u.club_code,
                        u.storage_key,
                        p_year,
                        p_month
                    ),

                'formulario_id', f.id,

                'importe_semanal_aplicado',
                    f.importe_semanal_aplicado,

                'semanas', f.semanas,

                'updated_at', f.updated_at,

                'estado',
                    CASE
                        WHEN f.id IS NULL
                            THEN 'sin_realizar'
                        WHEN f.completado IS TRUE
                            THEN 'completado'
                        ELSE 'pendiente'
                    END

            )
            ORDER BY
                pg_catalog.lower(
                    COALESCE(u.full_name, u.username)
                ),
                u.username
        ),
        '[]'::JSONB
    )

    INTO v_resultado

    FROM public.users u

    LEFT JOIN public.formularios f
        ON f.username = u.username
        AND f.year = p_year
        AND f.month = p_month

    WHERE u.club_code = v_actor.club_code
      AND u.role = 'voluntario'
      AND u.active IS TRUE
      AND u.left_at IS NULL;


    RETURN pg_catalog.jsonb_build_object(
        'success', TRUE,
        'club_code', v_actor.club_code,
        'year', p_year,
        'month', p_month,
        'importe_predeterminado', 15.00,
        'voluntarios', v_resultado
    );

END;

$function$;


-- Restringir el acceso a la funcion.

ALTER FUNCTION
public.consultar_configuracion_economica_masiva_seguro(
    TEXT, INTEGER, INTEGER
)
OWNER TO postgres;


REVOKE ALL ON FUNCTION
public.consultar_configuracion_economica_masiva_seguro(
    TEXT, INTEGER, INTEGER
)
FROM PUBLIC, anon, authenticated, service_role;


GRANT EXECUTE ON FUNCTION
public.consultar_configuracion_economica_masiva_seguro(
    TEXT, INTEGER, INTEGER
)
TO service_role;
-- ============================================================
-- C. PROTECCION DEL IMPORTE SEMANAL DE LOS FORMULARIOS
-- ============================================================

CREATE OR REPLACE FUNCTION
public.proteger_importe_semanal_formulario()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$

DECLARE
    v_club_code TEXT;
    v_storage_key TEXT;
    v_permiso TEXT;

BEGIN

    IF TG_OP = 'INSERT' THEN

        -- Obtener la identidad estable del propietario.

        SELECT u.club_code, u.storage_key
        INTO v_club_code, v_storage_key
        FROM public.users u
        WHERE u.username = NEW.username;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Propietario no encontrado'
                USING ERRCODE = 'P0002';
        END IF;


        -- Aplicar la configuracion vigente al crear el formulario.

        NEW.importe_semanal_aplicado :=
            public.obtener_importe_semanal_vigente(
                v_club_code,
                v_storage_key,
                NEW.year,
                NEW.month
            );


    ELSIF TG_OP = 'UPDATE' THEN

        IF NEW.importe_semanal_aplicado
           IS DISTINCT FROM OLD.importe_semanal_aplicado THEN

            -- Solo permitir operaciones economicas autorizadas.

            IF current_user <> 'postgres' THEN

                RAISE EXCEPTION
                    'El importe semanal no puede modificarse directamente'
                    USING ERRCODE = '42501';

            END IF;


            -- Impedir cambios simultaneos de identidad o estado.

            IF NEW.id IS DISTINCT FROM OLD.id
               OR NEW.username IS DISTINCT FROM OLD.username
               OR NEW.year IS DISTINCT FROM OLD.year
               OR NEW.month IS DISTINCT FROM OLD.month
               OR NEW.completado IS DISTINCT FROM OLD.completado
               OR NEW.completado_at IS DISTINCT FROM OLD.completado_at
               OR NEW.completado_by IS DISTINCT FROM OLD.completado_by THEN

                RAISE EXCEPTION
                    'La operacion economica no puede cambiar la identidad ni el estado del formulario'
                    USING ERRCODE = '23514';

            END IF;


            v_permiso := pg_catalog.current_setting(
                'gestdevol.economic_update',
                TRUE
            );


            -- Nuevo permiso limitado a un formulario concreto.

            IF v_permiso IS DISTINCT FROM
                pg_catalog.jsonb_build_object(
                    'formulario_id', OLD.id,
                    'username', OLD.username,
                    'importe', NEW.importe_semanal_aplicado,
                    'completado', OLD.completado
                )::TEXT THEN


                -- Compatibilidad con la funcion economica anterior.
                -- Solo permite modificar formularios pendientes.

                IF OLD.completado IS DISTINCT FROM FALSE
                   OR v_permiso IS DISTINCT FROM
                       pg_catalog.jsonb_build_object(
                           'username', OLD.username,
                           'importe', NEW.importe_semanal_aplicado
                       )::TEXT THEN

                    RAISE EXCEPTION
                        'Operacion economica no autorizada'
                        USING ERRCODE = '42501';

                END IF;

            END IF;

        END IF;

    END IF;

    RETURN NEW;

END;

$function$;


ALTER FUNCTION
public.proteger_importe_semanal_formulario()
OWNER TO postgres;


REVOKE ALL ON FUNCTION
public.proteger_importe_semanal_formulario()
FROM PUBLIC, anon, authenticated, service_role;
-- ============================================================
-- D. CONFIGURACION ECONOMICA INDIVIDUAL Y MASIVA
-- ============================================================

CREATE OR REPLACE FUNCTION
public.configurar_importes_masivos_seguro(
    p_actor TEXT,
    p_usernames TEXT[],
    p_year_inicio INTEGER,
    p_month_inicio INTEGER,
    p_year_fin INTEGER,
    p_month_fin INTEGER,
    p_importe NUMERIC,
    p_actualizar_pendientes BOOLEAN,
    p_actualizar_completados BOOLEAN,
    p_actualizar_configuracion BOOLEAN,
    p_confirmar_completados BOOLEAN,
p_huella_esperada TEXT,
p_solo_vista_previa BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$

DECLARE

    v_actor public.users%ROWTYPE;
    v_usuario public.users%ROWTYPE;
    v_formulario public.formularios%ROWTYPE;

    v_operacion_id UUID := pg_catalog.gen_random_uuid();

    v_inicio INTEGER;
    v_fin INTEGER;

    v_year_restauracion INTEGER;
    v_month_restauracion INTEGER;

    v_importe_anterior NUMERIC(10,2);
    v_importe_restauracion NUMERIC(10,2);
    v_cambiar_configuracion BOOLEAN;
    v_vista_previa JSONB;
    v_huella_actual TEXT;
v_previa_pendientes INTEGER;
    v_previa_configuraciones JSONB;
    v_total_configuraciones INTEGER := 0;
v_previa_completados INTEGER;
v_previa_sin_realizar INTEGER;
v_previa_resultados JSONB := '[]'::JSONB;

v_total_previa_pendientes INTEGER := 0;
v_total_previa_completados INTEGER := 0;
v_total_previa_sin_realizar INTEGER := 0;
    v_configuracion_anterior JSONB;
    v_configuracion_nueva JSONB;

    v_snapshot_anterior JSONB;
    v_snapshot_nuevo JSONB;

    v_permiso_anterior TEXT;

    v_pendientes INTEGER := 0;
    v_completados INTEGER := 0;

    v_total_pendientes INTEGER := 0;
    v_total_completados INTEGER := 0;

    v_resultados JSONB := '[]'::JSONB;

BEGIN

    -- Compartir bloqueo con las operaciones existentes.

    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);


    -- Validar identidad y seleccion de voluntarios.

    IF p_actor IS NULL
       OR pg_catalog.btrim(p_actor) = ''
       OR p_usernames IS NULL
       OR pg_catalog.cardinality(p_usernames) = 0
       OR pg_catalog.array_ndims(p_usernames) IS DISTINCT FROM 1
       OR EXISTS (
           SELECT 1
           FROM pg_catalog.unnest(p_usernames) AS x(username)
           WHERE x.username IS NULL
              OR pg_catalog.btrim(x.username) = ''
       ) THEN

        RAISE EXCEPTION 'Seleccion de voluntarios no valida'
            USING ERRCODE = '22023';

    END IF;


    -- Evitar voluntarios duplicados.

    IF (
        SELECT COUNT(DISTINCT x.username)
        FROM pg_catalog.unnest(p_usernames) AS x(username)
    ) <> pg_catalog.cardinality(p_usernames) THEN

        RAISE EXCEPTION 'La seleccion contiene voluntarios duplicados'
            USING ERRCODE = '22023';

    END IF;


    -- Validar periodo inicial.

    IF p_year_inicio IS NULL
       OR p_year_inicio NOT BETWEEN 2000 AND 2100
       OR p_month_inicio IS NULL
       OR p_month_inicio NOT BETWEEN 0 AND 11 THEN

        RAISE EXCEPTION 'Periodo inicial no valido'
            USING ERRCODE = '22023';

    END IF;


    -- Validar periodo final.

    IF (p_year_fin IS NULL) <> (p_month_fin IS NULL) THEN

        RAISE EXCEPTION 'Periodo final incompleto'
            USING ERRCODE = '22023';

    END IF;


    IF p_year_fin IS NOT NULL THEN

        IF p_year_fin NOT BETWEEN 2000 AND 2100
           OR p_month_fin NOT BETWEEN 0 AND 11
           OR (p_year_fin, p_month_fin) <
              (p_year_inicio, p_month_inicio) THEN

            RAISE EXCEPTION 'Periodo final no valido'
                USING ERRCODE = '22023';

        END IF;

    END IF;


    -- Validar importe economico.

    IF p_importe IS NULL
       OR p_importe::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR p_importe < 0
       OR p_importe > 99999999.99
       OR p_importe <> pg_catalog.round(p_importe, 2) THEN

        RAISE EXCEPTION 'Importe semanal no valido'
            USING ERRCODE = '22023';

    END IF;


    -- Validar opciones de actualizacion.

    IF p_actualizar_pendientes IS NULL
       OR p_actualizar_completados IS NULL
       OR p_actualizar_configuracion IS NULL
       OR p_confirmar_completados IS NULL
OR p_solo_vista_previa IS NULL THEN

        RAISE EXCEPTION 'Opciones de actualizacion no validas'
            USING ERRCODE = '22023';

    END IF;


    IF NOT (p_actualizar_pendientes OR p_actualizar_completados OR p_actualizar_configuracion) THEN
        RAISE EXCEPTION 'Debes seleccionar al menos un estado de actualizacion'
            USING ERRCODE = '22023';
    END IF;

    -- Exigir confirmacion para modificar completados.

    IF NOT p_solo_vista_previa
   AND p_actualizar_completados
   AND NOT p_confirmar_completados THEN

        RAISE EXCEPTION
            'Debes confirmar la modificacion de formularios completados'
            USING ERRCODE = '22023';

    END IF;


    -- Bloquear usuarios en orden determinista.

    PERFORM u.username
    FROM public.users u
    WHERE u.username = p_actor
       OR u.username = ANY(p_usernames)
    ORDER BY u.username
    FOR UPDATE;


    -- Validar permisos del solicitante.

    SELECT u.*
    INTO v_actor
    FROM public.users u
    WHERE u.username = p_actor;

    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL
       OR v_actor.role IS DISTINCT FROM 'lider'
       OR v_actor.club_code IS NULL
       OR v_actor.club_code = 'SUPERADMIN'
       OR pg_catalog.lower(v_actor.username) = 'superadmin' THEN

        RAISE EXCEPTION 'Solicitante no autorizado'
            USING ERRCODE = '42501';

    END IF;


    -- Comprobar todos los voluntarios antes de modificar datos.

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.unnest(p_usernames) AS x(username)
        LEFT JOIN public.users u
            ON u.username = x.username
        WHERE u.username IS NULL
           OR u.club_code IS DISTINCT FROM v_actor.club_code
           OR u.role IS DISTINCT FROM 'voluntario'
           OR u.active IS DISTINCT FROM TRUE
           OR u.left_at IS NOT NULL
    ) THEN

        RAISE EXCEPTION
            'La seleccion contiene voluntarios no autorizados'
            USING ERRCODE = '42501';

    END IF;
        -- Convertir los periodos en indices mensuales.

    v_inicio := p_year_inicio * 12 + p_month_inicio;

    IF p_year_fin IS NOT NULL THEN

        v_fin := p_year_fin * 12 + p_month_fin;

        -- Calcular el primer mes posterior al intervalo.

        v_year_restauracion := (v_fin + 1) / 12;
        v_month_restauracion := (v_fin + 1) % 12;

        -- La configuracion admite como maximo el año 2100.

        IF v_year_restauracion > 2100 THEN

            RAISE EXCEPTION
                'El periodo final no permite restaurar la configuracion posterior'
                USING ERRCODE = '22023';

        END IF;

    ELSE

        v_fin := NULL;

    END IF;

    -- Generar la huella del estado actual.

    v_huella_actual :=
        public.obtener_huella_economica_masiva(
            p_actor,
            p_usernames,
            p_year_inicio,
            p_month_inicio,
            p_year_fin,
            p_month_fin,
            p_importe,
            p_actualizar_pendientes,
            p_actualizar_completados,
            p_actualizar_configuracion
        );


    -- Calcular la vista previa sin modificar datos.

    IF p_solo_vista_previa THEN

        FOR v_usuario IN

            SELECT u.*
            FROM public.users u
            WHERE u.username = ANY(p_usernames)
            ORDER BY u.username

        LOOP

            -- Contar formularios que cambiarian de importe.

            SELECT

                COUNT(*) FILTER (
                    WHERE f.completado IS FALSE
                      AND p_actualizar_pendientes
                      AND f.importe_semanal_aplicado
                          IS DISTINCT FROM p_importe
                ),

                COUNT(*) FILTER (
                    WHERE f.completado IS TRUE
                      AND p_actualizar_completados
                      AND f.importe_semanal_aplicado
                          IS DISTINCT FROM p_importe
                )

            INTO
                v_previa_pendientes,
                v_previa_completados

            FROM public.formularios f

            WHERE f.username = v_usuario.username
              AND (f.year * 12 + f.month) >= v_inicio
              AND (
                  v_fin IS NULL
                  OR (f.year * 12 + f.month) <= v_fin
              );


            -- Contar periodos sin formulario creado.

            IF NOT p_actualizar_configuracion THEN
                v_previa_sin_realizar := 0;
            ELSIF v_fin IS NOT NULL THEN

                SELECT COUNT(*)
                INTO v_previa_sin_realizar

                FROM pg_catalog.generate_series(
                    v_inicio,
                    v_fin
                ) AS periodo(mes_indice)

                WHERE public.obtener_importe_semanal_vigente(
                    v_usuario.club_code, v_usuario.storage_key,
                    periodo.mes_indice / 12, periodo.mes_indice % 12
                ) IS DISTINCT FROM p_importe
                AND NOT EXISTS (

                    SELECT 1
                    FROM public.formularios f

                    WHERE f.username = v_usuario.username
                      AND f.year = periodo.mes_indice / 12
                      AND f.month = periodo.mes_indice % 12

                );

            ELSE

                v_previa_sin_realizar := NULL;

            END IF;


            -- Obtener el importe vigente al inicio.

            v_importe_anterior :=
                public.obtener_importe_semanal_vigente(
                    v_usuario.club_code,
                    v_usuario.storage_key,
                    p_year_inicio,
                    p_month_inicio
                );


            -- Mostrar los puntos programados que perderian su importe.
            SELECT COALESCE(pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object('year', i.year, 'month', i.month,
                    'importe_anterior', i.importe_semanal)
                ORDER BY i.year, i.month), '[]'::JSONB)
            INTO v_previa_configuraciones
            FROM public.importes_semanales_voluntarios i
            WHERE p_actualizar_configuracion
              AND i.club_code = v_usuario.club_code
              AND i.storage_key = v_usuario.storage_key
              AND (i.year * 12 + i.month) > v_inicio
              AND (v_fin IS NULL OR (i.year * 12 + i.month) <= v_fin)
              AND i.importe_semanal IS DISTINCT FROM p_importe;

            v_total_configuraciones := v_total_configuraciones
                + pg_catalog.jsonb_array_length(v_previa_configuraciones);

            -- Acumular los resultados.

            v_total_previa_pendientes :=
                v_total_previa_pendientes
                + v_previa_pendientes;

            v_total_previa_completados :=
                v_total_previa_completados
                + v_previa_completados;

            v_total_previa_sin_realizar :=
                v_total_previa_sin_realizar
                + v_previa_sin_realizar;


            -- Incorporar el resumen individual.

            v_previa_resultados := v_previa_resultados ||
                pg_catalog.jsonb_build_array(
                    pg_catalog.jsonb_build_object(
                        'username', v_usuario.username,
                        'full_name', v_usuario.full_name,
                        'importe_anterior', v_importe_anterior,
                        'importe_nuevo', p_importe,
                        'pendientes_afectados',
                            v_previa_pendientes,
                        'completados_afectados',
                            v_previa_completados,
                        'configuraciones_posteriores_sustituidas', v_previa_configuraciones,
                        'sin_realizar',
                            v_previa_sin_realizar
                    )
                );

        END LOOP;


        -- Devolver la vista previa y finalizar sin escrituras.

        RETURN pg_catalog.jsonb_build_object(
            'success', TRUE,
            'vista_previa', TRUE,
            'huella', v_huella_actual,
            'club_code', v_actor.club_code,
            'year_inicio', p_year_inicio,
            'month_inicio', p_month_inicio,
            'year_fin', p_year_fin,
            'month_fin', p_month_fin,
            'importe_semanal', p_importe,
            'periodo_indefinido', v_fin IS NULL,
            'actualizar_configuracion', p_actualizar_configuracion,
            'configuraciones_posteriores_sustituidas', v_total_configuraciones,
            'voluntarios_seleccionados',
                pg_catalog.cardinality(p_usernames),
            'pendientes_afectados',
                v_total_previa_pendientes,
            'completados_afectados',
                v_total_previa_completados,
            'sin_realizar',
                v_total_previa_sin_realizar,
            'formularios_afectados',
                v_total_previa_pendientes
                + v_total_previa_completados,
            'resultados', v_previa_resultados
        );

    END IF;
        -- Exigir una huella valida para ejecutar la operacion.

    IF p_huella_esperada IS NULL
       OR p_huella_esperada !~ '^[0-9a-f]{64}$' THEN

        RAISE EXCEPTION
            'Debes generar una vista previa antes de confirmar'
            USING ERRCODE = '22023';

    END IF;


    -- Comprobar que los datos no han cambiado.

    IF p_huella_esperada IS DISTINCT FROM v_huella_actual THEN

        RAISE EXCEPTION
            'Los datos han cambiado. Genera una nueva vista previa'
            USING ERRCODE = 'PT409';

    END IF;
    -- Procesar los voluntarios seleccionados.

    FOR v_usuario IN

        SELECT u.*
        FROM public.users u
        WHERE u.username = ANY(p_usernames)
        ORDER BY u.username

    LOOP

        -- Reiniciar los contadores individuales.

        v_pendientes := 0;
        v_completados := 0;
        v_importe_restauracion := NULL;


        -- Obtener el importe vigente al inicio.

        v_importe_anterior :=
            public.obtener_importe_semanal_vigente(
                v_usuario.club_code,
                v_usuario.storage_key,
                p_year_inicio,
                p_month_inicio
            );


        -- Guardar la configuracion anterior para auditoria.

        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i)
                ORDER BY i.year, i.month
            ),
            '[]'::JSONB
        )
        INTO v_configuracion_anterior
        FROM public.importes_semanales_voluntarios i
        WHERE i.club_code = v_usuario.club_code
          AND i.storage_key = v_usuario.storage_key;


        -- Obtener el importe que debe recuperarse
        -- despues de un intervalo limitado.

        IF v_fin IS NOT NULL THEN

            v_importe_restauracion :=
                public.obtener_importe_semanal_vigente(
                    v_usuario.club_code,
                    v_usuario.storage_key,
                    v_year_restauracion,
                    v_month_restauracion
                );

        END IF;

                -- Comprobar si existe un cambio economico efectivo.

        v_cambiar_configuracion :=

            v_importe_anterior IS DISTINCT FROM p_importe

            OR EXISTS (

                SELECT 1

                FROM public.importes_semanales_voluntarios i

                WHERE i.club_code = v_usuario.club_code

                  AND i.storage_key = v_usuario.storage_key

                  AND (i.year * 12 + i.month) > v_inicio

                  AND (
                      v_fin IS NULL
                      OR (i.year * 12 + i.month) <= v_fin
                  )

                  AND i.importe_semanal
                      IS DISTINCT FROM p_importe

            );


        IF p_actualizar_configuracion AND v_cambiar_configuracion THEN
        -- Eliminar configuraciones intermedias
        -- dentro del intervalo seleccionado.

        DELETE FROM public.importes_semanales_voluntarios i
        WHERE i.club_code = v_usuario.club_code
          AND i.storage_key = v_usuario.storage_key
          AND (i.year * 12 + i.month) > v_inicio
          AND (
              v_fin IS NULL
              OR (i.year * 12 + i.month) <= v_fin
          );


        -- Establecer el nuevo importe al inicio.

        INSERT INTO public.importes_semanales_voluntarios (
            club_code,
            storage_key,
            year,
            month,
            importe_semanal,
            modificado_por
        )
        VALUES (
            v_usuario.club_code,
            v_usuario.storage_key,
            p_year_inicio,
            p_month_inicio,
            p_importe,
            v_actor.username
        )
        ON CONFLICT (
            club_code,
            storage_key,
            year,
            month
        )
        DO UPDATE SET

            importe_semanal = EXCLUDED.importe_semanal,
            modificado_por = EXCLUDED.modificado_por,
            updated_at = pg_catalog.clock_timestamp()

        WHERE importes_semanales_voluntarios.importe_semanal
              IS DISTINCT FROM EXCLUDED.importe_semanal;


        -- Restaurar la configuracion posterior.

        IF v_fin IS NOT NULL THEN

            INSERT INTO public.importes_semanales_voluntarios (
                club_code,
                storage_key,
                year,
                month,
                importe_semanal,
                modificado_por
            )
            VALUES (
                v_usuario.club_code,
                v_usuario.storage_key,
                v_year_restauracion,
                v_month_restauracion,
                v_importe_restauracion,
                v_actor.username
            )
            ON CONFLICT (
                club_code,
                storage_key,
                year,
                month
            )
            DO NOTHING;

        END IF;

        END IF;
        -- Guardar la configuracion resultante.

        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.to_jsonb(i)
                ORDER BY i.year, i.month
            ),
            '[]'::JSONB
        )
        INTO v_configuracion_nueva
        FROM public.importes_semanales_voluntarios i
        WHERE i.club_code = v_usuario.club_code
          AND i.storage_key = v_usuario.storage_key;
                  -- Actualizar los formularios existentes seleccionados.

        FOR v_formulario IN

            SELECT f.*
            FROM public.formularios f
            WHERE f.username = v_usuario.username

              AND (f.year * 12 + f.month) >= v_inicio

              AND (
                  v_fin IS NULL
                  OR (f.year * 12 + f.month) <= v_fin
              )

              AND (
                  (
                      f.completado IS FALSE
                      AND p_actualizar_pendientes
                  )
                  OR
                  (
                      f.completado IS TRUE
                      AND p_actualizar_completados
                  )
              )

              AND f.importe_semanal_aplicado
                  IS DISTINCT FROM p_importe

            ORDER BY f.id
            FOR UPDATE

        LOOP

            -- Obtener el estado anterior del formulario.

            v_snapshot_anterior :=
                public.obtener_snapshot_economico(
                    v_formulario.id
                );


            -- Conservar el permiso anterior.

            v_permiso_anterior :=
                pg_catalog.current_setting(
                    'gestdevol.economic_update',
                    TRUE
                );


            -- Autorizar exclusivamente este formulario.

            PERFORM pg_catalog.set_config(
                'gestdevol.economic_update',

                pg_catalog.jsonb_build_object(
                    'formulario_id', v_formulario.id,
                    'username', v_formulario.username,
                    'importe', p_importe::NUMERIC(10,2),
                    'completado', v_formulario.completado
                )::TEXT,

                TRUE
            );


            -- Modificar exclusivamente el importe y la version.

            UPDATE public.formularios f
            SET
                importe_semanal_aplicado = p_importe,

                updated_at = GREATEST(
                    pg_catalog.clock_timestamp(),
                    f.updated_at + INTERVAL '1 microsecond'
                )

            WHERE f.id = v_formulario.id;


            -- Restaurar el permiso anterior.

            PERFORM pg_catalog.set_config(
                'gestdevol.economic_update',
                COALESCE(v_permiso_anterior, ''),
                TRUE
            );


            -- Obtener el nuevo estado del formulario.

            v_snapshot_nuevo :=
                public.obtener_snapshot_economico(
                    v_formulario.id
                );


            -- Registrar la modificacion en el historial.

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
                v_formulario.id,
                v_formulario.username,
                v_formulario.year,
                v_formulario.month,
                v_actor.username,
                v_snapshot_anterior,
                v_snapshot_nuevo,
                'pendiente'
            );


            -- Contabilizar los formularios modificados.

            IF v_formulario.completado IS TRUE THEN

                v_completados := v_completados + 1;

            ELSE

                v_pendientes := v_pendientes + 1;

            END IF;

        END LOOP;


        -- Acumular los resultados de todos los voluntarios.

        v_total_pendientes :=
            v_total_pendientes + v_pendientes;

        v_total_completados :=
            v_total_completados + v_completados;
                    -- Registrar la operacion economica si existen cambios.

        IF v_configuracion_anterior
               IS DISTINCT FROM v_configuracion_nueva
           OR v_pendientes > 0
           OR v_completados > 0 THEN

            INSERT INTO public.historial_configuracion_economica (
                club_code,
                storage_key,
                username_en_el_cambio,
                year,
                month,
                year_fin,
                month_fin,
                importe_anterior,
                importe_nuevo,
                modificado_por,
                actualizar_pendientes,
                actualizar_completados,
                actualizar_configuracion,
                formularios_actualizados,
                formularios_pendientes_actualizados,
                formularios_completados_actualizados,
                operacion_id,
                configuracion_anterior,
                configuracion_nueva
            )
            VALUES (
                v_usuario.club_code,
                v_usuario.storage_key,
                v_usuario.username,
                p_year_inicio,
                p_month_inicio,
                p_year_fin,
                p_month_fin,
                v_importe_anterior,
                p_importe,
                v_actor.username,
                p_actualizar_pendientes,
                p_actualizar_completados,
                p_actualizar_configuracion,
                v_pendientes + v_completados,
                v_pendientes,
                v_completados,
                v_operacion_id,
                v_configuracion_anterior,
                v_configuracion_nueva
            );

        END IF;


        -- Incorporar el resultado individual.

        v_resultados := v_resultados ||
            pg_catalog.jsonb_build_array(
                pg_catalog.jsonb_build_object(
                    'username', v_usuario.username,
                    'full_name', v_usuario.full_name,
                    'importe_anterior', v_importe_anterior,
                    'importe_nuevo', p_importe,
                    'configuracion_modificada',
                        v_configuracion_anterior
                        IS DISTINCT FROM v_configuracion_nueva,
                    'pendientes_actualizados', v_pendientes,
                    'completados_actualizados', v_completados,
                    'formularios_actualizados',
                        v_pendientes + v_completados
                )
            );

    END LOOP;


    -- Devolver el resumen de la operacion masiva.

    RETURN pg_catalog.jsonb_build_object(
        'success', TRUE,
        'operacion_id', v_operacion_id,
        'club_code', v_actor.club_code,
        'year_inicio', p_year_inicio,
        'month_inicio', p_month_inicio,
        'year_fin', p_year_fin,
        'month_fin', p_month_fin,
        'importe_semanal', p_importe,
        'voluntarios_seleccionados',
            pg_catalog.cardinality(p_usernames),
        'pendientes_actualizados', v_total_pendientes,
        'completados_actualizados', v_total_completados,
        'formularios_actualizados',
            v_total_pendientes + v_total_completados,
        'resultados', v_resultados
    );

END;

$function$;


-- Establecer propietario y permisos.

ALTER FUNCTION public.configurar_importes_masivos_seguro(
    TEXT, TEXT[],
    INTEGER, INTEGER,
    INTEGER, INTEGER,
    NUMERIC,
    BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN, TEXT, BOOLEAN
)
OWNER TO postgres;


REVOKE ALL ON FUNCTION
public.configurar_importes_masivos_seguro(
    TEXT, TEXT[],
    INTEGER, INTEGER,
    INTEGER, INTEGER,
    NUMERIC,
    BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN, TEXT, BOOLEAN
)
FROM PUBLIC, anon, authenticated, service_role;
-- ============================================================
-- F. HUELLA DE VERIFICACION ECONOMICA
-- ============================================================

CREATE OR REPLACE FUNCTION
public.obtener_huella_economica_masiva(
    p_actor TEXT,
    p_usernames TEXT[],
    p_year_inicio INTEGER,
    p_month_inicio INTEGER,
    p_year_fin INTEGER,
    p_month_fin INTEGER,
    p_importe NUMERIC,
    p_actualizar_pendientes BOOLEAN,
    p_actualizar_completados BOOLEAN,
    p_actualizar_configuracion BOOLEAN
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
SET timezone TO 'UTC'
AS $function$

DECLARE

    v_datos JSONB;
    v_usuarios JSONB;
    v_configuraciones JSONB;
    v_formularios JSONB;

BEGIN

    -- Identidad y estado de los usuarios seleccionados.

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'username', u.username,
                'full_name', u.full_name,
                'club_code', u.club_code,
                'storage_key', u.storage_key,
                'role', u.role,
                'active', u.active,
                'left_at', u.left_at
            )
            ORDER BY u.username
        ),
        '[]'::JSONB
    )
    INTO v_usuarios
    FROM public.users u
    WHERE u.username = ANY(p_usernames)
       OR u.username = p_actor;


    -- Configuraciones economicas existentes.

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.to_jsonb(i)
            ORDER BY i.club_code, i.storage_key, i.year, i.month
        ),
        '[]'::JSONB
    )
    INTO v_configuraciones
    FROM public.importes_semanales_voluntarios i
    JOIN public.users u
        ON u.club_code = i.club_code
        AND u.storage_key = i.storage_key
    WHERE u.username = ANY(p_usernames);


    -- Formularios existentes dentro del intervalo.

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'id', f.id,
                'username', f.username,
                'year', f.year,
                'month', f.month,
                'completado', f.completado,
                'semanas', f.semanas,
                'importe', f.importe_semanal_aplicado,
                'updated_at', f.updated_at
            )
            ORDER BY f.id
        ),
        '[]'::JSONB
    )
    INTO v_formularios
    FROM public.formularios f
    WHERE f.username = ANY(p_usernames)
      AND (f.year, f.month) >=
          (p_year_inicio, p_month_inicio)
      AND (
          p_year_fin IS NULL
          OR (f.year, f.month) <=
             (p_year_fin, p_month_fin)
      );


    -- Vincular la huella a los parametros de la operacion.

    v_datos := pg_catalog.jsonb_build_object(
        'actor', p_actor,
        'year_inicio', p_year_inicio,
        'month_inicio', p_month_inicio,
        'year_fin', p_year_fin,
        'month_fin', p_month_fin,
        'importe', p_importe::NUMERIC(10,2),
        'actualizar_pendientes', p_actualizar_pendientes,
        'actualizar_completados', p_actualizar_completados,
        'actualizar_configuracion', p_actualizar_configuracion,
        'usuarios', v_usuarios,
        'configuraciones', v_configuraciones,
        'formularios', v_formularios
    );


    RETURN pg_catalog.encode(
        pg_catalog.sha256(
            pg_catalog.convert_to(
                v_datos::TEXT,
                'UTF8'
            )
        ),
        'hex'
    );

END;

$function$;


ALTER FUNCTION public.obtener_huella_economica_masiva(
    TEXT, TEXT[],
    INTEGER, INTEGER,
    INTEGER, INTEGER,
    NUMERIC,
    BOOLEAN, BOOLEAN, BOOLEAN
)
OWNER TO postgres;


REVOKE ALL ON FUNCTION
public.obtener_huella_economica_masiva(
    TEXT, TEXT[],
    INTEGER, INTEGER,
    INTEGER, INTEGER,
    NUMERIC,
    BOOLEAN, BOOLEAN, BOOLEAN
)
FROM PUBLIC, anon, authenticated, service_role;
-- ============================================================
-- G. PERMISOS DEFINITIVOS
-- ============================================================

GRANT EXECUTE ON FUNCTION
public.configurar_importes_masivos_seguro(
    TEXT, TEXT[],
    INTEGER, INTEGER,
    INTEGER, INTEGER,
    NUMERIC,
    BOOLEAN, BOOLEAN, BOOLEAN, BOOLEAN,
    TEXT, BOOLEAN
)
TO service_role;
-- ============================================================
-- FIN DE LA MIGRACION
-- ============================================================

COMMIT;