-- GestDeVol 2.0: precondiciones e integridad para eliminacion segura.
-- Ejecutar antes de migracion_rpc_eliminacion_usuarios.sql.
-- No corrige ni elimina datos existentes; cualquier inconsistencia aborta.
BEGIN;

DO $preflight$
DECLARE
    v_name text;
    v_rel oid;
    v_owner text;
    v_rls boolean;
    v_bad bigint;
    v_users_att smallint;
    v_forms_att smallint;
    v_users_type oid;
    v_forms_type oid;
    v_users_typmod integer;
    v_forms_typmod integer;
    v_users_collation oid;
    v_forms_collation oid;
    v_fk_count integer;
    v_fk_ok boolean;
    v_child_count integer;
    v_form_child_fk_count integer;
    v_origin text;
    v_delete_def text;
    v_expire_def text;
    v_normalizer oid;
BEGIN
    FOREACH v_name IN ARRAY ARRAY[
        'clubs', 'users', 'formularios', 'desplazamientos',
        'gastos_transporte', 'gastos_dietas',
        'historial_correcciones', 'cola_eliminacion_justificantes'
    ]
    LOOP
        v_rel := pg_catalog.to_regclass('public.' || v_name);
        IF v_rel IS NULL THEN
            RAISE EXCEPTION 'Falta public.%', v_name;
        END IF;
        SELECT pg_catalog.pg_get_userbyid(c.relowner), c.relrowsecurity
          INTO v_owner, v_rls
        FROM pg_catalog.pg_class c
        WHERE c.oid = v_rel;
        IF v_owner <> 'postgres' OR NOT v_rls THEN
            RAISE EXCEPTION
                'Propietario/RLS inesperado en public.%: owner %, RLS %',
                v_name, v_owner, v_rls;
        END IF;
    END LOOP;

    v_normalizer := pg_catalog.to_regprocedure(
        'public.normalizar_ruta_storage(text)'
    );
    IF v_normalizer IS NULL
       OR pg_catalog.pg_get_userbyid((
           SELECT p.proowner FROM pg_catalog.pg_proc p WHERE p.oid = v_normalizer
       )) <> 'postgres'
       OR EXISTS (
           SELECT 1
           FROM pg_catalog.pg_proc p
           WHERE p.oid = v_normalizer
             AND (p.provolatile <> 'i'
                  OR NOT COALESCE(
                      p.proconfig @> ARRAY['search_path=""']::text[], false
                  ))
       )
       OR public.normalizar_ruta_storage('usuario-test') <> 'usuario_test'
       OR public.normalizar_ruta_storage('usuario_test') <> 'usuario_test'
       OR public.normalizar_ruta_storage('Usuario-Test') <> 'usuario_test'
       OR public.normalizar_ruta_storage('usuário.test') <> 'usuario_test'
    THEN
        RAISE EXCEPTION
            'El normalizador instalado no coincide con la semantica revisada';
    END IF;

    SELECT a.attnum, a.atttypid, a.atttypmod, a.attcollation
      INTO v_users_att, v_users_type, v_users_typmod, v_users_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;

    SELECT a.attnum, a.atttypid, a.atttypmod, a.attcollation
      INTO v_forms_att, v_forms_type, v_forms_typmod, v_forms_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.formularios'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;

    IF v_users_type <> 'text'::regtype OR v_forms_type <> 'text'::regtype THEN
        RAISE EXCEPTION 'users.username y formularios.username deben ser text';
    END IF;
    IF v_users_typmod <> v_forms_typmod
       OR v_users_collation <> v_forms_collation THEN
        RAISE EXCEPTION
            'Typmod o collation incompatible entre users.username y formularios.username';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_index i
        WHERE i.indrelid = 'public.users'::regclass
          AND i.indisunique AND i.indisvalid AND i.indisready
          AND i.indpred IS NULL AND i.indexprs IS NULL
          AND i.indnkeyatts = 1 AND i.indkey[0] = v_users_att
    ) THEN
        RAISE EXCEPTION 'Falta indice unico valido sobre users.username';
    END IF;

    -- El indice UNIQUE(username, year, month) instalado ya soporta la FK.
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_index i
        WHERE i.indrelid = 'public.formularios'::regclass
          AND i.indisvalid AND i.indisready
          AND i.indpred IS NULL AND i.indexprs IS NULL
          AND i.indnkeyatts >= 1 AND i.indkey[0] = v_forms_att
    ) THEN
        RAISE EXCEPTION
            'Falta indice valido de formularios con username como primera columna';
    END IF;

    SELECT count(*) INTO v_bad
    FROM public.formularios f
    LEFT JOIN public.users u ON u.username = f.username
    WHERE f.username IS NULL OR u.username IS NULL;
    IF v_bad <> 0 THEN
        RAISE EXCEPTION 'Hay % formularios con username nulo o huerfano', v_bad;
    END IF;

    FOREACH v_name IN ARRAY ARRAY[
        'desplazamientos', 'gastos_transporte',
        'gastos_dietas', 'historial_correcciones'
    ]
    LOOP
        EXECUTE pg_catalog.format(
            'SELECT count(*) FROM public.%I c
             LEFT JOIN public.formularios f ON f.id = c.formulario_id
             WHERE c.formulario_id IS NULL OR f.id IS NULL',
            v_name
        ) INTO v_bad;
        IF v_bad <> 0 THEN
            RAISE EXCEPTION
                'public.% tiene % referencias formulario_id nulas/huerfanas',
                v_name, v_bad;
        END IF;

        SELECT count(*),
               COALESCE(bool_and(c.confdeltype = 'c'), false)
          INTO v_child_count, v_fk_ok
        FROM pg_catalog.pg_constraint c
        WHERE c.contype = 'f'
          AND c.conrelid = pg_catalog.to_regclass('public.' || v_name)
          AND c.confrelid = 'public.formularios'::regclass
          AND c.conkey = ARRAY[(
              SELECT a.attnum FROM pg_catalog.pg_attribute a
              WHERE a.attrelid = c.conrelid
                AND a.attname = 'formulario_id'
                AND a.attnum > 0 AND NOT a.attisdropped
          )]::smallint[]
          AND c.confkey = ARRAY[(
              SELECT a.attnum FROM pg_catalog.pg_attribute a
              WHERE a.attrelid = c.confrelid
                AND a.attname = 'id'
                AND a.attnum > 0 AND NOT a.attisdropped
          )]::smallint[];
        IF v_child_count <> 1 OR NOT v_fk_ok THEN
            RAISE EXCEPTION
                'Se esperaba una FK ON DELETE CASCADE desde public.% a formularios',
                v_name;
        END IF;
    END LOOP;

    SELECT count(*) INTO v_form_child_fk_count
    FROM pg_catalog.pg_constraint c
    WHERE c.contype = 'f'
      AND c.confrelid = 'public.formularios'::regclass;
    IF v_form_child_fk_count <> 4 THEN
        RAISE EXCEPTION
            'Se esperaban exactamente las cuatro FKs entrantes revisadas a formularios; hay %',
            v_form_child_fk_count;
    END IF;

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
        RAISE EXCEPTION
            'Existe una FK entrante no revisada hacia users';
    END IF;

    SELECT count(*) INTO v_bad
    FROM (
        SELECT lower(u.username) AS k
        FROM public.users u GROUP BY lower(u.username) HAVING count(*) > 1
    ) d;
    IF v_bad <> 0 THEN
        RAISE EXCEPTION 'Hay usernames existentes equivalentes por mayusculas';
    END IF;

    SELECT count(*) INTO v_bad
    FROM (
        SELECT public.normalizar_ruta_storage(u.club_code) AS club_key,
               public.normalizar_ruta_storage(u.username) AS user_key
        FROM public.users u
        GROUP BY 1, 2 HAVING count(*) > 1
    ) d;
    IF v_bad <> 0 THEN
        RAISE EXCEPTION 'Hay colisiones de rutas Storage entre usuarios actuales';
    END IF;

    SELECT count(*) INTO v_bad
    FROM public.users u
    WHERE u.username !~ '^[A-Za-z0-9_-]{1,100}$'
       OR public.normalizar_ruta_storage(u.username) = ''
       OR public.normalizar_ruta_storage(u.club_code) = '';
    IF v_bad <> 0 THEN
        RAISE EXCEPTION
            'Hay % users con username/club_code no normalizable o no valido',
            v_bad;
    END IF;

    SELECT count(*) INTO v_fk_count
    FROM pg_catalog.pg_constraint c
    WHERE c.contype = 'f'
      AND c.conrelid = 'public.formularios'::regclass
      AND c.confrelid = 'public.users'::regclass
      AND c.conkey = ARRAY[v_forms_att]::smallint[]
      AND c.confkey = ARRAY[v_users_att]::smallint[];
    SELECT COALESCE(bool_and(
               c.confdeltype = 'r' AND c.confupdtype = 'r' AND c.convalidated
           ), false)
      INTO v_fk_ok
    FROM pg_catalog.pg_constraint c
    WHERE c.contype = 'f'
      AND c.conrelid = 'public.formularios'::regclass
      AND c.confrelid = 'public.users'::regclass
      AND c.conkey = ARRAY[v_forms_att]::smallint[]
      AND c.confkey = ARRAY[v_users_att]::smallint[];
    IF v_fk_count > 1 OR (v_fk_count = 1 AND NOT v_fk_ok) THEN
        RAISE EXCEPTION
            'FK formularios.username existente incompatible; no se reemplaza';
    END IF;

    IF pg_catalog.to_regclass('public.usernames_retirados') IS NOT NULL
       OR pg_catalog.to_regclass('public.configuracion_storage_segura') IS NOT NULL
       OR EXISTS (
           SELECT 1 FROM pg_catalog.pg_trigger t
           WHERE t.tgrelid IN (
               'public.users'::regclass, 'public.formularios'::regclass
           )
             AND NOT t.tgisinternal
             AND t.tgname IN (
                 'trg_proteger_identidad_usuario',
                 'trg_registrar_username_retirado',
                 'trg_impedir_reasignacion_formulario'
             )
       ) THEN
        RAISE EXCEPTION
            'Ya existe parte de la migracion; requiere inspeccion manual';
    END IF;

    v_expire_def := pg_catalog.pg_get_functiondef(
        'public.registrar_caducidad_justificante(text,bigint,text,text)'::regprocedure
    );
    v_delete_def := pg_catalog.pg_get_functiondef(
        'public.eliminar_formulario_seguro(bigint)'::regprocedure
    );
    v_origin := (
        pg_catalog.regexp_match(
            v_expire_def,
            '(https://[A-Za-z0-9.-]+[.]supabase[.]co)'
        )
    )[1];
    IF v_origin IS NULL
       OR pg_catalog.strpos(
           v_delete_def, pg_catalog.replace(v_origin, '.', '[.]')
       ) = 0 THEN
        RAISE EXCEPTION
            'No se pudo verificar el origen existente compartido por RPC de Storage';
    END IF;
