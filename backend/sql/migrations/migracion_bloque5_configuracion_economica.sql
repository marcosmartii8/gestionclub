BEGIN;

-- Coordinar la migración con las operaciones de clubes y usuarios.
SELECT pg_catalog.pg_advisory_xact_lock(20261127, 2);
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

-- Identidad estable para la configuración económica.
ALTER TABLE public.users
ADD CONSTRAINT users_club_storage_key_uq
UNIQUE (club_code, storage_key);

-- Conservar el importe aplicado a cada formulario.
ALTER TABLE public.formularios
ADD COLUMN importe_semanal_aplicado NUMERIC(10,2)
NOT NULL DEFAULT 15.00;

ALTER TABLE public.formularios
ADD CONSTRAINT formularios_importe_semanal_valido_ck
CHECK (
    importe_semanal_aplicado >= 0
    AND importe_semanal_aplicado <> 'NaN'::numeric
);

-- Configuración económica individualizada por periodo.
CREATE TABLE public.importes_semanales_voluntarios (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    club_code TEXT NOT NULL,
    storage_key TEXT NOT NULL,
    year INTEGER NOT NULL,
    month INTEGER NOT NULL,
    importe_semanal NUMERIC(10,2) NOT NULL,
    modificado_por TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT importes_semanales_usuario_fk
        FOREIGN KEY (club_code, storage_key)
        REFERENCES public.users (club_code, storage_key)
        ON UPDATE RESTRICT
        ON DELETE RESTRICT,

    CONSTRAINT importes_semanales_periodo_uq
        UNIQUE (club_code, storage_key, year, month),

    CONSTRAINT importes_semanales_year_ck
        CHECK (year BETWEEN 2000 AND 2100),

    CONSTRAINT importes_semanales_month_ck
        CHECK (month BETWEEN 0 AND 11),

    CONSTRAINT importes_semanales_importe_ck
        CHECK (
            importe_semanal >= 0
            AND importe_semanal <> 'NaN'::numeric
        )
);

ALTER TABLE public.importes_semanales_voluntarios
ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.importes_semanales_voluntarios
FROM PUBLIC, anon, authenticated, service_role;
-- Historial interno de cambios económicos.
CREATE TABLE public.historial_configuracion_economica (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    club_code TEXT NOT NULL,
    storage_key TEXT NOT NULL,
    username_en_el_cambio TEXT NOT NULL,
    year INTEGER NOT NULL,
    month INTEGER NOT NULL,
    importe_anterior NUMERIC(10,2) NOT NULL,
    importe_nuevo NUMERIC(10,2) NOT NULL,
    modificado_por TEXT NOT NULL,
    fecha TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    actualizar_pendientes BOOLEAN NOT NULL DEFAULT FALSE,
    formularios_actualizados INTEGER NOT NULL DEFAULT 0,

    CONSTRAINT historial_economico_usuario_fk
        FOREIGN KEY (club_code, storage_key)
        REFERENCES public.users (club_code, storage_key)
        ON UPDATE RESTRICT
        ON DELETE RESTRICT,

    CONSTRAINT historial_economico_year_ck
        CHECK (year BETWEEN 2000 AND 2100),

    CONSTRAINT historial_economico_month_ck
        CHECK (month BETWEEN 0 AND 11),

    CONSTRAINT historial_economico_importes_ck
        CHECK (
            importe_anterior >= 0
            AND importe_nuevo >= 0
            AND importe_anterior <> 'NaN'::numeric
            AND importe_nuevo <> 'NaN'::numeric
        ),

    CONSTRAINT historial_economico_actualizados_ck
        CHECK (formularios_actualizados >= 0)
);

CREATE INDEX historial_economico_usuario_fecha_idx
ON public.historial_configuracion_economica (
    club_code,
    storage_key,
    fecha DESC
);

ALTER TABLE public.historial_configuracion_economica
ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.historial_configuracion_economica
FROM PUBLIC, anon, authenticated, service_role;
-- Obtener el importe semanal vigente para un periodo.
CREATE OR REPLACE FUNCTION public.obtener_importe_semanal_vigente(
    p_club_code TEXT,
    p_storage_key TEXT,
    p_year INTEGER,
    p_month INTEGER
)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_importe NUMERIC(10,2);
BEGIN
    IF p_club_code IS NULL
       OR p_storage_key IS NULL
       OR p_year IS NULL
       OR p_month IS NULL
       OR p_year NOT BETWEEN 1 AND 9999
       OR p_month NOT BETWEEN 0 AND 11 THEN
        RAISE EXCEPTION 'Periodo o identidad no validos'
            USING ERRCODE = '22023';
    END IF;

    SELECT i.importe_semanal
    INTO v_importe
    FROM public.importes_semanales_voluntarios i
    WHERE i.club_code = p_club_code
      AND i.storage_key = p_storage_key
      AND (i.year, i.month) <= (p_year, p_month)
    ORDER BY i.year DESC, i.month DESC
    LIMIT 1;

    RETURN COALESCE(v_importe, 15.00);
