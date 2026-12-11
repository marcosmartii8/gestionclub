BEGIN;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('firmas-presidentes', 'firmas-presidentes', FALSE, 2097152,
        ARRAY['image/png', 'image/jpeg']::text[]);

CREATE TABLE public.firmas_presidentes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    club_code VARCHAR(50) NOT NULL,
    club_code_activo VARCHAR(50) REFERENCES public.clubs(club_code)
        ON UPDATE RESTRICT ON DELETE RESTRICT,
    president_name TEXT NOT NULL,
    president_dni TEXT NOT NULL,
    storage_path TEXT NOT NULL UNIQUE,
    autoriza_acuerdos BOOLEAN NOT NULL DEFAULT FALSE,
    autoriza_hojas_gastos BOOLEAN NOT NULL DEFAULT FALSE,
    autorizado_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    evidencia_autorizacion TEXT NOT NULL,
    registrado_por TEXT NOT NULL,
    registrado_por_storage_key TEXT NOT NULL,
    revocado_at TIMESTAMPTZ,
    revocado_por TEXT,
    revocado_por_storage_key TEXT,
    motivo_revocacion TEXT,
    tipo_revocacion TEXT
);

ALTER TABLE public.firmas_presidentes
    ADD CONSTRAINT firmas_club_valido_ck CHECK (
        upper(club_code) <> 'SUPERADMIN'
        AND club_code ~ '^[A-Za-z0-9_-]{1,50}$'
        AND club_code ~ '[A-Za-z0-9]'
    ),
    ADD CONSTRAINT firmas_presidente_nombre_ck CHECK (
        length(btrim(president_name)) BETWEEN 1 AND 200
        AND president_name !~ '[[:cntrl:]]'
    ),
    ADD CONSTRAINT firmas_presidente_dni_ck CHECK (
        length(btrim(president_dni)) BETWEEN 1 AND 30
        AND president_dni !~ '[[:cntrl:]]'
    ),
    ADD CONSTRAINT firmas_autorizacion_ck CHECK (
        autoriza_acuerdos OR autoriza_hojas_gastos
    ),
    ADD CONSTRAINT firmas_evidencia_ck CHECK (
        length(btrim(evidencia_autorizacion)) BETWEEN 1 AND 2000
    ),
    ADD CONSTRAINT firmas_registrado_por_ck CHECK (
        registrado_por ~ '^[A-Za-z0-9_-]{1,100}$'
        AND registrado_por_storage_key ~ '^[a-z0-9_]+$'
    ),
    ADD CONSTRAINT firmas_revocacion_ck CHECK (
        (revocado_at IS NULL AND revocado_por IS NULL
         AND revocado_por_storage_key IS NULL AND motivo_revocacion IS NULL
         AND tipo_revocacion IS NULL)
        OR
        (revocado_at IS NOT NULL AND revocado_at >= autorizado_at
         AND motivo_revocacion IS NOT NULL
         AND length(btrim(motivo_revocacion)) BETWEEN 1 AND 1000
         AND tipo_revocacion IS NOT NULL
         AND (
             (tipo_revocacion = 'manual'
              AND revocado_por IS NOT NULL
              AND revocado_por ~ '^[A-Za-z0-9_-]{1,100}$'
              AND revocado_por_storage_key IS NOT NULL
              AND revocado_por_storage_key ~ '^[a-z0-9_]+$')
             OR
             (tipo_revocacion = 'automatica'
              AND revocado_por IS NULL AND revocado_por_storage_key IS NULL)
         ))
    ),
    ADD CONSTRAINT firmas_storage_path_ck CHECK (
        storage_path IN (
            'clubs/' || club_code || '/firmas/' || id::text || '.png',
            'clubs/' || club_code || '/firmas/' || id::text || '.jpg'
        )
    ),
    ADD CONSTRAINT firmas_club_activo_ck CHECK (
        (club_code_activo IS NOT NULL AND club_code_activo = club_code)
        OR (club_code_activo IS NULL AND revocado_at IS NOT NULL)
    );

CREATE UNIQUE INDEX firmas_presidentes_vigente_uq
    ON public.firmas_presidentes (club_code) WHERE revocado_at IS NULL;

ALTER TABLE public.firmas_presidentes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.firmas_presidentes FORCE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.firmas_presidentes
    FROM PUBLIC, anon, authenticated, service_role;

-- Invalidacion transaccional al cambiar los datos del presidente.
CREATE FUNCTION public.revocar_firma_por_cambio_presidente()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    UPDATE public.firmas_presidentes
    SET revocado_at = greatest(pg_catalog.clock_timestamp(), autorizado_at),
        tipo_revocacion = 'automatica',
        motivo_revocacion = 'Cambio de los datos del presidente',
        revocado_por = NULL,
        revocado_por_storage_key = NULL
    WHERE club_code_activo = OLD.club_code
      AND revocado_at IS NULL;
    RETURN NEW;
END;
$function$;

REVOKE ALL PRIVILEGES ON FUNCTION public.revocar_firma_por_cambio_presidente()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_revocar_firma_por_cambio_presidente
AFTER UPDATE ON public.clubs
FOR EACH ROW
WHEN (OLD.nom_presidente IS DISTINCT FROM NEW.nom_presidente
      OR OLD.dni_presidente IS DISTINCT FROM NEW.dni_presidente)
EXECUTE FUNCTION public.revocar_firma_por_cambio_presidente();

-- Cola independiente de limpieza de imágenes revocadas.
CREATE TABLE public.cola_eliminacion_firmas (
    firma_id UUID PRIMARY KEY REFERENCES public.firmas_presidentes(id)
        ON DELETE RESTRICT,
    creado_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    intentos INTEGER NOT NULL DEFAULT 0 CHECK (intentos >= 0),
    eliminado_at TIMESTAMPTZ,
    ultimo_error TEXT
);

ALTER TABLE public.cola_eliminacion_firmas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cola_eliminacion_firmas FORCE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.cola_eliminacion_firmas
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.encolar_limpieza_firma_revocada()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    INSERT INTO public.cola_eliminacion_firmas (firma_id)
    VALUES (NEW.id)
    ON CONFLICT (firma_id) DO NOTHING;
    RETURN NEW;
END;
$function$;