END;
$preflight$;

-- Rechazar referencias nulas antes de hacer obligatorias las tres columnas.
DO $formulario_id_not_null$
DECLARE
    v_table text;
    v_null_count bigint;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'desplazamientos', 'gastos_transporte', 'gastos_dietas'
    ]
    LOOP
        EXECUTE pg_catalog.format(
            'SELECT count(*) FROM public.%I WHERE formulario_id IS NULL',
            v_table
        ) INTO v_null_count;
        IF v_null_count <> 0 THEN
            RAISE EXCEPTION
                'public.% tiene % filas sin formulario_id; no se cambia el esquema',
                v_table, v_null_count;
        END IF;
    END LOOP;

    ALTER TABLE public.desplazamientos
        ALTER COLUMN formulario_id SET NOT NULL;
    ALTER TABLE public.gastos_transporte
        ALTER COLUMN formulario_id SET NOT NULL;
    ALTER TABLE public.gastos_dietas
        ALTER COLUMN formulario_id SET NOT NULL;
END;
$formulario_id_not_null$;

-- Aceptar solo la FK ausente o la ya validada con ambas acciones RESTRICT.
DO $fk_migration$
DECLARE
    v_users_att smallint;
    v_forms_att smallint;
    v_fk_count integer;
BEGIN
    SELECT a.attnum INTO v_users_att
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum INTO v_forms_att
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.formularios'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;

    SELECT count(*) INTO v_fk_count
    FROM pg_catalog.pg_constraint c
    WHERE c.contype = 'f'
      AND c.conrelid = 'public.formularios'::regclass
      AND c.confrelid = 'public.users'::regclass
      AND c.conkey = ARRAY[v_forms_att]::smallint[]
      AND c.confkey = ARRAY[v_users_att]::smallint[];

    IF v_fk_count = 0 THEN
        ALTER TABLE public.formularios
            ADD CONSTRAINT formularios_username_users_restrict_fk
            FOREIGN KEY (username) REFERENCES public.users(username)
            ON UPDATE RESTRICT ON DELETE RESTRICT NOT VALID;
        ALTER TABLE public.formularios
            VALIDATE CONSTRAINT formularios_username_users_restrict_fk;
    END IF;
