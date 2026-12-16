-- Fase 1. Compatibilidad con el esquema REAL auditado. No borra filas ni
-- sustituye ids, claves, endpoints, hashes, fechas ni el log anterior.
-- En pruebas vacias reproduce la estructura de produccion.
-- En la futura copia de produccion: aplicar antes de la RPC de borrado seguro
-- que exige la FK simple username -> users.username. No ejecutar aun en real.
-- Revision 3: una sola sentencia atomica; no crea tablas temporales.
DO $migracion_push_r2$
DECLARE
    v_antes record;
BEGIN
    PERFORM pg_catalog.set_config('lock_timeout','10s',true);


DECLARE n integer;
BEGIN
    IF current_user <> 'postgres' OR pg_catalog.to_regclass('public.users') IS NULL THEN
        RAISE EXCEPTION 'Se requiere postgres y public.users';
    END IF;
    SELECT count(*) INTO n FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace s ON s.oid=c.relnamespace
    WHERE s.nspname='public' AND c.relname IN ('push_subscriptions','push_reminder_log','push_transfer_challenges');
    IF n NOT IN (0,3) THEN RAISE EXCEPTION 'Esquema Push parcial; revisar sin modificar'; END IF;
    IF n=3 AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace s ON s.oid=c.relnamespace
        WHERE s.nspname='public' AND c.relname IN ('push_subscriptions','push_reminder_log','push_transfer_challenges')
        AND (c.relkind <> 'r' OR pg_catalog.pg_get_userbyid(c.relowner)<>'postgres' OR c.relforcerowsecurity)
    ) THEN RAISE EXCEPTION 'Propietario/tipo/RLS incompatible'; END IF;
END;

CREATE TABLE IF NOT EXISTS public.push_subscriptions (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username text NOT NULL,
    club_code text NOT NULL,
    endpoint text NOT NULL UNIQUE,
    p256dh text NOT NULL,
    auth text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    revoke_token_hash text
);
CREATE TABLE IF NOT EXISTS public.push_reminder_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username text NOT NULL,
    club_code text NOT NULL,
    year integer NOT NULL,
    month integer NOT NULL,
    reminder_day integer NOT NULL CHECK (reminder_day IN (25,28)),
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','sent','failed','skipped','interrupted')),
    created_at timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz,
    claimed_at timestamptz,
    UNIQUE (username, club_code, year, month, reminder_day)
);
CREATE TABLE IF NOT EXISTS public.push_transfer_challenges (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    endpoint text NOT NULL,
    new_username text NOT NULL,
    new_club_code text NOT NULL,
    challenge_hash text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL,
    used_at timestamptz
);

LOCK TABLE public.users IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.push_subscriptions, public.push_reminder_log, public.push_transfer_challenges IN SHARE ROW EXCLUSIVE MODE;

-- Captura local; no depende de tablas temporales.
SELECT
 (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(s) ORDER BY s.id)::text,'[]')) FROM public.push_subscriptions s) AS subs,
 (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id)::text,'[]')) FROM public.push_reminder_log l) AS logs,
 (SELECT pg_catalog.md5(COALESCE(pg_catalog.jsonb_agg(pg_catalog.to_jsonb(c) ORDER BY c.id)::text,'[]')) FROM public.push_transfer_challenges c) AS challenges
 INTO v_antes;