REVOKE ALL PRIVILEGES ON FUNCTION public.encolar_limpieza_firma_revocada()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_encolar_limpieza_firma_revocada
AFTER UPDATE ON public.firmas_presidentes
FOR EACH ROW
WHEN (OLD.revocado_at IS NULL AND NEW.revocado_at IS NOT NULL)
EXECUTE FUNCTION public.encolar_limpieza_firma_revocada();

-- Desvinculacion transaccional de firmas antes de eliminar un club.
-- Se ejecuta tambien cuando eliminar_club_seguro realiza el DELETE.
CREATE FUNCTION public.desvincular_firmas_club_eliminado()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    UPDATE public.firmas_presidentes
    SET revocado_at = greatest(pg_catalog.clock_timestamp(), autorizado_at),
        tipo_revocacion = 'automatica',
        motivo_revocacion = 'Eliminacion del club',
        revocado_por = NULL,
        revocado_por_storage_key = NULL,
        club_code_activo = NULL
    WHERE club_code_activo = OLD.club_code
      AND revocado_at IS NULL;

    -- Conservar los datos originales de las revocaciones anteriores.
    UPDATE public.firmas_presidentes
    SET club_code_activo = NULL
    WHERE club_code_activo = OLD.club_code
      AND revocado_at IS NOT NULL;

    RETURN OLD;
END;
$function$;

REVOKE ALL PRIVILEGES ON FUNCTION public.desvincular_firmas_club_eliminado()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_desvincular_firmas_club_eliminado
BEFORE DELETE ON public.clubs
FOR EACH ROW
EXECUTE FUNCTION public.desvincular_firmas_club_eliminado();

-- Reserva exclusiva de cada intento de limpieza.
ALTER TABLE public.cola_eliminacion_firmas
    ADD COLUMN intento_id UUID,
    ADD COLUMN intento_iniciado_at TIMESTAMPTZ,
    ADD CONSTRAINT firmas_intento_coherente_ck CHECK (
        (intento_id IS NULL) = (intento_iniciado_at IS NULL)
        AND (eliminado_at IS NULL OR intento_id IS NULL)
    );