END;
$fk_migration$;

-- El origen se obtiene de la RPC instalada; no se introduce otro dominio fijo.
CREATE TABLE public.configuracion_storage_segura (
    bucket text PRIMARY KEY CHECK (bucket = 'formularios-archivos'),
    origen_publico text NOT NULL
        CHECK (origen_publico ~ '^https://[A-Za-z0-9.-]+[.]supabase[.]co$')
);
ALTER TABLE public.configuracion_storage_segura OWNER TO postgres;
ALTER TABLE public.configuracion_storage_segura ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.configuracion_storage_segura
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.configuracion_storage_segura TO service_role;
CREATE POLICY configuracion_storage_segura_service_role_read
    ON public.configuracion_storage_segura
    FOR SELECT TO service_role USING (true);

INSERT INTO public.configuracion_storage_segura (bucket, origen_publico)
SELECT 'formularios-archivos',
       (
           pg_catalog.regexp_match(
               pg_catalog.pg_get_functiondef(
                   'public.registrar_caducidad_justificante(text,bigint,text,text)'::regprocedure
               ),
               '(https://[A-Za-z0-9.-]+[.]supabase[.]co)'
           )
       )[1];

CREATE TABLE public.usernames_retirados (
    username text NOT NULL,
    username_lower text GENERATED ALWAYS AS (lower(username)) STORED,
    club_path_key text NOT NULL,
    username_path_key text NOT NULL,
    retirado_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT usernames_retirados_username_lower_uq UNIQUE (username_lower),
    CONSTRAINT usernames_retirados_storage_path_uq
        UNIQUE (club_path_key, username_path_key),
    CONSTRAINT usernames_retirados_path_nonempty_ck
        CHECK (club_path_key <> '' AND username_path_key <> '')
);
ALTER TABLE public.usernames_retirados OWNER TO postgres;
ALTER TABLE public.usernames_retirados ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.usernames_retirados
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.proteger_identidad_usuario()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.username IS DISTINCT FROM OLD.username
           OR NEW.club_code IS DISTINCT FROM OLD.club_code THEN
            RAISE EXCEPTION 'username y club_code son inmutables'
                USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
        IF NEW.username !~ '^[A-Za-z0-9_-]{1,100}$'
           OR public.normalizar_ruta_storage(NEW.username) = ''
           OR public.normalizar_ruta_storage(NEW.club_code) = '' THEN
            RAISE EXCEPTION 'username o club_code no normalizable'
                USING ERRCODE = '23514';
        END IF;
        IF public.normalizar_ruta_storage(NEW.club_code) =
           public.normalizar_ruta_storage('SUPERADMIN') THEN
            RAISE EXCEPTION 'No se pueden crear usuarios en club SUPERADMIN'
                USING ERRCODE = '23514';
        END IF;
        IF EXISTS (
            SELECT 1
            FROM public.usernames_retirados r
            WHERE r.username_lower = lower(NEW.username)
               OR (
                   r.club_path_key =
                       public.normalizar_ruta_storage(NEW.club_code)
                   AND r.username_path_key =
                       public.normalizar_ruta_storage(NEW.username)
               )
        ) THEN
            RAISE EXCEPTION 'username retirado o ruta Storage reservada'
                USING ERRCODE = '23505';
        END IF;
        IF EXISTS (
            SELECT 1
            FROM public.users u
            WHERE lower(u.username) = lower(NEW.username)
               OR (
                   public.normalizar_ruta_storage(u.club_code) =
                       public.normalizar_ruta_storage(NEW.club_code)
                   AND public.normalizar_ruta_storage(u.username) =
                       public.normalizar_ruta_storage(NEW.username)
               )
        ) THEN
            RAISE EXCEPTION 'username o ruta Storage colisiona con usuario'
                USING ERRCODE = '23505';
        END IF;
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Operacion no admitida';
END;
$function$;
ALTER FUNCTION public.proteger_identidad_usuario() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.proteger_identidad_usuario()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.registrar_username_retirado()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF OLD.left_at IS NULL
       OR lower(OLD.username) = 'superadmin'
       OR OLD.role = 'lider'
       OR public.normalizar_ruta_storage(OLD.club_code) =
          public.normalizar_ruta_storage('SUPERADMIN')
       OR OLD.role NOT IN ('administrador', 'voluntario') THEN
        RAISE EXCEPTION 'Usuario protegido o no dado de baja'
            USING ERRCODE = '23514';
    END IF;
    INSERT INTO public.usernames_retirados (
        username, club_path_key, username_path_key
    )
    VALUES (
        OLD.username,
        public.normalizar_ruta_storage(OLD.club_code),
        public.normalizar_ruta_storage(OLD.username)
    );
    RETURN OLD;
