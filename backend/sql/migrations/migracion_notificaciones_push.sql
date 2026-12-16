-- Fase 2. Endurecer las RPC y los permisos sin modificar los datos existentes.
-- Ejecutar despues de la fase 1 y las migraciones de usuarios de GestDeVol 2.0.
-- Primero en pruebas y en una copia de produccion, nunca directamente en real.
-- Revision 2: una sola sentencia atomica; no crea tablas temporales.
DO $migracion_push_r2$
DECLARE
    v_antes record;
BEGIN
    PERFORM pg_catalog.set_config('lock_timeout','10s',true);


BEGIN
    IF current_user <> 'postgres' OR pg_catalog.to_regclass('public.users') IS NULL
       OR pg_catalog.to_regclass('public.formularios') IS NULL
       OR pg_catalog.to_regclass('public.push_subscriptions') IS NULL
       OR pg_catalog.to_regclass('public.push_reminder_log') IS NULL
       OR pg_catalog.to_regclass('public.push_transfer_challenges') IS NULL THEN
        RAISE EXCEPTION 'Falta la estructura compatible de fase 1';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public'
        AND table_name='users' AND column_name='left_at')
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public'
        AND table_name='users' AND column_name='active') THEN
        RAISE EXCEPTION 'Faltan migraciones de usuarios';
    END IF;
END;

LOCK TABLE public.users IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.push_subscriptions, public.push_reminder_log, public.push_transfer_challenges IN SHARE ROW EXCLUSIVE MODE;

BEGIN
    IF (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
        AND table_name IN ('push_subscriptions','push_reminder_log')
        AND column_name='id' AND data_type='bigint' AND identity_generation='ALWAYS') <> 2
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint c
          JOIN pg_catalog.pg_attribute fk_origen_att ON fk_origen_att.attrelid=c.conrelid AND fk_origen_att.attname='username'
          JOIN pg_catalog.pg_attribute fk_destino_att ON fk_destino_att.attrelid=c.confrelid AND fk_destino_att.attname='username'
          WHERE c.conrelid='public.push_subscriptions'::regclass
          AND c.confrelid='public.users'::regclass AND c.contype='f'
          AND c.conkey=ARRAY[fk_origen_att.attnum]::smallint[] AND c.confkey=ARRAY[fk_destino_att.attnum]::smallint[]
          AND c.convalidated AND c.confupdtype='c' AND c.confdeltype='c') THEN
        RAISE EXCEPTION 'Fase 1 no validada: identidad o integridad incompatible';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_policies WHERE schemaname='public'
        AND tablename IN ('push_subscriptions','push_reminder_log','push_transfer_challenges')) THEN
        RAISE EXCEPTION 'Politicas Push inesperadas; revisar sin sustituir';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgrelid='public.push_subscriptions'::regclass
        AND NOT tgisinternal AND tgname<>'trigger_proteger_propietario_push') THEN
        RAISE EXCEPTION 'Trigger Push inesperado; revisar';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname IN ('claim_push_reminder','registrar_suscripcion_push',
            'proteger_propietario_push','push_endpoint_permitido','listar_voluntarios_push_pendientes','sincronizar_push_usuario')
        AND pg_catalog.pg_get_userbyid(p.proowner)<>'postgres') THEN
        RAISE EXCEPTION 'Propietario de RPC Push inesperado';
    END IF;
END;

-- Huella privada de TODAS las columnas, sin exponer claves ni endpoints.
-- Se compara justo antes del COMMIT; un cambio implica rollback completo.
-- Captura local; no depende de tablas temporales.
SELECT
 (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(s) ORDER BY s.id)::text,'[]')) FROM public.push_subscriptions s) AS subs,
 (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id)::text,'[]')) FROM public.push_reminder_log l) AS logs,
 (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(c) ORDER BY c.id)::text,'[]')) FROM public.push_transfer_challenges c) AS challenges
 INTO v_antes;

CREATE OR REPLACE FUNCTION public.push_endpoint_permitido(p_endpoint text)
RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT
SET search_path = ''
AS $fn$
    SELECT pg_catalog.length(p_endpoint) <= 2048
       AND p_endpoint ~ '^https://(fcm[.]googleapis[.]com|android[.]googleapis[.]com|updates[.]push[.]services[.]mozilla[.]com|push[.]services[.]mozilla[.]com|([a-z0-9-]+[.])*push[.]apple[.]com|([a-z0-9-]+[.])*notify[.]windows[.]com)/[^[:space:]#]+$'
       AND p_endpoint !~ '[[:cntrl:]]'
       AND pg_catalog.strpos(p_endpoint, pg_catalog.chr(92)) = 0;
