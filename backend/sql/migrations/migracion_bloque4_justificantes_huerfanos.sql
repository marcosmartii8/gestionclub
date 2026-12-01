-- GestDeVol 2.0: bloque 4 consolidado.
-- Incluye seguimiento persistente, reconciliacion segura y origen Storage configurable.
BEGIN;

DO $preflight$
DECLARE
    v_required text;
    v_rel oid;
BEGIN
    FOREACH v_required IN ARRAY ARRAY[
        'users',
        'formularios',
        'gastos_transporte',
        'gastos_dietas',
        'cola_eliminacion_justificantes',
        'configuracion_storage_segura'
    ]
    LOOP
        v_rel := pg_catalog.to_regclass('public.' || v_required);
        IF v_rel IS NULL THEN
            RAISE EXCEPTION 'Falta objeto del bloque 3: public.%', v_required;
        END IF;
    END LOOP;

    IF pg_catalog.to_regprocedure(
        'public.normalizar_ruta_storage(text)'
    ) IS NULL THEN
        RAISE EXCEPTION 'Falta el normalizador de rutas del bloque 3';
    END IF;
END;
$preflight$;

CREATE TABLE IF NOT EXISTS public.archivos_justificantes_pendientes (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    storage_path text NOT NULL UNIQUE,
    categoria text NOT NULL CHECK (categoria IN ('transporte', 'dietas')),
    propietario text NOT NULL,
    actor text NOT NULL,
    year integer NOT NULL CHECK (year BETWEEN 2000 AND 2100),
    month integer NOT NULL CHECK (month BETWEEN 0 AND 11),
    estado text NOT NULL DEFAULT 'pendiente'
        CHECK (estado IN (
            'pendiente',
            'subido',
            'subida_incierta',
            'vinculado',
            'eliminacion_en_cola',
            'eliminado',
            'ausente'
        )),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
ALTER TABLE public.archivos_justificantes_pendientes OWNER TO postgres;
ALTER TABLE public.archivos_justificantes_pendientes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.archivos_justificantes_pendientes
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE ON public.archivos_justificantes_pendientes
    TO service_role;

CREATE INDEX IF NOT EXISTS idx_justificantes_pendientes_estado_fecha
    ON public.archivos_justificantes_pendientes (estado, created_at);

CREATE OR REPLACE FUNCTION public.registrar_justificante_pendiente(
    p_actor text,
    p_propietario text,
    p_storage_path text,
    p_categoria text,
    p_year integer,
    p_month integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_owner public.users%ROWTYPE;
    v_es_superadmin boolean := false;
    v_route text;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    IF p_actor IS NULL OR p_propietario IS NULL
       OR p_storage_path IS NULL OR p_categoria NOT IN ('transporte', 'dietas')
       OR p_year NOT BETWEEN 2000 AND 2100
       OR p_month NOT BETWEEN 0 AND 11 THEN
        RETURN jsonb_build_object('estado', 'DENEGADO');
    END IF;

    SELECT * INTO v_actor FROM public.users
    WHERE username = p_actor;
    SELECT * INTO v_owner FROM public.users
    WHERE username = p_propietario;

    IF v_actor.username IS NULL
       OR v_actor.active IS DISTINCT FROM true
       OR v_actor.left_at IS NOT NULL
       OR v_owner.username IS NULL THEN
        RETURN jsonb_build_object('estado', 'DENEGADO');
    END IF;

    v_es_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = 'SUPERADMIN';

    IF v_actor.username <> v_owner.username
       AND (
           v_actor.role NOT IN ('lider', 'administrador')
           OR (
               NOT v_es_superadmin
               AND v_actor.club_code IS DISTINCT FROM v_owner.club_code
           )
       ) THEN
        RETURN jsonb_build_object('estado', 'DENEGADO');
    END IF;

    v_route :=
        'clubs/' || public.normalizar_ruta_storage(v_owner.club_code) ||
        '/usuarios/' || public.normalizar_ruta_storage(v_owner.username) ||
        '/' || p_year::text ||
        '/' || pg_catalog.lpad((p_month + 1)::text, 2, '0') ||
        '/' || p_categoria || '/';

    IF p_storage_path !~ (
        '^' || v_route || '[a-zA-Z0-9_.-]+$'
    ) THEN
        RETURN jsonb_build_object('estado', 'DENEGADO');
    END IF;

    INSERT INTO public.archivos_justificantes_pendientes (
        storage_path, categoria, propietario, actor, year, month, estado
    )
    VALUES (
        p_storage_path, p_categoria, p_propietario, p_actor,
        p_year, p_month, 'pendiente'
    )
    ON CONFLICT (storage_path) DO UPDATE
    SET propietario = EXCLUDED.propietario,
        actor = EXCLUDED.actor,
        categoria = EXCLUDED.categoria,
        year = EXCLUDED.year,
        month = EXCLUDED.month,
        estado = 'pendiente',
        updated_at = pg_catalog.clock_timestamp();

    RETURN jsonb_build_object('estado', 'REGISTRADO');
END;
$function$;
REVOKE ALL ON FUNCTION public.registrar_justificante_pendiente(text,text,text,text,integer,integer)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.registrar_justificante_pendiente(text,text,text,text,integer,integer)
    TO service_role;

CREATE OR REPLACE FUNCTION public.marcar_justificante_subido(p_storage_path text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    UPDATE public.archivos_justificantes_pendientes
    SET estado = 'subido', updated_at = pg_catalog.clock_timestamp()
    WHERE storage_path = p_storage_path;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('estado', 'NO_REGISTRADO');
    END IF;
    RETURN jsonb_build_object('estado', 'SUBIDO');
END;
$function$;
REVOKE ALL ON FUNCTION public.marcar_justificante_subido(text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marcar_justificante_subido(text) TO service_role;

CREATE OR REPLACE FUNCTION public.marcar_justificante_subida_incierta(p_storage_path text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    UPDATE public.archivos_justificantes_pendientes
    SET estado = 'subida_incierta',
        updated_at = pg_catalog.clock_timestamp()
    WHERE storage_path = p_storage_path;
    RETURN jsonb_build_object('estado', 'INCIERTA');
END;
$function$;
REVOKE ALL ON FUNCTION public.marcar_justificante_subida_incierta(text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.marcar_justificante_subida_incierta(text) TO service_role;

CREATE OR REPLACE FUNCTION public.gestionar_referencia_justificante()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_origin text;
    v_marker text;
    v_old_path text;
    v_new_path text;
    v_categoria text;
    v_form_id bigint;
    v_gasto_id bigint;
BEGIN
    SELECT s.origen_publico INTO v_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_origin IS NULL THEN
        RETURN COALESCE(NEW, OLD);
    END IF;

    v_marker := '/storage/v1/object/public/formularios-archivos/';
    v_categoria := CASE TG_TABLE_NAME
        WHEN 'gastos_transporte' THEN 'transporte'
        WHEN 'gastos_dietas' THEN 'dietas'
        ELSE NULL
    END;
    IF v_categoria IS NULL THEN
        RETURN COALESCE(NEW, OLD);
    END IF;

    IF TG_OP = 'DELETE' THEN
        v_form_id := OLD.formulario_id;
        v_gasto_id := OLD.id;
        v_old_path := CASE
            WHEN OLD.archivo LIKE v_origin || v_marker || '%'
            THEN pg_catalog.substring(OLD.archivo, pg_catalog.length(v_origin || v_marker) + 1)
            ELSE NULL
        END;
        v_new_path := NULL;
    ELSE
        v_form_id := NEW.formulario_id;
        v_gasto_id := NEW.id;
        v_old_path := CASE
            WHEN TG_OP = 'UPDATE' AND OLD.archivo LIKE v_origin || v_marker || '%'
            THEN pg_catalog.substring(OLD.archivo, pg_catalog.length(v_origin || v_marker) + 1)
            ELSE NULL
        END;
        v_new_path := CASE
            WHEN NEW.archivo LIKE v_origin || v_marker || '%'
            THEN pg_catalog.substring(NEW.archivo, pg_catalog.length(v_origin || v_marker) + 1)
            ELSE NULL
        END;
    END IF;

    IF v_new_path IS NOT NULL THEN
        UPDATE public.archivos_justificantes_pendientes
        SET estado = 'vinculado', updated_at = pg_catalog.clock_timestamp()
        WHERE storage_path = v_new_path;
    END IF;

    IF v_old_path IS NOT NULL
       AND v_old_path IS DISTINCT FROM v_new_path
       AND NOT EXISTS (
           SELECT 1 FROM public.gastos_transporte g
           WHERE g.archivo LIKE v_origin || v_marker || '%'
             AND pg_catalog.substring(g.archivo, pg_catalog.length(v_origin || v_marker) + 1) = v_old_path
       )
       AND NOT EXISTS (
           SELECT 1 FROM public.gastos_dietas g
           WHERE g.archivo LIKE v_origin || v_marker || '%'
             AND pg_catalog.substring(g.archivo, pg_catalog.length(v_origin || v_marker) + 1) = v_old_path
       ) THEN
        INSERT INTO public.cola_eliminacion_justificantes (
            categoria, gasto_id, storage_path
        )
        VALUES (v_categoria, v_gasto_id, v_old_path)
        ON CONFLICT (storage_path) DO NOTHING;
    END IF;

    RETURN COALESCE(NEW, OLD);
END;
$function$;
REVOKE ALL ON FUNCTION public.gestionar_referencia_justificante() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_gestionar_referencia_justificante ON public.gastos_transporte;
CREATE TRIGGER trg_gestionar_referencia_justificante
AFTER INSERT OR UPDATE OR DELETE ON public.gastos_transporte
FOR EACH ROW EXECUTE FUNCTION public.gestionar_referencia_justificante();

DROP TRIGGER IF EXISTS trg_gestionar_referencia_justificante ON public.gastos_dietas;
CREATE TRIGGER trg_gestionar_referencia_justificante
AFTER INSERT OR UPDATE OR DELETE ON public.gastos_dietas
FOR EACH ROW EXECUTE FUNCTION public.gestionar_referencia_justificante();

CREATE OR REPLACE FUNCTION public.reconciliar_justificantes_huerfanos()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_pending record;
    v_origin text;
    v_marker text;
    v_exists boolean;
    v_referenced boolean;
    v_revisados integer := 0;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    SELECT s.origen_publico INTO v_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_origin IS NULL THEN
        RETURN jsonb_build_object(
            'estado', 'ERROR_CONFIGURACION',
            'revisados', 0
        );
    END IF;
    v_marker := '/storage/v1/object/public/formularios-archivos/';

    FOR v_pending IN
        SELECT *
        FROM public.archivos_justificantes_pendientes
        WHERE estado IN ('pendiente', 'subido', 'subida_incierta')
          AND created_at <= pg_catalog.clock_timestamp() - interval '24 hours'
        ORDER BY created_at
        FOR UPDATE
    LOOP
        v_revisados := v_revisados + 1;

        v_referenced :=
            EXISTS (
                SELECT 1 FROM public.gastos_transporte g
                WHERE g.archivo IS NOT NULL
                  AND g.archivo LIKE v_origin || v_marker || '%'
                  AND pg_catalog.substring(
                      g.archivo,
                      pg_catalog.length(v_origin || v_marker) + 1
                  ) = v_pending.storage_path
            )
            OR EXISTS (
                SELECT 1 FROM public.gastos_dietas g
                WHERE g.archivo IS NOT NULL
                  AND g.archivo LIKE v_origin || v_marker || '%'
                  AND pg_catalog.substring(
                      g.archivo,
                      pg_catalog.length(v_origin || v_marker) + 1
                  ) = v_pending.storage_path
            );

        IF v_referenced THEN
            UPDATE public.archivos_justificantes_pendientes
            SET estado = 'vinculado', updated_at = pg_catalog.clock_timestamp()
            WHERE id = v_pending.id;
            CONTINUE;
        END IF;

        IF v_pending.storage_path !~
           '^clubs/[a-zA-Z0-9_-]+/usuarios/[a-zA-Z0-9_-]+/[0-9]{4}/(0[1-9]|1[0-2])/(transporte|dietas)/[a-zA-Z0-9_.-]+$'
        THEN
            CONTINUE;
        END IF;

        SELECT EXISTS (
            SELECT 1 FROM storage.objects
            WHERE bucket_id = 'formularios-archivos'
              AND name = v_pending.storage_path
              AND is_delete_marker = false
        ) INTO v_exists;

        IF NOT v_exists THEN
            UPDATE public.archivos_justificantes_pendientes
            SET estado = 'ausente', updated_at = pg_catalog.clock_timestamp()
            WHERE id = v_pending.id;
            CONTINUE;
        END IF;

        INSERT INTO public.cola_eliminacion_justificantes (
            categoria, gasto_id, storage_path
        )
        VALUES (
            v_pending.categoria,
            0,
            v_pending.storage_path
        )
        ON CONFLICT (storage_path) DO NOTHING;

        UPDATE public.archivos_justificantes_pendientes
        SET estado = CASE
                WHEN EXISTS (
                    SELECT 1 FROM public.cola_eliminacion_justificantes q
                    WHERE q.storage_path = v_pending.storage_path
                ) THEN 'eliminacion_en_cola'
                ELSE estado
            END,
            updated_at = pg_catalog.clock_timestamp()
        WHERE id = v_pending.id;
    END LOOP;

    RETURN jsonb_build_object(
        'estado', 'OK',
        'revisados', v_revisados
    );
END;
$function$;
REVOKE ALL ON FUNCTION public.reconciliar_justificantes_huerfanos()
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reconciliar_justificantes_huerfanos()
    TO service_role;

CREATE OR REPLACE FUNCTION public.registrar_caducidad_justificante(
    p_categoria text,
    p_gasto_id bigint,
    p_archivo text,
    p_storage_path text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_formulario_id bigint;
    v_fecha date;
    v_archivo text;
    v_fecha_actual date;
    v_ruta_esperada text;
    v_storage_origin text;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    v_fecha_actual :=
        (pg_catalog.now() AT TIME ZONE 'Europe/Madrid')::date;

    SELECT s.origen_publico INTO v_storage_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_storage_origin IS NULL THEN
        RETURN FALSE;
    END IF;

    IF p_categoria IS NULL
       OR p_categoria NOT IN ('transporte', 'dietas')
       OR p_archivo IS NULL
       OR p_storage_path IS NULL
       OR pg_catalog.btrim(p_archivo) = ''
       OR pg_catalog.btrim(p_storage_path) = '' THEN
        RETURN FALSE;
    END IF;

    IF p_categoria = 'transporte' THEN
        SELECT formulario_id
        INTO v_formulario_id
        FROM public.gastos_transporte
        WHERE id = p_gasto_id;
    ELSE
        SELECT formulario_id
        INTO v_formulario_id
        FROM public.gastos_dietas
        WHERE id = p_gasto_id;
    END IF;
    IF v_formulario_id IS NULL THEN
        RETURN FALSE;
    END IF;

    PERFORM id
    FROM public.formularios
    WHERE id = v_formulario_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF p_categoria = 'transporte' THEN
        SELECT fecha, archivo
        INTO v_fecha, v_archivo
        FROM public.gastos_transporte
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id
        FOR UPDATE;
    ELSE
        SELECT fecha, archivo
        INTO v_fecha, v_archivo
        FROM public.gastos_dietas
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id
        FOR UPDATE;
    END IF;
    IF NOT FOUND OR v_archivo IS DISTINCT FROM p_archivo THEN
        RETURN FALSE;
    END IF;

    IF v_fecha IS NULL
       OR (v_fecha + interval '3 months')::date > v_fecha_actual THEN
        RETURN FALSE;
    END IF;

    SELECT
        'clubs/' ||
        public.normalizar_ruta_storage(u.club_code) ||
        '/usuarios/' ||
        public.normalizar_ruta_storage(f.username) ||
        '/' || f.year::text ||
        '/' || pg_catalog.lpad((f.month + 1)::text, 2, '0') ||
        '/' || p_categoria || '/'
    INTO v_ruta_esperada
    FROM public.formularios f
    JOIN public.users u ON u.username = f.username
    WHERE f.id = v_formulario_id;
    IF v_ruta_esperada IS NULL
       OR p_storage_path !~ (
           '^' || v_ruta_esperada || '[a-zA-Z0-9_.-]+$'
       )
       OR pg_catalog.split_part(p_storage_path, '/', 8) IN ('.', '..')
       OR v_archivo IS DISTINCT FROM (
           v_storage_origin ||
           '/storage/v1/object/public/formularios-archivos/' ||
           p_storage_path
       )
       OR p_storage_path !~ '^clubs/[a-z0-9_]+/usuarios/[a-z0-9_]+/[0-9]{4}/(0[1-9]|1[0-2])/(transporte|dietas)/[a-zA-Z0-9_.-]+$'
    THEN
        RETURN FALSE;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.gastos_transporte
        WHERE archivo = v_archivo
          AND (
              p_categoria <> 'transporte'
              OR id <> p_gasto_id
          )
    ) OR EXISTS (
        SELECT 1
        FROM public.gastos_dietas
        WHERE archivo = v_archivo
          AND (
              p_categoria <> 'dietas'
              OR id <> p_gasto_id
          )
    ) THEN
        RETURN FALSE;
    END IF;

    INSERT INTO public.cola_eliminacion_justificantes (
        categoria, gasto_id, storage_path
    )
    VALUES (p_categoria, p_gasto_id, p_storage_path)
    ON CONFLICT (storage_path) DO NOTHING;

    IF p_categoria = 'transporte' THEN
        UPDATE public.gastos_transporte
        SET archivo = NULL,
            justificante_caducado_at = pg_catalog.now()
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id;
    ELSE
        UPDATE public.gastos_dietas
        SET archivo = NULL,
            justificante_caducado_at = pg_catalog.now()
        WHERE id = p_gasto_id
          AND formulario_id = v_formulario_id;
    END IF;

    UPDATE public.archivos_justificantes_pendientes
    SET estado = 'eliminacion_en_cola',
        updated_at = pg_catalog.clock_timestamp()
    WHERE storage_path = p_storage_path;

    RETURN TRUE;
END;
$function$;
REVOKE ALL ON FUNCTION public.registrar_caducidad_justificante(
    text, bigint, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.registrar_caducidad_justificante(
    text, bigint, text, text
) TO service_role;

CREATE OR REPLACE FUNCTION public.eliminar_formulario_seguro(
    p_formulario_id bigint
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_ruta_esperada text;
    v_archivos jsonb;
    v_storage_origin text;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    PERFORM id
    FROM public.formularios
    WHERE id = p_formulario_id
    FOR UPDATE;
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    SELECT s.origen_publico INTO v_storage_origin
    FROM public.configuracion_storage_segura s
    WHERE s.bucket = 'formularios-archivos';
    IF v_storage_origin IS NULL THEN
        RAISE EXCEPTION 'Falta el origen Storage configurado';
    END IF;

    SELECT
        'clubs/' ||
        public.normalizar_ruta_storage(u.club_code) ||
        '/usuarios/' ||
        public.normalizar_ruta_storage(f.username) ||
        '/' || f.year::text ||
        '/' || pg_catalog.lpad((f.month + 1)::text, 2, '0') || '/'
    INTO v_ruta_esperada
    FROM public.formularios f
    JOIN public.users u ON u.username = f.username
    WHERE f.id = p_formulario_id;
    IF v_ruta_esperada IS NULL THEN
        RAISE EXCEPTION 'No se ha identificado al propietario';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.formularios f
        JOIN public.users propietario ON propietario.username = f.username
        JOIN public.users otro
          ON public.normalizar_ruta_storage(otro.club_code)
           = public.normalizar_ruta_storage(propietario.club_code)
        WHERE f.id = p_formulario_id
          AND (
              otro.club_code IS DISTINCT FROM propietario.club_code
              OR (
                  otro.username IS DISTINCT FROM propietario.username
                  AND public.normalizar_ruta_storage(otro.username)
                    = public.normalizar_ruta_storage(propietario.username)
              )
          )
    ) THEN
        RAISE EXCEPTION 'Existe una colision en las rutas de almacenamiento';
    END IF;

    SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(g)), '[]'::jsonb)
    INTO v_archivos
    FROM (
        SELECT id, archivo, 'transporte' AS categoria
        FROM public.gastos_transporte
        WHERE formulario_id = p_formulario_id
        UNION ALL
        SELECT id, archivo, 'dietas' AS categoria
        FROM public.gastos_dietas
        WHERE formulario_id = p_formulario_id
    ) g;

    DELETE FROM public.formularios WHERE id = p_formulario_id;

    INSERT INTO public.cola_eliminacion_justificantes (
        categoria, gasto_id, storage_path
    )
    SELECT
        g.categoria,
        g.id,
        pg_catalog.split_part(
            g.archivo,
            '/storage/v1/object/public/formularios-archivos/',
            2
        )
    FROM pg_catalog.jsonb_to_recordset(v_archivos)
        AS g(id bigint, archivo text, categoria text)
    WHERE g.archivo IS NOT NULL
      AND g.archivo ~ (
          '^' || pg_catalog.replace(v_storage_origin, '.', '[.]') ||
          '/storage/v1/object/public/formularios-archivos/' ||
          v_ruta_esperada ||
          g.categoria ||
          '/[a-zA-Z0-9_.-]+$'
      )
      AND pg_catalog.split_part(
          pg_catalog.split_part(
              g.archivo,
              '/storage/v1/object/public/formularios-archivos/',
              2
          ),
          '/',
          8
      ) NOT IN ('.', '..')
      AND NOT EXISTS (
          SELECT 1 FROM public.gastos_transporte d
          WHERE d.archivo = g.archivo
      )
      AND NOT EXISTS (
          SELECT 1 FROM public.gastos_dietas d
          WHERE d.archivo = g.archivo
      )
    ON CONFLICT (storage_path) DO NOTHING;

    RETURN TRUE;
END;
$function$;
REVOKE ALL ON FUNCTION public.eliminar_formulario_seguro(bigint)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.eliminar_formulario_seguro(bigint)
    TO service_role;

COMMIT;