END;
$function$;
ALTER FUNCTION public.registrar_username_retirado() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.registrar_username_retirado()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.impedir_reasignacion_formulario()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF NEW.username IS DISTINCT FROM OLD.username THEN
        RAISE EXCEPTION 'No se permite reasignar el propietario del formulario'
            USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$function$;
ALTER FUNCTION public.impedir_reasignacion_formulario() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.impedir_reasignacion_formulario()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_proteger_identidad_usuario
BEFORE INSERT OR UPDATE OF username, club_code ON public.users
FOR EACH ROW EXECUTE FUNCTION public.proteger_identidad_usuario();
CREATE TRIGGER trg_registrar_username_retirado
BEFORE DELETE ON public.users
FOR EACH ROW EXECUTE FUNCTION public.registrar_username_retirado();
CREATE TRIGGER trg_impedir_reasignacion_formulario
BEFORE UPDATE OF username ON public.formularios
FOR EACH ROW EXECUTE FUNCTION public.impedir_reasignacion_formulario();

-- Retirar privilegios estructurales que no necesita ningun rol runtime.
REVOKE TRUNCATE, TRIGGER, REFERENCES ON TABLE
    public.clubs, public.users, public.formularios, public.desplazamientos,
    public.gastos_transporte, public.gastos_dietas,
    public.historial_correcciones, public.cola_eliminacion_justificantes