END;
$function$;

ALTER FUNCTION public.obtener_importe_semanal_vigente(
    TEXT, TEXT, INTEGER, INTEGER
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.obtener_importe_semanal_vigente(
    TEXT, TEXT, INTEGER, INTEGER
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.obtener_importe_semanal_vigente(
    TEXT, TEXT, INTEGER, INTEGER
) TO service_role;

-- Incorporar el importe semanal al historial de formularios.
DO $migration$
DECLARE
    v_definicion TEXT;
    v_fragmento TEXT;
    v_sustitucion TEXT;
    v_coincidencias INTEGER;
BEGIN
    SELECT pg_catalog.pg_get_functiondef(
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'::regprocedure
    )
    INTO v_definicion;

    v_fragmento := $old$'semanas', f.semanas,$old$;

    v_sustitucion := $new$'semanas', f.semanas,
        'importe_semanal_aplicado', f.importe_semanal_aplicado,$new$;

    -- Deben existir exactamente dos coincidencias:
    -- estado anterior y estado nuevo.
    v_coincidencias := (
        length(v_definicion) -
        length(replace(v_definicion, v_fragmento, ''))
    ) / length(v_fragmento);

    IF v_coincidencias <> 2 THEN
        RAISE EXCEPTION
            'Se esperaban 2 coincidencias en el historial; encontradas: %',
            v_coincidencias;
    END IF;

    v_definicion := replace(
        v_definicion,
        v_fragmento,
        v_sustitucion
    );

    EXECUTE v_definicion;
END;
$migration$;
-- Obtener una instantanea del formulario para auditoria.
CREATE OR REPLACE FUNCTION public.obtener_snapshot_economico(
    p_formulario_id BIGINT
)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
    SELECT pg_catalog.jsonb_build_object(
        'asistencia', f.asistencia,
        'semanas', f.semanas,
        'importe_semanal_aplicado', f.importe_semanal_aplicado,
        'residence_address', f.residence_address,
        'residence_km', f.residence_km,
        'completado', f.completado,

        'desplazamientos', COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'fecha', d.fecha,
                    'localidad', d.localidad,
                    'lugar', d.lugar,
                    'km', d.km
                ) ORDER BY d.id
            )
            FROM public.desplazamientos d
            WHERE d.formulario_id = f.id
        ), '[]'::JSONB),

        'gastos_transporte', COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'fecha', g.fecha,
                    'concepto', g.concepto,
                    'importe', g.importe,
                    'archivo', g.archivo,
                    'justificante_caducado_at',
                        g.justificante_caducado_at
                ) ORDER BY g.id
            )
            FROM public.gastos_transporte g
            WHERE g.formulario_id = f.id
        ), '[]'::JSONB),

        'gastos_dietas', COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'fecha', g.fecha,
                    'concepto', g.concepto,
                    'importe', g.importe,
                    'archivo', g.archivo,
                    'justificante_caducado_at',
                        g.justificante_caducado_at
                ) ORDER BY g.id
            )
            FROM public.gastos_dietas g
            WHERE g.formulario_id = f.id
        ), '[]'::JSONB)
    )
    FROM public.formularios f
    WHERE f.id = p_formulario_id;
$function$;

ALTER FUNCTION public.obtener_snapshot_economico(BIGINT)
OWNER TO postgres;