$fn$;

-- Si una suscripcion historica no cumple el formato, NO eliminarla ni
-- normalizarla: abortar y revisar unicamente un resumen de incompatibilidades.
DECLARE n integer;
BEGIN
    SELECT count(*) INTO n FROM public.push_subscriptions s
      WHERE public.push_endpoint_permitido(s.endpoint) IS DISTINCT FROM true
      OR s.p256dh !~ '^[A-Za-z0-9_-]{80,120}$'
      OR s.auth !~ '^[A-Za-z0-9_-]{16,40}$'
      OR (s.revoke_token_hash IS NOT NULL AND s.revoke_token_hash !~ '^[a-f0-9]{64}$');
    IF n>0 THEN RAISE EXCEPTION 'Hay % suscripciones historicas incompatibles; conservadas sin cambios', n; END IF;
END;

-- Mantener la proteccion de propietario y credenciales de produccion.
CREATE OR REPLACE FUNCTION public.proteger_propietario_push()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path=''
AS $fn$
BEGIN
    IF OLD.username IS DISTINCT FROM NEW.username OR OLD.club_code IS DISTINCT FROM NEW.club_code
       OR OLD.endpoint IS DISTINCT FROM NEW.endpoint THEN
        RAISE EXCEPTION 'No se permite cambiar el propietario o destino de una suscripcion push';
    END IF;
    IF OLD.revoke_token_hash IS NOT NULL AND (
        OLD.p256dh IS DISTINCT FROM NEW.p256dh OR OLD.auth IS DISTINCT FROM NEW.auth
        OR OLD.revoke_token_hash IS DISTINCT FROM NEW.revoke_token_hash) THEN
        RAISE EXCEPTION 'No se permite modificar credenciales de una suscripcion protegida';
    END IF;
    RETURN NEW;
END;
$fn$;
DROP TRIGGER IF EXISTS trigger_proteger_propietario_push ON public.push_subscriptions;
CREATE TRIGGER trigger_proteger_propietario_push BEFORE UPDATE ON public.push_subscriptions
FOR EACH ROW EXECUTE FUNCTION public.proteger_propietario_push();