FROM PUBLIC, anon, authenticated, service_role;

-- El borrado directo de users queda reservado a la RPC SECURITY DEFINER.
REVOKE DELETE ON TABLE public.users
    FROM PUBLIC, anon, authenticated, service_role;

-- Conservar edicion de perfil; los cambios de acceso/rol/baja pasan por RPC.
REVOKE UPDATE ON TABLE public.users
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE UPDATE (username, club_code, role, active, left_at) ON public.users
    FROM PUBLIC, anon, authenticated, service_role;
GRANT UPDATE (
    password, full_name, email, dni, address, phone, km, city, postal_code
) ON public.users TO service_role;

DO $verify_acl$
DECLARE
    v_table text;
    v_rel regclass;
    v_users_att smallint;
    v_forms_att smallint;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'clubs', 'users', 'formularios', 'desplazamientos',
        'gastos_transporte', 'gastos_dietas',
        'historial_correcciones', 'cola_eliminacion_justificantes'
    ]
    LOOP
        v_rel := pg_catalog.to_regclass('public.' || v_table);
        IF pg_catalog.has_table_privilege('anon', v_rel, 'TRUNCATE')
           OR pg_catalog.has_table_privilege('authenticated', v_rel, 'TRUNCATE')
           OR pg_catalog.has_table_privilege('service_role', v_rel, 'TRUNCATE')
           OR pg_catalog.has_table_privilege('anon', v_rel, 'TRIGGER')
           OR pg_catalog.has_table_privilege('authenticated', v_rel, 'TRIGGER')
           OR pg_catalog.has_table_privilege('service_role', v_rel, 'TRIGGER')
           OR pg_catalog.has_table_privilege('anon', v_rel, 'REFERENCES')
           OR pg_catalog.has_table_privilege('authenticated', v_rel, 'REFERENCES')
           OR pg_catalog.has_table_privilege('service_role', v_rel, 'REFERENCES') THEN
            RAISE EXCEPTION 'Privilegio estructural persiste en %', v_rel;
        END IF;
    END LOOP;

    IF pg_catalog.has_table_privilege('anon', 'public.users', 'DELETE')
       OR pg_catalog.has_table_privilege(
           'authenticated', 'public.users', 'DELETE'
       )
       OR pg_catalog.has_table_privilege(
           'service_role', 'public.users', 'DELETE'
       )
       OR pg_catalog.has_table_privilege(
           'service_role', 'public.users', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'role', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'active', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'left_at', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'club_code', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'username', 'UPDATE'
       )
       OR NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'full_name', 'UPDATE'
       )
       OR NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'password', 'UPDATE'
       )
       OR NOT pg_catalog.has_table_privilege(
           'service_role', 'public.users', 'SELECT'
       )
       OR NOT pg_catalog.has_table_privilege(
           'service_role', 'public.configuracion_storage_segura', 'SELECT'
       )
    THEN
        RAISE EXCEPTION 'La ACL efectiva posterior no coincide con el minimo previsto';
    END IF;

    -- FOR UPDATE requiere UPDATE en alguna columna, no en las protegidas.
    IF NOT pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'full_name', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'username', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'club_code', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'role', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'active', 'UPDATE'
       )
       OR pg_catalog.has_column_privilege(
           'service_role', 'public.users', 'left_at', 'UPDATE'
       ) THEN
        RAISE EXCEPTION
            'service_role cannot safely use SELECT FOR UPDATE on users';
    END IF;

    SELECT a.attnum INTO v_users_att
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum INTO v_forms_att
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.formularios'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint c
        WHERE c.contype = 'f'
          AND c.conrelid = 'public.formularios'::regclass
          AND c.confrelid = 'public.users'::regclass
          AND c.conkey = ARRAY[v_forms_att]::smallint[]
          AND c.confkey = ARRAY[v_users_att]::smallint[]
          AND c.confdeltype = 'r' AND c.confupdtype = 'r'
          AND c.convalidated
    ) THEN
        RAISE EXCEPTION 'No quedo validada la FK RESTRICT/RESTRICT';
    END IF;