-- Comprobar todos los campos usados y los tipos auditados. En particular,
-- una instalacion de la propuesta anterior con UUID se rechaza sin sobrescribir.
DECLARE r record; v_columna_actual record; n integer;
BEGIN
    FOR r IN SELECT * FROM (VALUES
      ('push_subscriptions','id','bigint','NO','YES'),
      ('push_subscriptions','username','text','NO','NO'),
      ('push_subscriptions','club_code','text','NO','NO'),
      ('push_subscriptions','endpoint','text','NO','NO'),
      ('push_subscriptions','p256dh','text','NO','NO'),
      ('push_subscriptions','auth','text','NO','NO'),
      ('push_subscriptions','created_at','timestamp with time zone','NO','NO'),
      ('push_subscriptions','updated_at','timestamp with time zone','NO','NO'),
      ('push_subscriptions','revoke_token_hash','text','YES','NO'),
      ('push_reminder_log','id','bigint','NO','YES'),
      ('push_reminder_log','username','text','NO','NO'),
      ('push_reminder_log','club_code','text','NO','NO'),
      ('push_reminder_log','year','integer','NO','NO'),
      ('push_reminder_log','month','integer','NO','NO'),
      ('push_reminder_log','reminder_day','integer','NO','NO'),
      ('push_reminder_log','status','text','NO','NO'),
      ('push_reminder_log','created_at','timestamp with time zone','NO','NO'),
      ('push_reminder_log','sent_at','timestamp with time zone','YES','NO'),
      ('push_reminder_log','claimed_at','timestamp with time zone','YES','NO'),
      ('push_transfer_challenges','id','uuid','NO','NO'),
      ('push_transfer_challenges','endpoint','text','NO','NO'),
      ('push_transfer_challenges','new_username','text','NO','NO'),
      ('push_transfer_challenges','new_club_code','text','NO','NO'),
      ('push_transfer_challenges','challenge_hash','text','NO','NO'),
      ('push_transfer_challenges','created_at','timestamp with time zone','NO','NO'),
      ('push_transfer_challenges','expires_at','timestamp with time zone','NO','NO'),
      ('push_transfer_challenges','used_at','timestamp with time zone','YES','NO')
    ) v(tab,col,typ,nul,ident) LOOP
        SELECT data_type,is_nullable,is_identity,identity_generation INTO v_columna_actual
        FROM information_schema.columns
        WHERE table_schema='public' AND table_name=r.tab AND column_name=r.col;
        IF NOT FOUND OR v_columna_actual.data_type IS DISTINCT FROM r.typ OR v_columna_actual.is_nullable IS DISTINCT FROM r.nul
           OR v_columna_actual.is_identity IS DISTINCT FROM r.ident
           OR (r.ident='YES' AND v_columna_actual.identity_generation IS DISTINCT FROM 'ALWAYS') THEN
            RAISE EXCEPTION 'Estructura Push incompatible: %.%',r.tab,r.col;
        END IF;
    END LOOP;
    IF (SELECT count(*) FROM pg_catalog.pg_constraint c
        WHERE c.conrelid IN ('public.push_subscriptions'::regclass,'public.push_reminder_log'::regclass,'public.push_transfer_challenges'::regclass)
        AND c.contype='p' AND pg_catalog.pg_get_constraintdef(c.oid)='PRIMARY KEY (id)')<>3 THEN
        RAISE EXCEPTION 'Clave primaria inesperada';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_policies WHERE schemaname='public'
        AND tablename IN ('push_subscriptions','push_reminder_log','push_transfer_challenges')) THEN
        RAISE EXCEPTION 'Politicas Push inesperadas; revisar sin sustituir';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint c
        WHERE c.conrelid='public.push_subscriptions'::regclass
          AND c.contype='u' AND pg_catalog.pg_get_constraintdef(c.oid)='UNIQUE (endpoint)' AND convalidated)
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint c
        WHERE c.conrelid='public.push_reminder_log'::regclass
          AND c.contype='u' AND pg_catalog.pg_get_constraintdef(c.oid)='UNIQUE (username, club_code, year, month, reminder_day)' AND convalidated) THEN
        RAISE EXCEPTION 'Faltan restricciones de deduplicacion esperadas';
    END IF;
    IF EXISTS (SELECT 1 FROM public.push_subscriptions s LEFT JOIN public.users u ON u.username=s.username
        WHERE u.username IS NULL OR s.club_code IS DISTINCT FROM u.club_code) THEN
        RAISE EXCEPTION 'Suscripciones huerfanas o de otro club; resolver sin borrar automaticamente';
    END IF;
    IF EXISTS (SELECT 1 FROM pg_catalog.pg_constraint c WHERE c.contype='f'
        AND c.conrelid='public.push_reminder_log'::regclass AND c.confrelid='public.users'::regclass) THEN
        RAISE EXCEPTION 'FK historica no prevista; revisar antes de continuar';
    END IF;
    SELECT count(*) INTO n FROM pg_catalog.pg_constraint c WHERE c.contype='f'
        AND c.conrelid='public.push_subscriptions'::regclass;
    IF n=0 THEN
        -- En esta fase no se cambia ningun dato; solo se valida la relacion.
        ALTER TABLE public.push_subscriptions ADD CONSTRAINT push_subscriptions_username_fkey
            FOREIGN KEY (username) REFERENCES public.users(username) ON UPDATE CASCADE ON DELETE CASCADE;
    ELSIF n<>1 OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint c
        JOIN pg_catalog.pg_attribute fk_origen_att ON fk_origen_att.attrelid=c.conrelid AND fk_origen_att.attname='username'
        JOIN pg_catalog.pg_attribute fk_destino_att ON fk_destino_att.attrelid=c.confrelid AND fk_destino_att.attname='username'
        WHERE c.contype='f' AND c.conrelid='public.push_subscriptions'::regclass
          AND c.confrelid='public.users'::regclass AND c.conkey=ARRAY[fk_origen_att.attnum]::smallint[]
          AND c.confkey=ARRAY[fk_destino_att.attnum]::smallint[] AND c.convalidated
          AND c.confupdtype='c' AND c.confdeltype='c'
    ) THEN RAISE EXCEPTION 'FK Push existente incompatible'; END IF;
END;

-- Permisos de la primera fase: no cortar las funciones antiguas invoker
-- mientras se prepara la copia. El endurecimiento final va en fase 2.
ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.push_reminder_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.push_transfer_challenges ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.push_subscriptions,public.push_reminder_log,public.push_transfer_challenges
    FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.push_subscriptions,public.push_reminder_log,public.push_transfer_challenges TO service_role;
-- Los ids son GENERATED ALWAYS. En esta fase se conserva el INSERT directo
-- del backend anterior. Los nombres de las secuencias pueden ser distintos.
DECLARE t text; seq regclass;
BEGIN
    FOREACH t IN ARRAY ARRAY['push_subscriptions','push_reminder_log'] LOOP
        seq := pg_catalog.pg_get_serial_sequence('public.'||t,'id')::regclass;
        IF seq IS NULL THEN RAISE EXCEPTION 'Falta secuencia: %',t; END IF;
        EXECUTE pg_catalog.format('REVOKE ALL ON SEQUENCE %s FROM PUBLIC,anon,authenticated,service_role',seq);
        EXECUTE pg_catalog.format('GRANT USAGE, SELECT ON SEQUENCE %s TO service_role',seq);
    END LOOP;
END;
CREATE INDEX IF NOT EXISTS push_subscriptions_usuario_club_idx ON public.push_subscriptions(username,club_code);
CREATE INDEX IF NOT EXISTS push_reminder_log_pending_idx ON public.push_reminder_log(claimed_at) WHERE status='pending';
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