REVOKE ALL ON FUNCTION
public.obtener_snapshot_economico(BIGINT)
FROM PUBLIC, anon, authenticated, service_role;
-- Modificar la configuración económica de un voluntario.
CREATE OR REPLACE FUNCTION public.configurar_importe_semanal_seguro(
    p_actor TEXT,
    p_username TEXT,
    p_year INTEGER,
    p_month INTEGER,
    p_importe NUMERIC,
    p_actualizar_pendientes BOOLEAN DEFAULT FALSE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_usuario public.users%ROWTYPE;
    v_actor public.users%ROWTYPE;
    v_objetivo public.users%ROWTYPE;
    v_importe_anterior NUMERIC(10,2);
    v_siguiente_year INTEGER;
    v_siguiente_month INTEGER;
    v_formularios_actualizados INTEGER := 0;
    v_permiso_anterior TEXT;
BEGIN
    -- Compartir bloqueo con guardado, eliminación y cambio de username.
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    -- Validar los parámetros.
    IF p_actor IS NULL
       OR p_username IS NULL
       OR pg_catalog.btrim(p_actor) = ''
       OR pg_catalog.btrim(p_username) = ''
       OR p_year IS NULL
       OR p_year NOT BETWEEN 2000 AND 2100
       OR p_month IS NULL
       OR p_month NOT BETWEEN 0 AND 11
       OR p_importe IS NULL
       OR p_importe::TEXT IN ('NaN', 'Infinity', '-Infinity')
       OR p_importe < 0
       OR p_importe > 99999999.99
       OR p_importe <> pg_catalog.round(p_importe, 2)
       OR p_actualizar_pendientes IS NULL THEN
        RAISE EXCEPTION 'Parametros economicos no validos'
            USING ERRCODE = '22023';
    END IF;

    -- Bloquear usuarios en orden determinista.
    FOR v_usuario IN
        SELECT u.*
        FROM public.users u
        WHERE u.username IN (p_actor, p_username)
        ORDER BY u.username
        FOR UPDATE
    LOOP
        IF v_usuario.username = p_actor THEN
            v_actor := v_usuario;
        END IF;

        IF v_usuario.username = p_username THEN
            v_objetivo := v_usuario;
        END IF;
    END LOOP;

    -- Solo líderes activos de clubes ordinarios.
    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL
       OR v_actor.role <> 'lider'
       OR v_actor.club_code = 'SUPERADMIN'
       OR pg_catalog.lower(v_actor.username) = 'superadmin' THEN
        RAISE EXCEPTION 'Solicitante no autorizado'
            USING ERRCODE = '42501';
    END IF;

    IF v_objetivo.username IS NULL THEN
        RAISE EXCEPTION 'Voluntario no encontrado'
            USING ERRCODE = 'P0002';
    END IF;

    -- Impedir modificaciones entre clubes.
    IF v_objetivo.club_code <> v_actor.club_code
       OR v_objetivo.role <> 'voluntario'
       OR v_objetivo.active IS DISTINCT FROM TRUE
       OR v_objetivo.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Voluntario no autorizado'
            USING ERRCODE = '42501';
    END IF;

    -- Obtener el importe anterior para el periodo seleccionado.
    v_importe_anterior :=
        public.obtener_importe_semanal_vigente(
            v_objetivo.club_code,
            v_objetivo.storage_key,
            p_year,
            p_month
        );

    -- Localizar la siguiente configuración programada.
    SELECT i.year, i.month
    INTO v_siguiente_year, v_siguiente_month
    FROM public.importes_semanales_voluntarios i
    WHERE i.club_code = v_objetivo.club_code
      AND i.storage_key = v_objetivo.storage_key
      AND (i.year, i.month) > (p_year, p_month)
    ORDER BY i.year, i.month
    LIMIT 1;
        -- Guardar la configuración para el periodo seleccionado.
    INSERT INTO public.importes_semanales_voluntarios (
        club_code,
        storage_key,
        year,
        month,
        importe_semanal,
        modificado_por
    )
    VALUES (
        v_objetivo.club_code,
        v_objetivo.storage_key,
        p_year,
        p_month,
        p_importe,
        v_actor.username
    )
    ON CONFLICT (club_code, storage_key, year, month)
    DO UPDATE SET
        importe_semanal = EXCLUDED.importe_semanal,
        modificado_por = EXCLUDED.modificado_por,
        updated_at = clock_timestamp();

    -- Actualizar formularios pendientes solo si el líder lo solicita.
    IF p_actualizar_pendientes THEN
    v_permiso_anterior := pg_catalog.current_setting(
    'gestdevol.economic_update',
    TRUE
);
            PERFORM pg_catalog.set_config(
    'gestdevol.economic_update',
    pg_catalog.jsonb_build_object(
        'username', v_objetivo.username,
        'importe', p_importe::NUMERIC(10,2)
    )::TEXT,
    TRUE
);
        WITH afectados AS (
            SELECT
                f.id,
                f.username,
                f.year,
                f.month,
                f.importe_semanal_aplicado AS importe_anterior,
public.obtener_snapshot_economico(f.id) AS datos_anteriores
            FROM public.formularios f
            WHERE f.username = v_objetivo.username
              AND f.completado IS FALSE
              AND (f.year, f.month) >= (p_year, p_month)
              AND (
                  v_siguiente_year IS NULL
                  OR (f.year, f.month) <
                     (v_siguiente_year, v_siguiente_month)
              )
              AND f.importe_semanal_aplicado
                  IS DISTINCT FROM p_importe
            ORDER BY f.id
            FOR UPDATE
        ),
        actualizados AS (
            UPDATE public.formularios f
            SET
    importe_semanal_aplicado = p_importe,
    updated_at = GREATEST(
        pg_catalog.clock_timestamp(),
        f.updated_at + INTERVAL '1 microsecond'
    )
            FROM afectados a
            WHERE f.id = a.id
            RETURNING
                f.id,
                f.username,
                f.year,
                f.month,
                a.importe_anterior,
f.importe_semanal_aplicado AS importe_nuevo,
a.datos_anteriores
        )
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
        SELECT
            a.id,
            a.username,
            a.year,
            a.month,
            v_actor.username,
            a.datos_anteriores,
pg_catalog.jsonb_set(
    a.datos_anteriores,
    '{importe_semanal_aplicado}',
    pg_catalog.to_jsonb(a.importe_nuevo),
    FALSE
),
            'pendiente'
        FROM actualizados a;

        GET DIAGNOSTICS
            v_formularios_actualizados = ROW_COUNT;
                    PERFORM pg_catalog.set_config(
    'gestdevol.economic_update',
    COALESCE(v_permiso_anterior, ''),
    TRUE
);
    END IF;

    -- Registrar la operación económica.
    INSERT INTO public.historial_configuracion_economica (
        club_code,
        storage_key,
        username_en_el_cambio,
        year,
        month,
        importe_anterior,
        importe_nuevo,
        modificado_por,
        actualizar_pendientes,
        formularios_actualizados
    )
    VALUES (
        v_objetivo.club_code,
        v_objetivo.storage_key,
        v_objetivo.username,
        p_year,
        p_month,
        v_importe_anterior,
        p_importe,
        v_actor.username,
        p_actualizar_pendientes,
        v_formularios_actualizados
    );

    RETURN pg_catalog.jsonb_build_object(
        'success', TRUE,
        'username', v_objetivo.username,
        'year', p_year,
        'month', p_month,
        'importe_anterior', v_importe_anterior,
        'importe_nuevo', p_importe,
        'formularios_actualizados',
            v_formularios_actualizados
    );
END;
$function$;

ALTER FUNCTION public.configurar_importe_semanal_seguro(
    TEXT, TEXT, INTEGER, INTEGER, NUMERIC, BOOLEAN
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.configurar_importe_semanal_seguro(
    TEXT, TEXT, INTEGER, INTEGER, NUMERIC, BOOLEAN
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.configurar_importe_semanal_seguro(
    TEXT, TEXT, INTEGER, INTEGER, NUMERIC, BOOLEAN
) TO service_role;
-- Proteger el importe semanal aplicado a cada formulario.
CREATE OR REPLACE FUNCTION public.proteger_importe_semanal_formulario()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
    v_club_code TEXT;
    v_storage_key TEXT;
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

        -- El importe siempre procede de la configuración vigente.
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

            IF current_user <> 'postgres'
   OR pg_catalog.current_setting(
       'gestdevol.economic_update',
       TRUE
   ) IS DISTINCT FROM pg_catalog.jsonb_build_object(
       'username', OLD.username,
       'importe', NEW.importe_semanal_aplicado
   )::TEXT THEN
                RAISE EXCEPTION
                    'El importe semanal no puede modificarse directamente'
                    USING ERRCODE = '42501';
            END IF;

            IF OLD.completado IS DISTINCT FROM FALSE
               OR NEW.completado IS DISTINCT FROM FALSE THEN
                RAISE EXCEPTION
                    'No se puede modificar el importe de un formulario completado'
                    USING ERRCODE = '23514';
            END IF;

        END IF;

    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.proteger_importe_semanal_formulario()
OWNER TO postgres;

REVOKE ALL ON FUNCTION
public.proteger_importe_semanal_formulario()
FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER proteger_importe_semanal_formulario_trg
BEFORE INSERT OR UPDATE OF importe_semanal_aplicado
ON public.formularios
FOR EACH ROW
EXECUTE FUNCTION public.proteger_importe_semanal_formulario();
-- Consultar la configuración económica del propio club.
CREATE OR REPLACE FUNCTION public.consultar_importes_semanales_seguro(
    p_actor TEXT,
    p_year INTEGER,
    p_month INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_resultado JSONB;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    IF p_actor IS NULL
       OR pg_catalog.btrim(p_actor) = ''
       OR p_year IS NULL
       OR p_year NOT BETWEEN 2000 AND 2100
       OR p_month IS NULL
       OR p_month NOT BETWEEN 0 AND 11 THEN
        RAISE EXCEPTION 'Parametros no validos'
            USING ERRCODE = '22023';
    END IF;

    SELECT u.*
    INTO v_actor
    FROM public.users u
    WHERE u.username = p_actor
    FOR UPDATE;

    -- Validar los permisos del solicitante.
    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM TRUE
       OR v_actor.left_at IS NOT NULL
       OR v_actor.role <> 'lider'
       OR v_actor.club_code = 'SUPERADMIN'
       OR pg_catalog.lower(v_actor.username) = 'superadmin' THEN
        RAISE EXCEPTION 'Solicitante no autorizado'
            USING ERRCODE = '42501';
    END IF;

    -- Obtener únicamente los voluntarios activos del club.
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'username', u.username,
                'full_name', u.full_name,
                'importe_semanal',
                    public.obtener_importe_semanal_vigente(
                        u.club_code,
                        u.storage_key,
                        p_year,
                        p_month
                    )
            )
            ORDER BY
                pg_catalog.lower(COALESCE(u.full_name, u.username)),
                u.username
        ),
        '[]'::JSONB
    )
    INTO v_resultado
    FROM public.users u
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

ALTER FUNCTION public.consultar_importes_semanales_seguro(
    TEXT, INTEGER, INTEGER
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.consultar_importes_semanales_seguro(
    TEXT, INTEGER, INTEGER
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.consultar_importes_semanales_seguro(
    TEXT, INTEGER, INTEGER
) TO service_role;
-- Adaptar las referencias conocidas en la eliminación de usuarios.
DO $migration$
DECLARE
    v_definicion TEXT;
    v_fragmento TEXT;
    v_sustitucion TEXT;
    v_coincidencias INTEGER;
BEGIN
    SELECT pg_catalog.pg_get_functiondef(
        'public.eliminar_usuario_seguro(text,text)'::regprocedure
    )
    INTO v_definicion;

    v_fragmento := $old$AND c.conrelid <> 'public.formularios'::regclass$old$;

    v_sustitucion := $new$AND c.conrelid <> 'public.formularios'::regclass
          AND NOT (
              c.conrelid = 'public.importes_semanales_voluntarios'::regclass
              AND c.conname = 'importes_semanales_usuario_fk'
              AND c.confupdtype = 'r'
              AND c.confdeltype = 'r'
              AND c.convalidated
          )
          AND NOT (
              c.conrelid = 'public.historial_configuracion_economica'::regclass
              AND c.conname = 'historial_economico_usuario_fk'
              AND c.confupdtype = 'r'
              AND c.confdeltype = 'r'
              AND c.convalidated
          )$new$;

    v_coincidencias := (
        length(v_definicion) -
        length(replace(v_definicion, v_fragmento, ''))
    ) / length(v_fragmento);

    IF v_coincidencias <> 1 THEN
        RAISE EXCEPTION
            'No se ha localizado exactamente una comprobacion de referencias';
    END IF;

    v_definicion := replace(
        v_definicion,
        v_fragmento,
        v_sustitucion
    );

    EXECUTE v_definicion;
END;
$migration$;
-- Eliminar los datos económicos durante la eliminación definitiva.
DO $migration$
DECLARE
    v_definicion TEXT;
    v_fragmento TEXT;
    v_sustitucion TEXT;
    v_coincidencias INTEGER;
BEGIN
    SELECT pg_catalog.pg_get_functiondef(
        'public.eliminar_usuario_seguro(text,text)'::regprocedure
    )
    INTO v_definicion;

    v_fragmento := $old$DELETE FROM public.users WHERE username = p_username;$old$;

    v_sustitucion := $new$
    -- Eliminar el historial económico del usuario.
    DELETE FROM public.historial_configuracion_economica
    WHERE club_code = v_objetivo.club_code
      AND storage_key = v_objetivo.storage_key;

    -- Eliminar las configuraciones económicas del usuario.
    DELETE FROM public.importes_semanales_voluntarios
    WHERE club_code = v_objetivo.club_code
      AND storage_key = v_objetivo.storage_key;

    -- Eliminar definitivamente el usuario.
    DELETE FROM public.users WHERE username = p_username;
$new$;

    v_coincidencias := (
        length(v_definicion) -
        length(replace(v_definicion, v_fragmento, ''))
    ) / length(v_fragmento);

    IF v_coincidencias <> 1 THEN
        RAISE EXCEPTION
            'No se ha localizado exactamente una eliminacion de usuario';
    END IF;

    v_definicion := replace(
        v_definicion,
        v_fragmento,
        v_sustitucion
    );

        EXECUTE v_definicion;
END;
$migration$;

COMMIT;