END;
$verify_acl$;

DO $verify_trigger_security$
DECLARE
    v_sig text;
    v_should_be_definer boolean;
    v_proc oid;
    v_owner oid;
    v_definer boolean;
    v_config text[];
BEGIN
    FOREACH v_sig IN ARRAY ARRAY[
        'public.proteger_identidad_usuario()',
        'public.registrar_username_retirado()',
        'public.impedir_reasignacion_formulario()'
    ]
    LOOP
        v_proc := pg_catalog.to_regprocedure(v_sig);
        v_should_be_definer :=
            v_sig IN (
                'public.proteger_identidad_usuario()',
                'public.registrar_username_retirado()'
            );
        SELECT p.proowner, p.prosecdef, p.proconfig
        INTO v_owner, v_definer, v_config
        FROM pg_catalog.pg_proc p WHERE p.oid = v_proc;
        IF v_proc IS NULL
           OR pg_catalog.pg_get_userbyid(v_owner) <> 'postgres'
           OR v_definer IS DISTINCT FROM v_should_be_definer
           OR NOT COALESCE(v_config @> ARRAY['search_path=""']::text[], false)
           OR pg_catalog.has_function_privilege('anon', v_proc, 'EXECUTE')
           OR pg_catalog.has_function_privilege(
               'authenticated', v_proc, 'EXECUTE'
           )
           OR pg_catalog.has_function_privilege(
               'service_role', v_proc, 'EXECUTE'
           ) THEN
            RAISE EXCEPTION
                'Propietario/ACL/contexto no valido para trigger function %',
                v_sig;
        END IF;
    END LOOP;
END;
$verify_trigger_security$;

COMMIT;