CREATE OR REPLACE FUNCTION public.registrar_suscripcion_push(
    p_username text, p_club_code text, p_endpoint text, p_p256dh text,
    p_auth text, p_revoke_token_hash text, p_existing_token_hash text DEFAULT NULL
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE n integer;
BEGIN
    IF p_username IS NULL OR p_club_code IS NULL OR
       public.push_endpoint_permitido(p_endpoint) IS DISTINCT FROM true OR
       p_p256dh IS NULL OR p_p256dh !~ '^[A-Za-z0-9_-]{80,120}$' OR
       p_auth IS NULL OR p_auth !~ '^[A-Za-z0-9_-]{16,40}$' OR
       p_revoke_token_hash IS NULL OR p_revoke_token_hash !~ '^[a-f0-9]{64}$' OR
       (p_existing_token_hash IS NOT NULL AND p_existing_token_hash !~ '^[a-f0-9]{64}$') THEN
        RETURN false;
    END IF;
    -- El bloqueo estabiliza la cuenta hasta terminar la transaccion.
    PERFORM 1 FROM public.users u
    WHERE u.username = p_username AND u.club_code = p_club_code
      AND u.role = 'voluntario' AND u.active IS TRUE AND u.left_at IS NULL
      AND pg_catalog.upper(u.club_code) <> 'SUPERADMIN'
    FOR SHARE;
    IF NOT FOUND THEN RETURN false; END IF;
    -- El indice unico impide apropiaciones concurrentes. Si la fila existe,
    -- solo el mismo usuario/club con las claves antiguas o el hash vigente
    -- puede actualizarla. Nunca se cambia su propietario.
    INSERT INTO public.push_subscriptions AS s
        (username,club_code,endpoint,p256dh,auth,revoke_token_hash)
    VALUES (p_username,p_club_code,p_endpoint,p_p256dh,p_auth,p_revoke_token_hash)
    ON CONFLICT (endpoint) DO UPDATE
    SET revoke_token_hash = EXCLUDED.revoke_token_hash,
        updated_at = pg_catalog.clock_timestamp()
    WHERE s.username = EXCLUDED.username AND s.club_code = EXCLUDED.club_code
       AND s.p256dh = EXCLUDED.p256dh AND s.auth = EXCLUDED.auth
       AND (
           s.revoke_token_hash IS NULL
           OR (s.revoke_token_hash IS NOT NULL AND s.revoke_token_hash = p_existing_token_hash
               AND s.revoke_token_hash = EXCLUDED.revoke_token_hash)
       );
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n = 1;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.claim_push_reminder(
    p_username text,p_club_code text,p_year integer,p_month integer,p_reminder_day integer
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $fn$
DECLARE n integer;
BEGIN
    IF p_username IS NULL OR p_club_code IS NULL OR p_year IS NULL OR p_year NOT BETWEEN 2000 AND 2100
       OR p_month IS NULL OR p_month NOT BETWEEN 0 AND 11
       OR p_reminder_day IS NULL OR p_reminder_day NOT IN (25,28) THEN
        RETURN false;
    END IF;
    PERFORM 1 FROM public.users u
    WHERE u.username = p_username AND u.club_code = p_club_code
      AND u.role = 'voluntario' AND u.active IS TRUE AND u.left_at IS NULL
      AND pg_catalog.upper(u.club_code) <> 'SUPERADMIN'
    FOR SHARE;
    IF NOT FOUND THEN RETURN false; END IF;

    IF EXISTS (SELECT 1 FROM public.formularios f WHERE f.username = p_username
        AND f.year = p_year AND f.month = p_month AND f.completado IS TRUE)
       OR NOT EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.username = p_username
        AND s.club_code = p_club_code) THEN
        RETURN false;
    END IF;
    INSERT INTO public.push_reminder_log(username,club_code,year,month,reminder_day,status,claimed_at)
    VALUES (p_username,p_club_code,p_year,p_month,p_reminder_day,'pending',pg_catalog.clock_timestamp())
    ON CONFLICT (username,club_code,year,month,reminder_day) DO NOTHING;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n = 1;
END;
$fn$;

CREATE OR REPLACE FUNCTION public.listar_voluntarios_push_pendientes(
    p_year integer,p_month integer,p_after_username text,p_limite integer
) RETURNS TABLE(username text,club_code text)
LANGUAGE plpgsql SECURITY DEFINER STABLE
SET search_path = ''
AS $fn$
BEGIN
    IF p_year IS NULL OR p_year NOT BETWEEN 2000 AND 2100 OR
       p_month IS NULL OR p_month NOT BETWEEN 0 AND 11 OR
       p_limite IS NULL OR p_limite NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Periodo o paginacion no validos' USING ERRCODE = '22023';
    END IF;
    RETURN QUERY
        SELECT u.username::text, u.club_code::text
        FROM public.users u
        WHERE u.role = 'voluntario' AND u.active IS TRUE AND u.left_at IS NULL
          AND u.club_code IS NOT NULL AND pg_catalog.btrim(u.club_code) <> ''
          AND pg_catalog.upper(u.club_code) <> 'SUPERADMIN'
          AND (p_after_username IS NULL OR u.username COLLATE "C" > p_after_username COLLATE "C")
          AND NOT EXISTS (SELECT 1 FROM public.formularios f WHERE f.username = u.username
              AND f.year = p_year AND f.month = p_month AND f.completado IS TRUE)
        ORDER BY u.username COLLATE "C"
        LIMIT p_limite;
END;
$fn$;

-- BEFORE evita que el CASCADE de un cambio de username choque con el trigger
-- de propietario inmutable. Un nuevo nombre requiere volver a activar el
-- dispositivo. Esto solo afecta cambios futuros, no cuentas actuales.
CREATE OR REPLACE FUNCTION public.sincronizar_push_usuario()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $fn$
BEGIN
    IF TG_OP='DELETE' THEN
        DELETE FROM public.push_transfer_challenges c WHERE c.new_username=OLD.username
           OR c.endpoint IN (SELECT s.endpoint FROM public.push_subscriptions s WHERE s.username=OLD.username);
        DELETE FROM public.push_subscriptions WHERE username=OLD.username;
        DELETE FROM public.push_reminder_log WHERE username=OLD.username;
        RETURN OLD;
    END IF;
    IF OLD.username IS DISTINCT FROM NEW.username OR OLD.club_code IS DISTINCT FROM NEW.club_code
       OR OLD.role IS DISTINCT FROM NEW.role OR OLD.active IS DISTINCT FROM NEW.active
       OR OLD.left_at IS DISTINCT FROM NEW.left_at THEN
        DELETE FROM public.push_transfer_challenges c WHERE c.new_username=OLD.username
           OR c.endpoint IN (SELECT s.endpoint FROM public.push_subscriptions s WHERE s.username=OLD.username);
        DELETE FROM public.push_subscriptions WHERE username=OLD.username;
    END IF;
    IF OLD.username IS DISTINCT FROM NEW.username THEN
        UPDATE public.push_reminder_log SET username=NEW.username WHERE username=OLD.username;
    END IF;
    RETURN NEW;
END;
$fn$;
DROP TRIGGER IF EXISTS trg_sincronizar_push_usuario ON public.users;
CREATE TRIGGER trg_sincronizar_push_usuario
BEFORE UPDATE OF username,club_code,role,active,left_at OR DELETE ON public.users
FOR EACH ROW EXECUTE FUNCTION public.sincronizar_push_usuario();

ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.push_reminder_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.push_transfer_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.push_subscriptions,public.push_reminder_log,public.push_transfer_challenges
    FROM PUBLIC,anon,authenticated,service_role;
-- Revocar tambien permisos de columna si los hubiera.
DECLARE t text; cols text;
BEGIN
    FOREACH t IN ARRAY ARRAY['push_subscriptions','push_reminder_log','push_transfer_challenges'] LOOP
        SELECT pg_catalog.string_agg(pg_catalog.quote_ident(column_name),',') INTO cols
        FROM information_schema.columns WHERE table_schema='public' AND table_name=t;
        EXECUTE pg_catalog.format('REVOKE ALL (%s) ON TABLE public.%I FROM PUBLIC,anon,authenticated,service_role',cols,t);
    END LOOP;
END;
GRANT SELECT, DELETE ON public.push_subscriptions TO service_role;
GRANT SELECT ON public.push_reminder_log TO service_role;
GRANT UPDATE (status, sent_at) ON public.push_reminder_log TO service_role;
-- Se conserva la tabla de desafios antigua y acceso exclusivo de backend.
GRANT SELECT, INSERT, UPDATE, DELETE ON public.push_transfer_challenges TO service_role;
DECLARE t text; seq regclass;
BEGIN
    FOREACH t IN ARRAY ARRAY['push_subscriptions','push_reminder_log'] LOOP
        seq := pg_catalog.pg_get_serial_sequence('public.'||t,'id')::regclass;
        IF seq IS NULL THEN RAISE EXCEPTION 'Falta secuencia: %',t; END IF;
        EXECUTE pg_catalog.format('REVOKE ALL ON SEQUENCE %s FROM PUBLIC,anon,authenticated,service_role',seq);
    END LOOP;
END;
REVOKE ALL ON FUNCTION public.push_endpoint_permitido(text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.registrar_suscripcion_push(text,text,text,text,text,text,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.claim_push_reminder(text,text,integer,integer,integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.listar_voluntarios_push_pendientes(integer,integer,text,integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.sincronizar_push_usuario() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.registrar_suscripcion_push(text,text,text,text,text,text,text) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_push_reminder(text,text,integer,integer,integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.listar_voluntarios_push_pendientes(integer,integer,text,integer) TO service_role;

REVOKE ALL ON FUNCTION public.proteger_propietario_push() FROM PUBLIC, anon, authenticated, service_role;

BEGIN
    IF v_antes.subs IS DISTINCT FROM (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(s) ORDER BY s.id)::text,'[]')) FROM public.push_subscriptions s)
       OR v_antes.logs IS DISTINCT FROM (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id)::text,'[]')) FROM public.push_reminder_log l)
       OR v_antes.challenges IS DISTINCT FROM (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(c) ORDER BY c.id)::text,'[]')) FROM public.push_transfer_challenges c) THEN
        RAISE EXCEPTION 'Datos Push modificados inesperadamente; rollback';
    END IF;
END;
RAISE NOTICE 'PASS: registros Push intactos; migracion completada';
END;
$migracion_push_r2$;