CREATE FUNCTION public.autorizar_limpieza_firma(p_firma_id UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_firma public.firmas_presidentes%ROWTYPE;
    v_cola public.cola_eliminacion_firmas%ROWTYPE;
    v_intento UUID;
BEGIN
    SELECT * INTO v_firma FROM public.firmas_presidentes
    WHERE id = p_firma_id FOR UPDATE;
    IF NOT FOUND OR v_firma.revocado_at IS NULL THEN
        RETURN jsonb_build_object('estado', 'NO_AUTORIZADO');
    END IF;
    SELECT * INTO v_cola FROM public.cola_eliminacion_firmas
    WHERE firma_id = p_firma_id FOR UPDATE;
    IF NOT FOUND OR v_cola.eliminado_at IS NOT NULL THEN
        RETURN jsonb_build_object('estado', 'NO_PENDIENTE');
    END IF;
    IF v_cola.intento_id IS NOT NULL AND
       v_cola.intento_iniciado_at > clock_timestamp() - interval '30 minutes' THEN
        RETURN jsonb_build_object('estado', 'OCUPADO');
    END IF;
    v_intento := gen_random_uuid();
    UPDATE public.cola_eliminacion_firmas
    SET intento_id = v_intento, intento_iniciado_at = clock_timestamp(),
        intentos = intentos + 1, ultimo_error = NULL
    WHERE firma_id = p_firma_id;
    RETURN jsonb_build_object('estado', 'OK', 'firma_id', p_firma_id,
        'intento_id', v_intento, 'storage_path', v_firma.storage_path);
END;
$function$;

CREATE FUNCTION public.finalizar_limpieza_firma(p_firma_id UUID, p_intento_id UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_firma public.firmas_presidentes%ROWTYPE;
    v_cola public.cola_eliminacion_firmas%ROWTYPE;
BEGIN
    SELECT * INTO v_firma FROM public.firmas_presidentes
    WHERE id = p_firma_id FOR UPDATE;
    IF NOT FOUND OR v_firma.revocado_at IS NULL THEN
        RETURN jsonb_build_object('estado', 'NO_AUTORIZADO');
    END IF;
    SELECT * INTO v_cola FROM public.cola_eliminacion_firmas
    WHERE firma_id = p_firma_id FOR UPDATE;
    IF NOT FOUND OR p_intento_id IS NULL OR
       v_cola.intento_id IS DISTINCT FROM p_intento_id THEN
        RETURN jsonb_build_object('estado', 'INTENTO_NO_VALIDO');
    END IF;
    IF EXISTS (SELECT 1 FROM storage.objects
        WHERE bucket_id = 'firmas-presidentes'
          AND name = v_firma.storage_path AND NOT is_delete_marker) THEN
        UPDATE public.cola_eliminacion_firmas
        SET intento_id = NULL, intento_iniciado_at = NULL,
            ultimo_error = 'Objeto todavia presente en Storage'
        WHERE firma_id = p_firma_id;
        RETURN jsonb_build_object('estado', 'PENDIENTE');
    END IF;
    UPDATE public.cola_eliminacion_firmas
    SET intento_id = NULL, intento_iniciado_at = NULL,
        eliminado_at = clock_timestamp(), ultimo_error = NULL
    WHERE firma_id = p_firma_id;
    RETURN jsonb_build_object('estado', 'OK');
END;
$function$;

CREATE FUNCTION public.recuperar_firmas_reaparecidas()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_total integer;
BEGIN
    UPDATE public.cola_eliminacion_firmas q
    SET eliminado_at = NULL, ultimo_error = 'Objeto reaparecido en Storage'
    FROM public.firmas_presidentes f
    WHERE q.firma_id = f.id AND f.revocado_at IS NOT NULL
      AND q.eliminado_at IS NOT NULL
      AND EXISTS (SELECT 1 FROM storage.objects o
          WHERE o.bucket_id = 'firmas-presidentes'
            AND o.name = f.storage_path AND NOT o.is_delete_marker);
    GET DIAGNOSTICS v_total = ROW_COUNT;
    RETURN v_total;
END;
$function$;

REVOKE ALL ON FUNCTION public.autorizar_limpieza_firma(UUID),
    public.finalizar_limpieza_firma(UUID, UUID),
    public.recuperar_firmas_reaparecidas()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.autorizar_limpieza_firma(UUID),
    public.finalizar_limpieza_firma(UUID, UUID),
    public.recuperar_firmas_reaparecidas() TO service_role;

-- Registro previo de subidas; el UUID se reutiliza como ID de autorización.
CREATE TABLE public.operaciones_firmas (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    club_code VARCHAR(50) NOT NULL CHECK (
        club_code ~ '^[A-Za-z0-9_-]{1,50}$'
        AND club_code ~ '[A-Za-z0-9]' AND upper(club_code) <> 'SUPERADMIN'),
    storage_path TEXT NOT NULL UNIQUE,
    registrado_por TEXT NOT NULL CHECK (registrado_por ~ '^[A-Za-z0-9_-]{1,100}$'),
    registrado_por_storage_key TEXT NOT NULL CHECK (registrado_por_storage_key ~ '^[a-z0-9_]+$'),
    president_name TEXT NOT NULL CHECK (length(btrim(president_name)) BETWEEN 1 AND 200),
    president_dni TEXT NOT NULL CHECK (length(btrim(president_dni)) BETWEEN 1 AND 30),
    estado TEXT NOT NULL DEFAULT 'pendiente' CHECK (estado IN (
        'pendiente', 'subida', 'vinculada', 'limpieza_pendiente', 'limpiando', 'eliminada')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    intentos INTEGER NOT NULL DEFAULT 0 CHECK (intentos >= 0),
    ultimo_error TEXT,
    intento_id UUID,
    intento_iniciado_at TIMESTAMPTZ,
    eliminado_at TIMESTAMPTZ,
    CONSTRAINT operaciones_firmas_ruta_ck CHECK (storage_path IN (
        'clubs/' || club_code || '/firmas/' || id::text || '.png',
        'clubs/' || club_code || '/firmas/' || id::text || '.jpg')),
    CONSTRAINT operaciones_firmas_intento_ck CHECK (
        (estado = 'limpiando' AND intento_id IS NOT NULL AND intento_iniciado_at IS NOT NULL)
        OR (estado <> 'limpiando' AND intento_id IS NULL AND intento_iniciado_at IS NULL)),
    CONSTRAINT operaciones_firmas_eliminada_ck CHECK (
        (estado = 'eliminada') = (eliminado_at IS NOT NULL)),
    CONSTRAINT operaciones_firmas_fechas_ck CHECK (updated_at >= created_at)
);

CREATE INDEX operaciones_firmas_estado_fecha_idx
    ON public.operaciones_firmas (estado, updated_at);

ALTER TABLE public.operaciones_firmas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.operaciones_firmas FORCE ROW LEVEL SECURITY;
REVOKE ALL PRIVILEGES ON TABLE public.operaciones_firmas
    FROM PUBLIC, anon, authenticated, service_role;

-- Las RPC posteriores deberán bloquear primero el club y luego la operación,
-- validar el actor y el presidente actual, y vincular la autorización y la
-- operación en una sola transacción. No reutilizar rutas ni UUID.
-- La limpieza de operaciones no vinculadas se implementará por separado.

-- Registro seguro previo a la subida. El actor procede del backend autenticado.
CREATE FUNCTION public.registrar_subida_firma_segura(p_actor TEXT, p_extension TEXT)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club public.clubs%ROWTYPE;
    v_id uuid := gen_random_uuid();
    v_path text;
BEGIN
    IF p_extension IS NULL OR p_extension NOT IN ('png', 'jpg') THEN
        RAISE EXCEPTION 'Formato no permitido' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL OR upper(v_actor.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_club FROM public.clubs WHERE club_code = v_actor.club_code FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users
    WHERE username = p_actor AND club_code = v_club.club_code FOR SHARE;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    IF coalesce(length(btrim(v_club.nom_presidente)), 0) NOT BETWEEN 1 AND 200
       OR coalesce(length(btrim(v_club.dni_presidente)), 0) NOT BETWEEN 1 AND 30
       OR v_club.nom_presidente ~ '[[:cntrl:]]' OR v_club.dni_presidente ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Datos del presidente incompletos o invalidos' USING ERRCODE = '22023';
    END IF;
    v_path := 'clubs/' || v_club.club_code || '/firmas/' || v_id::text || '.' || p_extension;
    INSERT INTO public.operaciones_firmas (id, club_code, storage_path, registrado_por,
        registrado_por_storage_key, president_name, president_dni)
    VALUES (v_id, v_club.club_code, v_path, v_actor.username,
        v_actor.storage_key, v_club.nom_presidente, v_club.dni_presidente);
    RETURN jsonb_build_object('estado', 'OK', 'operacion_id', v_id,
        'club_code', v_club.club_code, 'storage_path', v_path);
END;
$function$;
ALTER FUNCTION public.registrar_subida_firma_segura(TEXT, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.registrar_subida_firma_segura(TEXT, TEXT)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.registrar_subida_firma_segura(TEXT, TEXT) TO service_role;

-- Confirmación de subida: no concede autorización de firma.
CREATE FUNCTION public.confirmar_subida_firma_segura(p_actor TEXT, p_operacion_id UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club public.clubs%ROWTYPE;
    v_op public.operaciones_firmas%ROWTYPE;
BEGIN
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL OR upper(v_actor.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_club FROM public.clubs WHERE club_code = v_actor.club_code FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users
    WHERE username = p_actor AND club_code = v_club.club_code FOR SHARE;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_op FROM public.operaciones_firmas
    WHERE id = p_operacion_id AND club_code = v_club.club_code
      AND registrado_por_storage_key = v_actor.storage_key FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Operacion no autorizada' USING ERRCODE = '42501';
    END IF;
    IF v_op.estado NOT IN ('pendiente', 'subida')
       OR v_op.created_at <= clock_timestamp() - interval '24 hours'
       OR v_op.president_name IS DISTINCT FROM v_club.nom_presidente
       OR v_op.president_dni IS DISTINCT FROM v_club.dni_presidente THEN
        RAISE EXCEPTION 'Operacion caducada o no valida' USING ERRCODE = 'PT409';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.objects o
        WHERE o.bucket_id = 'firmas-presidentes' AND o.name = v_op.storage_path
          AND NOT o.is_delete_marker AND o.archived_at IS NULL) THEN
        RAISE EXCEPTION 'Imagen no disponible' USING ERRCODE = 'PT409';
    END IF;
    IF v_op.estado = 'pendiente' THEN
        UPDATE public.operaciones_firmas SET estado = 'subida', updated_at = clock_timestamp()
        WHERE id = v_op.id;
    END IF;
    RETURN jsonb_build_object('estado', 'OK', 'operacion_id', v_op.id,
        'club_code', v_op.club_code, 'storage_path', v_op.storage_path);
END;
$function$;
ALTER FUNCTION public.confirmar_subida_firma_segura(TEXT, UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.confirmar_subida_firma_segura(TEXT, UUID)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.confirmar_subida_firma_segura(TEXT, UUID) TO service_role;

-- Invalidar también las subidas no vinculadas al cambiar o eliminar el presidente/club.
CREATE FUNCTION public.invalidar_subidas_firma_club()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    UPDATE public.operaciones_firmas
    SET estado = 'limpieza_pendiente', updated_at = clock_timestamp()
    WHERE club_code = OLD.club_code AND estado IN ('pendiente', 'subida');
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$function$;
ALTER FUNCTION public.invalidar_subidas_firma_club() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.invalidar_subidas_firma_club()
    FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER trg_invalidar_subidas_cambio_presidente
AFTER UPDATE ON public.clubs FOR EACH ROW
WHEN (OLD.nom_presidente IS DISTINCT FROM NEW.nom_presidente
   OR OLD.dni_presidente IS DISTINCT FROM NEW.dni_presidente)
EXECUTE FUNCTION public.invalidar_subidas_firma_club();
CREATE TRIGGER trg_invalidar_subidas_eliminar_club
BEFORE DELETE ON public.clubs FOR EACH ROW
EXECUTE FUNCTION public.invalidar_subidas_firma_club();

-- Vinculación atómica. La evidencia es una referencia, no prueba por sí sola el consentimiento.
CREATE FUNCTION public.vincular_firma_segura(
    p_actor TEXT, p_operacion_id UUID, p_autoriza_acuerdos BOOLEAN,
    p_autoriza_hojas_gastos BOOLEAN, p_evidencia TEXT,
    p_firma_anterior_esperada UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club public.clubs%ROWTYPE;
    v_op public.operaciones_firmas%ROWTYPE;
    v_anterior uuid;
BEGIN
    IF p_autoriza_acuerdos IS NULL OR p_autoriza_hojas_gastos IS NULL
       OR NOT (p_autoriza_acuerdos OR p_autoriza_hojas_gastos)
       OR p_evidencia IS NULL OR length(btrim(p_evidencia)) NOT BETWEEN 1 AND 2000 THEN
        RAISE EXCEPTION 'Autorizacion no valida' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL OR upper(v_actor.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_club FROM public.clubs WHERE club_code = v_actor.club_code FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '22023'; END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor
        AND club_code = v_club.club_code FOR SHARE;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_op FROM public.operaciones_firmas WHERE id = p_operacion_id
        AND club_code = v_club.club_code AND registrado_por_storage_key = v_actor.storage_key FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Operacion no autorizada' USING ERRCODE = '42501'; END IF;
    IF v_op.estado <> 'subida' OR v_op.created_at <= clock_timestamp() - interval '24 hours'
       OR v_op.president_name IS DISTINCT FROM v_club.nom_presidente
       OR v_op.president_dni IS DISTINCT FROM v_club.dni_presidente THEN
        RAISE EXCEPTION 'Operacion caducada o no valida' USING ERRCODE = 'PT409';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'firmas-presidentes'
        AND o.name = v_op.storage_path AND NOT o.is_delete_marker AND o.archived_at IS NULL) THEN
        RAISE EXCEPTION 'Imagen no disponible' USING ERRCODE = 'PT409';
    END IF;
    SELECT id INTO v_anterior FROM public.firmas_presidentes
        WHERE club_code_activo = v_club.club_code AND revocado_at IS NULL FOR UPDATE;
    IF v_anterior IS DISTINCT FROM p_firma_anterior_esperada THEN
        RAISE EXCEPTION 'La firma vigente ha cambiado' USING ERRCODE = 'PT409';
    END IF;
    UPDATE public.firmas_presidentes SET revocado_at = greatest(clock_timestamp(), autorizado_at),
        tipo_revocacion = 'manual', motivo_revocacion = 'Sustitucion de firma',
        revocado_por = v_actor.username, revocado_por_storage_key = v_actor.storage_key
        WHERE id = v_anterior;
    INSERT INTO public.firmas_presidentes (id, club_code, club_code_activo, president_name,
        president_dni, storage_path, autoriza_acuerdos, autoriza_hojas_gastos,
        evidencia_autorizacion, registrado_por, registrado_por_storage_key)
    VALUES (v_op.id, v_club.club_code, v_club.club_code, v_op.president_name,
        v_op.president_dni, v_op.storage_path, p_autoriza_acuerdos, p_autoriza_hojas_gastos,
        btrim(p_evidencia), v_actor.username, v_actor.storage_key);
    UPDATE public.operaciones_firmas SET estado = 'vinculada', updated_at = clock_timestamp()
        WHERE id = v_op.id;
    RETURN jsonb_build_object('estado', 'OK', 'firma_id', v_op.id, 'club_code', v_club.club_code);
END;
$function$;
ALTER FUNCTION public.vincular_firma_segura(TEXT, UUID, BOOLEAN, BOOLEAN, TEXT, UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.vincular_firma_segura(TEXT, UUID, BOOLEAN, BOOLEAN, TEXT, UUID)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.vincular_firma_segura(TEXT, UUID, BOOLEAN, BOOLEAN, TEXT, UUID) TO service_role;

-- Revocación manual con comprobación de la autorización esperada.
CREATE FUNCTION public.revocar_firma_segura(
    p_actor TEXT, p_firma_id UUID, p_motivo TEXT)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club public.clubs%ROWTYPE;
BEGIN
    IF p_firma_id IS NULL OR p_motivo IS NULL
       OR length(btrim(p_motivo)) NOT BETWEEN 1 AND 1000
       OR p_motivo ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Datos de revocacion no validos' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL OR upper(v_actor.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_club FROM public.clubs WHERE club_code = v_actor.club_code FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor
        AND club_code = v_club.club_code FOR SHARE;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    UPDATE public.firmas_presidentes
    SET revocado_at = greatest(clock_timestamp(), autorizado_at),
        tipo_revocacion = 'manual', motivo_revocacion = btrim(p_motivo),
        revocado_por = v_actor.username, revocado_por_storage_key = v_actor.storage_key
    WHERE id = p_firma_id AND club_code_activo = v_club.club_code
        AND revocado_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Firma vigente no disponible' USING ERRCODE = 'PT409';
    END IF;
    RETURN jsonb_build_object('estado', 'OK', 'firma_id', p_firma_id,
        'club_code', v_club.club_code, 'cleanup_pending', true);
END;
$function$;
ALTER FUNCTION public.revocar_firma_segura(TEXT, UUID, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.revocar_firma_segura(TEXT, UUID, TEXT)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.revocar_firma_segura(TEXT, UUID, TEXT) TO service_role;

-- Consulta de estado de la firma: exclusivamente para líderes activos.
CREATE FUNCTION public.consultar_firma_vigente_segura(p_actor TEXT)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club public.clubs%ROWTYPE;
    v_firma jsonb;
BEGIN
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL OR upper(v_actor.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_club FROM public.clubs WHERE club_code = v_actor.club_code FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor
        AND club_code = v_club.club_code FOR SHARE;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT jsonb_build_object(
        'id', f.id,
        'president_name', f.president_name,
        'autoriza_acuerdos', f.autoriza_acuerdos,
        'autoriza_hojas_gastos', f.autoriza_hojas_gastos,
        'autorizado_at', f.autorizado_at,
        'registrado_por', f.registrado_por,
        'imagen_disponible', EXISTS (
            SELECT 1 FROM storage.objects o
            WHERE o.bucket_id = 'firmas-presidentes' AND o.name = f.storage_path
              AND NOT o.is_delete_marker AND o.archived_at IS NULL
        )
    ) INTO v_firma
    FROM public.firmas_presidentes f
    WHERE f.club_code_activo = v_club.club_code AND f.revocado_at IS NULL
      AND f.president_name = v_club.nom_presidente
      AND f.president_dni = v_club.dni_presidente;
    RETURN jsonb_build_object('estado', 'OK', 'club_code', v_club.club_code,
        'firma', v_firma);
END;
$function$;
ALTER FUNCTION public.consultar_firma_vigente_segura(TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.consultar_firma_vigente_segura(TEXT)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consultar_firma_vigente_segura(TEXT) TO service_role;

-- Historial paginado de autorizaciones, sin rutas ni evidencia sensible.
CREATE FUNCTION public.consultar_historial_firmas_seguro(
    p_actor TEXT, p_limite INTEGER DEFAULT 50, p_offset INTEGER DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club public.clubs%ROWTYPE;
    v_historial jsonb;
BEGIN
    IF p_limite IS NULL OR p_limite NOT BETWEEN 1 AND 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'Paginacion no valida' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL OR upper(v_actor.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO v_club FROM public.clubs WHERE club_code = v_actor.club_code FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '22023';
    END IF;
    SELECT * INTO v_actor FROM public.users WHERE username = p_actor
        AND club_code = v_club.club_code FOR SHARE;
    IF NOT FOUND OR v_actor.role <> 'lider' OR NOT v_actor.active
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT coalesce(jsonb_agg(to_jsonb(h) ORDER BY h.autorizado_at DESC, h.id DESC), '[]'::jsonb)
    INTO v_historial
    FROM (
        SELECT f.id, f.president_name, f.autoriza_acuerdos,
            f.autoriza_hojas_gastos, f.autorizado_at, f.registrado_por,
            f.revocado_at, f.tipo_revocacion, f.revocado_por
        FROM public.firmas_presidentes f
        WHERE f.club_code_activo = v_club.club_code
        ORDER BY f.autorizado_at DESC, f.id DESC
        LIMIT p_limite OFFSET p_offset
    ) h;
    RETURN jsonb_build_object('estado', 'OK', 'club_code', v_club.club_code,
        'limite', p_limite, 'offset', p_offset, 'historial', v_historial);
END;
$function$;
ALTER FUNCTION public.consultar_historial_firmas_seguro(TEXT, INTEGER, INTEGER) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.consultar_historial_firmas_seguro(TEXT, INTEGER, INTEGER)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.consultar_historial_firmas_seguro(TEXT, INTEGER, INTEGER) TO service_role;

-- Recuperación y limpieza de operaciones no vinculadas.
CREATE FUNCTION public.recuperar_subidas_firmas_huerfanas()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_total integer;
BEGIN
    UPDATE public.operaciones_firmas op
    SET estado = 'limpieza_pendiente', updated_at = clock_timestamp(),
        eliminado_at = NULL, ultimo_error = 'Operacion caducada u objeto reaparecido'
    WHERE NOT EXISTS (SELECT 1 FROM public.firmas_presidentes f WHERE f.id = op.id OR f.storage_path = op.storage_path)
      AND ((op.estado IN ('pendiente', 'subida') AND op.created_at <= clock_timestamp() - interval '24 hours')
        OR (op.estado = 'eliminada' AND EXISTS (SELECT 1 FROM storage.objects o
            WHERE o.bucket_id = 'firmas-presidentes' AND o.name = op.storage_path AND NOT o.is_delete_marker)));
    GET DIAGNOSTICS v_total = ROW_COUNT;
    RETURN v_total;
END;
$function$;

CREATE FUNCTION public.autorizar_limpieza_subida_firma(p_operacion_id UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_op public.operaciones_firmas%ROWTYPE; v_intento uuid;
BEGIN
    SELECT * INTO v_op FROM public.operaciones_firmas WHERE id = p_operacion_id FOR UPDATE;
    IF NOT FOUND OR v_op.estado NOT IN ('limpieza_pendiente', 'limpiando')
       OR EXISTS (SELECT 1 FROM public.firmas_presidentes f WHERE f.id = v_op.id OR f.storage_path = v_op.storage_path) THEN
        RETURN jsonb_build_object('estado', 'NO_AUTORIZADO');
    END IF;
    IF v_op.estado = 'limpiando' AND v_op.intento_iniciado_at > clock_timestamp() - interval '30 minutes' THEN
        RETURN jsonb_build_object('estado', 'OCUPADO');
    END IF;
    v_intento := gen_random_uuid();
    UPDATE public.operaciones_firmas SET estado = 'limpiando', intento_id = v_intento,
        intento_iniciado_at = clock_timestamp(), updated_at = clock_timestamp(),
        intentos = intentos + 1, ultimo_error = NULL WHERE id = v_op.id;
    RETURN jsonb_build_object('estado', 'OK', 'operacion_id', v_op.id,
        'intento_id', v_intento, 'storage_path', v_op.storage_path);
END;
$function$;

CREATE FUNCTION public.finalizar_limpieza_subida_firma(p_operacion_id UUID, p_intento_id UUID)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_op public.operaciones_firmas%ROWTYPE;
BEGIN
    SELECT * INTO v_op FROM public.operaciones_firmas WHERE id = p_operacion_id FOR UPDATE;
    IF NOT FOUND OR v_op.estado <> 'limpiando' OR p_intento_id IS NULL
       OR v_op.intento_id IS DISTINCT FROM p_intento_id
       OR EXISTS (SELECT 1 FROM public.firmas_presidentes f WHERE f.id = v_op.id OR f.storage_path = v_op.storage_path) THEN
        RETURN jsonb_build_object('estado', 'INTENTO_NO_VALIDO');
    END IF;
    IF EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'firmas-presidentes'
        AND o.name = v_op.storage_path AND NOT o.is_delete_marker) THEN
        UPDATE public.operaciones_firmas SET estado = 'limpieza_pendiente', intento_id = NULL,
            intento_iniciado_at = NULL, updated_at = clock_timestamp(),
            ultimo_error = 'Objeto todavia presente en Storage' WHERE id = v_op.id;
        RETURN jsonb_build_object('estado', 'PENDIENTE');
    END IF;
    UPDATE public.operaciones_firmas SET estado = 'eliminada', intento_id = NULL,
        intento_iniciado_at = NULL, eliminado_at = clock_timestamp(),
        updated_at = clock_timestamp(), ultimo_error = NULL WHERE id = v_op.id;
    RETURN jsonb_build_object('estado', 'OK');
END;
$function$;

ALTER FUNCTION public.recuperar_subidas_firmas_huerfanas() OWNER TO postgres;
ALTER FUNCTION public.autorizar_limpieza_subida_firma(UUID) OWNER TO postgres;
ALTER FUNCTION public.finalizar_limpieza_subida_firma(UUID, UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.recuperar_subidas_firmas_huerfanas(),
    public.autorizar_limpieza_subida_firma(UUID), public.finalizar_limpieza_subida_firma(UUID, UUID)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.recuperar_subidas_firmas_huerfanas(),
    public.autorizar_limpieza_subida_firma(UUID), public.finalizar_limpieza_subida_firma(UUID, UUID) TO service_role;


-- Auditoria de intentos de generacion; no equivale a entrega al usuario.
CREATE TABLE public.historial_uso_firmas (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    firma_id uuid NOT NULL REFERENCES public.firmas_presidentes(id) ON DELETE RESTRICT,
    club_code text NOT NULL,
    actor text NOT NULL,
    actor_storage_key text NOT NULL,
    tipo_documento text NOT NULL CHECK (tipo_documento = 'hoja_gastos'),
    formulario_id bigint NOT NULL,
    formulario_version timestamptz NOT NULL,
    datos_sha256 text NOT NULL CHECK (datos_sha256 ~ '^[0-9a-f]{64}$'),
    creado_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    finalizado_at timestamptz,
    estado text NOT NULL DEFAULT 'autorizado' CHECK (estado IN ('autorizado','generado','fallido','invalidado')),
    pdf_sha256 text,
    CHECK ((estado = 'autorizado' AND finalizado_at IS NULL AND pdf_sha256 IS NULL)
        OR (estado = 'generado' AND finalizado_at IS NOT NULL AND pdf_sha256 IS NOT NULL AND pdf_sha256 ~ '^[0-9a-f]{64}$')
        OR (estado IN ('fallido','invalidado') AND finalizado_at IS NOT NULL AND pdf_sha256 IS NULL))
);
ALTER TABLE public.historial_uso_firmas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.historial_uso_firmas FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.historial_uso_firmas FROM PUBLIC, anon, authenticated, service_role;
CREATE INDEX historial_uso_firmas_club_idx ON public.historial_uso_firmas(club_code, creado_at DESC);

-- Solo backend de confianza. La ruta devuelta nunca se envia al navegador.
CREATE FUNCTION public.comprobar_uso_firma_hoja(p_actor text, p_formulario_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE a public.users%ROWTYPE; c public.clubs%ROWTYPE; f public.formularios%ROWTYPE; u public.users%ROWTYPE; sig public.firmas_presidentes%ROWTYPE; datos jsonb; huella text;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    SELECT * INTO a FROM public.users WHERE username = p_actor;
    IF NOT FOUND OR a.role <> 'lider' OR NOT a.active OR a.left_at IS NOT NULL OR upper(a.club_code) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO c FROM public.clubs WHERE club_code = a.club_code FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Club no encontrado' USING ERRCODE = '42501'; END IF;
    SELECT * INTO a FROM public.users WHERE username = p_actor AND club_code = c.club_code FOR SHARE;
    IF NOT FOUND OR a.role <> 'lider' OR NOT a.active OR a.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Actor no autorizado' USING ERRCODE = '42501';
    END IF;
    SELECT * INTO f FROM public.formularios WHERE id = p_formulario_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Formulario no autorizado' USING ERRCODE = '42501'; END IF;
    SELECT * INTO u FROM public.users WHERE username = f.username AND club_code = c.club_code FOR SHARE;
    IF NOT FOUND OR u.role <> 'voluntario' THEN RAISE EXCEPTION 'Formulario no autorizado' USING ERRCODE = '42501'; END IF;
    IF NOT f.completado OR f.updated_at IS NULL OR EXISTS (SELECT 1 FROM public.historial_correcciones h WHERE h.formulario_id = f.id AND h.estado <> 'revisada') THEN
        RETURN jsonb_build_object('estado','MANUAL');
    END IF;
    SELECT * INTO sig FROM public.firmas_presidentes WHERE club_code_activo = c.club_code AND revocado_at IS NULL
        AND autoriza_hojas_gastos AND president_name = c.nom_presidente AND president_dni = c.dni_presidente FOR SHARE;
    IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM storage.objects o WHERE o.bucket_id = 'firmas-presidentes' AND o.name = sig.storage_path AND NOT o.is_delete_marker AND o.archived_at IS NULL) THEN
        RETURN jsonb_build_object('estado','MANUAL');
    END IF;
    -- Una sola consulta para la captura de las listas; no incluir rutas de tickets.
    SELECT jsonb_build_object(
        'formulario', jsonb_build_object('id', f.id, 'username', f.username,
            'year', f.year, 'month', f.month, 'asistencia', f.asistencia,
            'semanas', f.semanas, 'residence_address', f.residence_address,
            'residence_km', f.residence_km, 'importe_semanal_aplicado', f.importe_semanal_aplicado,
            'completado', f.completado),
        'usuario', jsonb_build_object('username', u.username, 'full_name', u.full_name,
            'dni', u.dni, 'email', u.email, 'address', u.address, 'km', u.km,
            'club_code', u.club_code),
        'club', jsonb_build_object('club_code', c.club_code, 'club_name', c.club_name,
            'nom_presidente', c.nom_presidente, 'dni_presidente', c.dni_presidente),
        'desplazamientos', COALESCE((SELECT jsonb_agg(jsonb_build_object(
            'fecha', d.fecha, 'localidad', d.localidad, 'lugar', d.lugar, 'km', d.km) ORDER BY d.id)
            FROM public.desplazamientos d WHERE d.formulario_id=f.id), '[]'::jsonb),
        'gastos_transporte', COALESCE((SELECT jsonb_agg(jsonb_build_object(
            'fecha', g.fecha, 'concepto', g.concepto, 'importe', g.importe) ORDER BY g.id)
            FROM public.gastos_transporte g WHERE g.formulario_id=f.id), '[]'::jsonb),
        'gastos_dietas', COALESCE((SELECT jsonb_agg(jsonb_build_object(
            'fecha', g.fecha, 'concepto', g.concepto, 'importe', g.importe) ORDER BY g.id)
            FROM public.gastos_dietas g WHERE g.formulario_id=f.id), '[]'::jsonb),
        'correcciones', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', h.id, 'estado', h.estado) ORDER BY h.id)
            FROM public.historial_correcciones h WHERE h.formulario_id=f.id), '[]'::jsonb)
    ) INTO datos;
    huella := pg_catalog.encode(extensions.digest(pg_catalog.convert_to(datos::text, 'UTF8'), 'sha256'), 'hex');
    RETURN jsonb_build_object('estado','OK','firma_id',sig.id,'storage_path',sig.storage_path,
        'club_code',c.club_code,'actor_storage_key',a.storage_key,'version',f.updated_at,
        'datos',datos,'datos_sha256',huella);
END;
$function$;
CREATE FUNCTION public.autorizar_uso_firma_hoja_seguro(p_actor text,p_formulario_id bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE r jsonb; v_id uuid;
BEGIN
    r := public.comprobar_uso_firma_hoja(p_actor,p_formulario_id);
    IF r->>'estado' <> 'OK' THEN RETURN r; END IF;
    INSERT INTO public.historial_uso_firmas(firma_id,club_code,actor,actor_storage_key,tipo_documento,formulario_id,formulario_version,datos_sha256)
    VALUES ((r->>'firma_id')::uuid,r->>'club_code',p_actor,r->>'actor_storage_key','hoja_gastos',p_formulario_id,(r->>'version')::timestamptz,r->>'datos_sha256') RETURNING id INTO v_id;
    RETURN r || jsonb_build_object('uso_id',v_id);
END;
$function$;
CREATE FUNCTION public.finalizar_uso_firma_hoja_seguro(p_actor text,p_uso_id uuid,p_pdf_sha256 text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE h public.historial_uso_firmas%ROWTYPE; r jsonb;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    SELECT * INTO h FROM public.historial_uso_firmas WHERE id = p_uso_id AND actor = p_actor FOR UPDATE;
    IF NOT FOUND OR h.estado <> 'autorizado' THEN RETURN jsonb_build_object('estado','INTENTO_NO_VALIDO'); END IF;
    IF p_pdf_sha256 IS NULL THEN
        UPDATE public.historial_uso_firmas SET estado='fallido',finalizado_at=clock_timestamp() WHERE id=h.id;
        RETURN jsonb_build_object('estado','FALLIDO');
    END IF;
    IF p_pdf_sha256 !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Hash no valido' USING ERRCODE='22023'; END IF;
    BEGIN
        r := public.comprobar_uso_firma_hoja(p_actor,h.formulario_id);
    EXCEPTION WHEN insufficient_privilege THEN r := jsonb_build_object('estado','MANUAL');
    END;
    IF h.creado_at <= clock_timestamp()-interval '10 minutes' OR r->>'estado' IS DISTINCT FROM 'OK'
        OR r->>'club_code' IS DISTINCT FROM h.club_code OR r->>'actor_storage_key' IS DISTINCT FROM h.actor_storage_key
        OR r->>'datos_sha256' IS DISTINCT FROM h.datos_sha256
        OR (r->>'firma_id')::uuid IS DISTINCT FROM h.firma_id OR (r->>'version')::timestamptz IS DISTINCT FROM h.formulario_version THEN
        UPDATE public.historial_uso_firmas SET estado='invalidado',finalizado_at=clock_timestamp() WHERE id=h.id;
        RETURN jsonb_build_object('estado','INVALIDADO');
    END IF;
    UPDATE public.historial_uso_firmas SET estado='generado',finalizado_at=clock_timestamp(),pdf_sha256=p_pdf_sha256 WHERE id=h.id;
    RETURN jsonb_build_object('estado','OK');
END;
$function$;
ALTER FUNCTION public.comprobar_uso_firma_hoja(text,bigint) OWNER TO postgres;
ALTER FUNCTION public.autorizar_uso_firma_hoja_seguro(text,bigint) OWNER TO postgres;
ALTER FUNCTION public.finalizar_uso_firma_hoja_seguro(text,uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.comprobar_uso_firma_hoja(text,bigint),public.autorizar_uso_firma_hoja_seguro(text,bigint),public.finalizar_uso_firma_hoja_seguro(text,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.autorizar_uso_firma_hoja_seguro(text,bigint),public.finalizar_uso_firma_hoja_seguro(text,uuid,text) TO service_role;

-- Recuperar autorizaciones de generacion abandonadas.
CREATE INDEX historial_uso_firmas_pendientes_idx
    ON public.historial_uso_firmas(creado_at) WHERE estado = 'autorizado';

CREATE FUNCTION public.recuperar_usos_firmas_caducados()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_total integer;
BEGIN
    UPDATE public.historial_uso_firmas
    SET estado = 'invalidado', finalizado_at = clock_timestamp()
    WHERE estado = 'autorizado'
      AND creado_at <= clock_timestamp() - interval '10 minutes';
    GET DIAGNOSTICS v_total = ROW_COUNT;
    RETURN v_total;
END;
$function$;
ALTER FUNCTION public.recuperar_usos_firmas_caducados() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.recuperar_usos_firmas_caducados()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.recuperar_usos_firmas_caducados() TO service_role;

-- Descubrimiento de trabajos de limpieza exclusivamente por el backend.
CREATE FUNCTION public.listar_limpieza_firmas_pendiente(p_limite integer DEFAULT 100)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
BEGIN
    IF p_limite IS NULL OR p_limite NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Limite no valido' USING ERRCODE='22023';
    END IF;
    RETURN jsonb_build_object(
        'firmas', COALESCE((SELECT jsonb_agg(x.firma_id ORDER BY x.creado_at, x.firma_id)
            FROM (SELECT q.firma_id, q.creado_at FROM public.cola_eliminacion_firmas q
                WHERE q.eliminado_at IS NULL AND (q.intento_id IS NULL OR q.intento_iniciado_at <= clock_timestamp()-interval '30 minutes')
                ORDER BY q.creado_at, q.firma_id LIMIT p_limite) x), '[]'::jsonb),
        'subidas', COALESCE((SELECT jsonb_agg(x.id ORDER BY x.updated_at, x.id)
            FROM (SELECT o.id, o.updated_at FROM public.operaciones_firmas o
                WHERE o.estado='limpieza_pendiente' OR (o.estado='limpiando' AND o.intento_iniciado_at <= clock_timestamp()-interval '30 minutes')
                ORDER BY o.updated_at, o.id LIMIT p_limite) x), '[]'::jsonb));
END;
$function$;
ALTER FUNCTION public.listar_limpieza_firmas_pendiente(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.listar_limpieza_firmas_pendiente(integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.listar_limpieza_firmas_pendiente(integer) TO service_role;

ALTER FUNCTION public.revocar_firma_por_cambio_presidente() OWNER TO postgres;
ALTER FUNCTION public.encolar_limpieza_firma_revocada() OWNER TO postgres;
ALTER FUNCTION public.desvincular_firmas_club_eliminado() OWNER TO postgres;
ALTER FUNCTION public.autorizar_limpieza_firma(uuid) OWNER TO postgres;
ALTER FUNCTION public.finalizar_limpieza_firma(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.recuperar_firmas_reaparecidas() OWNER TO postgres;
-- Mantener contrato y permisos de la RPC existente de eliminacion de clubes.
CREATE OR REPLACE FUNCTION public.eliminar_club_seguro(p_club_code text, p_storage_origin text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_club public.clubs%ROWTYPE;
    v_prefijo text;
    v_storage_path text;
    v_resultado jsonb;
    v_cleanup_pending boolean := false;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    IF p_club_code IS NULL
       OR p_club_code !~ '^[a-zA-Z0-9_-]{1,50}$'
       OR p_club_code !~ '[a-zA-Z0-9]'
    THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_NO_VALIDO'
        );
    END IF;

    IF upper(p_club_code) = 'SUPERADMIN' THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_RESERVADO'
        );
    END IF;

    IF p_storage_origin IS NULL
       OR p_storage_origin !~ '^https://[a-z0-9-]+\.supabase\.co$'
    THEN
        RETURN jsonb_build_object(
            'estado', 'URL_NO_VALIDA'
        );
    END IF;

    SELECT *
    INTO v_club
    FROM public.clubs
    WHERE club_code = p_club_code
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN jsonb_build_object(
            'estado', 'CLUB_NO_ENCONTRADO'
        );
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE club_code = p_club_code
    ) THEN
        RETURN jsonb_build_object(
            'estado', 'USUARIOS_ASOCIADOS'
        );
    END IF;

    BEGIN
        IF v_club.shield_url IS NOT NULL THEN

            v_prefijo := p_storage_origin ||
                '/storage/v1/object/public/club-assets/';

            IF left(
                v_club.shield_url,
                length(v_prefijo)
            ) <> v_prefijo THEN
                RETURN jsonb_build_object(
                    'estado', 'ESCUDO_NO_VALIDO'
                );
            END IF;

            v_storage_path := substring(
                v_club.shield_url
                FROM length(v_prefijo) + 1
            );

            v_resultado :=
                public.desvincular_escudo_seguro(
                    p_club_code,
                    v_club.shield_url,
                    v_storage_path,
                    p_storage_origin
                );

            IF v_resultado->>'estado'
                IS DISTINCT FROM 'OK'
            THEN
                RAISE EXCEPTION
                    'DESVINCULACION_ESCUDO_NO_COMPLETADA'
                    USING ERRCODE = 'PZ001';
            END IF;

            v_cleanup_pending := true;

        END IF;

        DELETE FROM public.clubs
        WHERE club_code = p_club_code;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'ELIMINACION_CLUB_NO_COMPLETADA';
        END IF;

    EXCEPTION
        WHEN SQLSTATE 'PZ001' THEN
            RETURN jsonb_build_object(
                'estado', 'ESCUDO_NO_VALIDO'
            );

        WHEN foreign_key_violation THEN
            RETURN jsonb_build_object(
                'estado', 'REFERENCIAS_ASOCIADAS'
            );
    END;

    -- Los triggers de DELETE ya han revocado y desvinculado las firmas.
    v_cleanup_pending := v_cleanup_pending OR EXISTS (
        SELECT 1 FROM public.cola_eliminacion_firmas q
        JOIN public.firmas_presidentes s ON s.id = q.firma_id
        WHERE s.club_code = p_club_code AND q.eliminado_at IS NULL
    ) OR EXISTS (
        SELECT 1 FROM public.operaciones_firmas o
        WHERE o.club_code = p_club_code
          AND o.estado IN ('limpieza_pendiente', 'limpiando')
    );

    RETURN jsonb_build_object(
        'estado', 'OK',
        'club_code', p_club_code,
        'cleanup_pending', v_cleanup_pending
    );
END;
$function$
;

COMMIT;
