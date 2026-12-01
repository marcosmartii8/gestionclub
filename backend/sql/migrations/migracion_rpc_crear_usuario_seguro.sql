BEGIN;

-- Operational precondition: stop the backend and all other writers, drain
-- open transactions, and keep the environment quiescent through both index
-- builds. CREATE INDEX is non-concurrent and can block writes to public.users.
-- Lock order shared with club removal and user identity mutations: 27 -> 25.
SELECT pg_catalog.pg_advisory_xact_lock(20261127, 2);
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

DO $preflight$
DECLARE
    v_users oid;
    v_clubs oid;
    v_retired oid;
    v_normalizer oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_volatile "char";
    v_relrowsecurity boolean;
    v_trigger_count integer;
BEGIN
    v_users := pg_catalog.to_regclass('public.users');
    v_clubs := pg_catalog.to_regclass('public.clubs');
    v_retired := pg_catalog.to_regclass('public.usernames_retirados');
    v_normalizer := pg_catalog.to_regprocedure(
        'public.normalizar_ruta_storage(text)'
    );

    IF v_users IS NULL OR v_clubs IS NULL OR v_retired IS NULL
       OR v_normalizer IS NULL THEN
        RAISE EXCEPTION
            'Falta users, clubs, usernames_retirados o normalizar_ruta_storage';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(c.relowner), c.relrowsecurity
    INTO v_owner, v_relrowsecurity
    FROM pg_catalog.pg_class c
    WHERE c.oid = v_users;
    IF v_owner <> 'postgres' OR NOT v_relrowsecurity THEN
        RAISE EXCEPTION 'Owner/RLS inesperado en public.users';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig,
           p.provolatile
    INTO v_owner, v_security_definer, v_config, v_volatile
    FROM pg_catalog.pg_proc p
    WHERE p.oid = v_normalizer;
    IF v_owner <> 'postgres'
       OR v_security_definer
       OR v_volatile <> 'i'
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[],
           false
       )
       OR public.normalizar_ruta_storage('usuario-test') <> 'usuario_test'
       OR public.normalizar_ruta_storage('Usuario_Test') <> 'usuario_test'
       OR public.normalizar_ruta_storage('usuário.test') <> 'usuario_test' THEN
        RAISE EXCEPTION
            'normalizar_ruta_storage no coincide con la semantica revisada';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger t
        WHERE t.tgrelid = v_users
          AND t.tgname = 'trg_proteger_identidad_usuario'
          AND t.tgenabled IN ('O', 'A')
          AND NOT t.tgisinternal
    ) OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger t
        WHERE t.tgrelid = v_users
          AND t.tgname = 'trg_registrar_username_retirado'
          AND t.tgenabled IN ('O', 'A')
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION
            'Faltan triggers activos de identidad o reserva permanente';
    END IF;

    SELECT count(*) INTO v_trigger_count
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = v_retired
      AND c.contype = 'u'
      AND c.conname IN (
          'usernames_retirados_username_lower_uq',
          'usernames_retirados_storage_path_uq'
      )
      AND c.convalidated;
    IF v_trigger_count <> 2 THEN
        RAISE EXCEPTION
            'Faltan restricciones unicas validadas en usernames_retirados';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.users u
        GROUP BY pg_catalog.lower(u.username)
        HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION
            'Hay usernames activos duplicados sin distinguir mayusculas';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.users u
        GROUP BY
            public.normalizar_ruta_storage(u.club_code),
            public.normalizar_ruta_storage(u.username)
        HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION
            'Hay rutas normalizadas duplicadas dentro de un club';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.users u
        JOIN public.usernames_retirados r
          ON r.username_lower = pg_catalog.lower(u.username)
          OR (
              r.club_path_key =
                  public.normalizar_ruta_storage(u.club_code)
              AND r.username_path_key =
                  public.normalizar_ruta_storage(u.username)
          )
    ) THEN
        RAISE EXCEPTION
            'Hay usuarios activos que colisionan con usernames retirados';
    END IF;

    IF NOT pg_catalog.has_table_privilege(
        'service_role', v_users, 'INSERT'
    ) THEN
        RAISE EXCEPTION
            'Falta INSERT temporal de service_role para el despliegue por fases';
    END IF;
END;
$preflight$;

DO $verify_applied_identity_contract$
DECLARE
    v_users oid := pg_catalog.to_regclass('public.users');
    v_retired oid := pg_catalog.to_regclass('public.usernames_retirados');
    v_forms oid := pg_catalog.to_regclass('public.formularios');
    v_username_att smallint;
    v_club_att smallint;
    v_retired_owner text;
    v_retired_rls boolean;
    v_retired_force_rls boolean;
    v_retired_username_att smallint;
    v_retired_username_collation oid;
    v_retired_lower_att smallint;
    v_retired_lower_collation oid;
    v_retired_club_path_att smallint;
    v_retired_club_path_collation oid;
    v_retired_username_path_att smallint;
    v_retired_username_path_collation oid;
    v_forms_username_att smallint;
    v_username_collation oid;
    v_club_collation oid;
    v_text_opclass oid;
    v_trigger_function oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_source text;
    v_normalizer oid;
    v_constraint_count integer;
    v_role text;
    v_privilege text;
BEGIN
    SELECT a.attnum, a.attcollation
    INTO v_username_att, v_username_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_users AND a.attname = 'username'
      AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum, a.attcollation
    INTO v_club_att, v_club_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_users AND a.attname = 'club_code'
      AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum, a.attcollation
    INTO v_retired_username_att, v_retired_username_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_retired AND a.attname = 'username'
      AND a.attnum > 0 AND NOT a.attisdropped
      AND a.atttypid = 'text'::regtype AND a.attnotnull;
    SELECT a.attnum, a.attcollation
    INTO v_retired_lower_att, v_retired_lower_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_retired AND a.attname = 'username_lower'
      AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum, a.attcollation
    INTO v_retired_club_path_att, v_retired_club_path_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_retired AND a.attname = 'club_path_key'
      AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum, a.attcollation
    INTO v_retired_username_path_att, v_retired_username_path_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_retired AND a.attname = 'username_path_key'
      AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT a.attnum INTO v_forms_username_att
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = v_forms AND a.attname = 'username'
      AND a.attnum > 0 AND NOT a.attisdropped;

    IF v_username_att IS NULL OR v_club_att IS NULL
       OR v_retired_username_att IS NULL OR v_retired_lower_att IS NULL
       OR v_retired_club_path_att IS NULL
       OR v_retired_username_path_att IS NULL
       OR v_forms_username_att IS NULL THEN
        RAISE EXCEPTION
            'No coincide la estructura de users, formularios o usernames_retirados revisada';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(c.relowner),
           c.relrowsecurity, c.relforcerowsecurity
    INTO v_retired_owner, v_retired_rls, v_retired_force_rls
    FROM pg_catalog.pg_class c
    WHERE c.oid = v_retired;
    IF v_retired_owner <> 'postgres'
       OR NOT v_retired_rls
       OR v_retired_force_rls THEN
        RAISE EXCEPTION
            'Owner o RLS inesperado en public.usernames_retirados';
    END IF;

    IF v_retired_username_collation <> v_username_collation
       OR v_retired_lower_collation <> v_retired_username_collation
       OR v_retired_club_path_collation <> v_club_collation
       OR v_retired_username_path_collation <> v_username_collation THEN
        RAISE EXCEPTION
            'Las collations de las claves retiradas no coinciden con users';
    END IF;

    SELECT o.oid INTO v_text_opclass
    FROM pg_catalog.pg_opclass o
    JOIN pg_catalog.pg_am am ON am.oid = o.opcmethod
    WHERE am.amname = 'btree'
      AND o.opcname = 'text_ops'
      AND o.opcintype = 'text'::regtype
      AND o.opcdefault;
    IF v_text_opclass IS NULL THEN
        RAISE EXCEPTION 'No esta disponible la opclass btree text_ops';
    END IF;

    SELECT p.oid, pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef, p.proconfig, p.prosrc
    INTO v_normalizer, v_owner, v_security_definer, v_config, v_source
    FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure(
        'public.normalizar_ruta_storage(text)'
    );
    IF v_normalizer IS NULL
       OR v_owner <> 'postgres'
       OR v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[], false
       )
       OR pg_catalog.regexp_replace(
           pg_catalog.lower(v_source), '[[:space:]]', '', 'g'
       ) <> pg_catalog.regexp_replace(
           pg_catalog.lower($normalizer_source$
SELECT LOWER(
    BTRIM(
        REGEXP_REPLACE(
            REGEXP_REPLACE(
                NORMALIZE(COALESCE(p_valor, ''), NFD),
                U&'[\0300-\036F]',
                '',
                'g'
            ),
            '[^a-zA-Z0-9]+',
            '_',
            'g'
        ),
        '_'
    )
);
$normalizer_source$), '[[:space:]]', '', 'g'
       )
       OR EXISTS (
           SELECT 1 FROM pg_catalog.pg_proc p
           WHERE p.oid = v_normalizer AND p.provolatile <> 'i'
       ) THEN
        RAISE EXCEPTION
            'normalizar_ruta_storage no coincide con la ultima definicion revisada';
    END IF;

    SELECT count(*) INTO v_constraint_count
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = v_retired
      AND c.contype = 'u'
      AND c.convalidated
      AND NOT c.condeferrable
      AND EXISTS (
          SELECT 1
          FROM pg_catalog.pg_index i
          WHERE i.indexrelid = c.conindid
            AND i.indisunique AND i.indisvalid AND i.indisready
            AND i.indislive AND i.indimmediate
            AND i.indpred IS NULL
            AND NOT i.indnullsnotdistinct
      )
      AND (
          (c.conname = 'usernames_retirados_username_lower_uq'
           AND c.conkey = ARRAY[v_retired_lower_att]::smallint[]
           AND EXISTS (
               SELECT 1
               FROM pg_catalog.pg_index i
               WHERE i.indexrelid = c.conindid
                 AND i.indnkeyatts = 1 AND i.indnatts = 1
                 AND i.indkey[0] = v_retired_lower_att
                 AND i.indclass[0] = v_text_opclass
                 AND i.indcollation[0] = v_retired_lower_collation
                 AND i.indoption[0] = 0
           ))
          OR
          (c.conname = 'usernames_retirados_storage_path_uq'
           AND c.conkey = ARRAY[
               v_retired_club_path_att, v_retired_username_path_att
           ]::smallint[]
           AND EXISTS (
               SELECT 1
               FROM pg_catalog.pg_index i
               WHERE i.indexrelid = c.conindid
                 AND i.indnkeyatts = 2 AND i.indnatts = 2
                 AND i.indkey[0] = v_retired_club_path_att
                 AND i.indkey[1] = v_retired_username_path_att
                 AND i.indclass[0] = v_text_opclass
                 AND i.indclass[1] = v_text_opclass
                 AND i.indcollation[0] = v_retired_club_path_collation
                 AND i.indcollation[1] = v_retired_username_path_collation
                 AND i.indoption[0] = 0 AND i.indoption[1] = 0
           ))
      );
    IF v_constraint_count <> 2
       OR NOT EXISTS (
           SELECT 1
           FROM pg_catalog.pg_attribute a
           JOIN pg_catalog.pg_attrdef d
             ON d.adrelid = a.attrelid AND d.adnum = a.attnum
           WHERE a.attrelid = v_retired
             AND a.attnum = v_retired_lower_att
             AND a.attgenerated = 's'
             AND a.atttypid = 'text'::regtype
             AND a.attcollation = v_retired_username_collation
             AND pg_catalog.regexp_replace(
                 pg_catalog.lower(
                     pg_catalog.pg_get_expr(d.adbin, d.adrelid)
                 ),
                 '[[:space:]"]', '', 'g'
             ) = 'lower(username)'
       )
       OR NOT EXISTS (
           SELECT 1
           FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = v_retired
             AND a.attnum = v_retired_club_path_att
             AND a.atttypid = 'text'::regtype
             AND a.attnotnull
             AND a.attcollation = v_retired_club_path_collation
       )
       OR NOT EXISTS (
           SELECT 1
           FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = v_retired
             AND a.attnum = v_retired_username_path_att
             AND a.atttypid = 'text'::regtype
             AND a.attnotnull
             AND a.attcollation = v_retired_username_path_collation
       )
       OR NOT EXISTS (
           SELECT 1
           FROM pg_catalog.pg_constraint c
           WHERE c.conrelid = v_retired
             AND c.conname = 'usernames_retirados_path_nonempty_ck'
             AND c.contype = 'c' AND c.convalidated
             AND pg_catalog.regexp_replace(
                 pg_catalog.lower(
                     pg_catalog.pg_get_expr(c.conbin, c.conrelid)
                 ),
                 '[[:space:]()"]', '', 'g'
             ) = 'club_path_key<>''''::textandusername_path_key<>''''::text'
       ) THEN
        RAISE EXCEPTION
            'Las restricciones de reserva permanente no coinciden con la migracion de integridad';
    END IF;

    FOREACH v_role IN ARRAY ARRAY[
        'anon', 'authenticated', 'service_role'
    ]
    LOOP
        FOREACH v_privilege IN ARRAY ARRAY[
            'SELECT', 'INSERT', 'UPDATE', 'DELETE',
            'TRUNCATE', 'REFERENCES', 'TRIGGER'
        ]
        LOOP
            IF pg_catalog.has_table_privilege(
                v_role, v_retired, v_privilege
            ) THEN
                RAISE EXCEPTION
                    'Privilegio inesperado sobre usernames_retirados: rol=%, permiso=%',
                    v_role, v_privilege;
            END IF;
        END LOOP;
    END LOOP;

    SELECT count(*) INTO v_constraint_count
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = v_forms
      AND c.confrelid = v_users
      AND c.conname = 'formularios_username_users_restrict_fk'
      AND c.contype = 'f'
      AND c.conkey = ARRAY[v_forms_username_att]::smallint[]
      AND c.confkey = ARRAY[v_username_att]::smallint[]
      AND c.confdeltype = 'r' AND c.confupdtype = 'r'
      AND c.convalidated AND NOT c.condeferrable;
    IF v_constraint_count <> 1 THEN
        RAISE EXCEPTION
            'Falta la FK formularios_username_users_restrict_fk revisada';
    END IF;

    SELECT p.oid, pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef, p.proconfig, p.prosrc
    INTO v_trigger_function, v_owner, v_security_definer, v_config, v_source
    FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure(
        'public.proteger_identidad_usuario()'
    )
      AND p.prorettype = 'trigger'::regtype;
    v_source := pg_catalog.regexp_replace(
        pg_catalog.lower(v_source), '[[:space:]]', '', 'g'
    );
    IF v_trigger_function IS NULL
       OR v_owner <> 'postgres'
       OR NOT v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[], false
       )
       OR pg_catalog.strpos(
           v_source,
           'r.username_lower=lower(new.username)'
       ) = 0
       OR pg_catalog.strpos(
           v_source,
           'r.club_path_key=public.normalizar_ruta_storage(new.club_code)andr.username_path_key=public.normalizar_ruta_storage(new.username)'
       ) = 0
       OR pg_catalog.strpos(
           v_source,
           'lower(u.username)=lower(new.username)'
       ) = 0
       OR pg_catalog.strpos(
           v_source,
           'public.normalizar_ruta_storage(u.club_code)=public.normalizar_ruta_storage(new.club_code)andpublic.normalizar_ruta_storage(u.username)=public.normalizar_ruta_storage(new.username)'
       ) = 0 THEN
        RAISE EXCEPTION
            'La funcion proteger_identidad_usuario no conserva las semanticas global y de ruta';
    END IF;

    IF (
        SELECT count(*)
        FROM pg_catalog.pg_trigger t
        WHERE t.tgrelid = v_users
          AND t.tgname = 'trg_proteger_identidad_usuario'
          AND t.tgfoid = v_trigger_function
          AND t.tgtype = 23
          AND t.tgenabled IN ('O', 'A')
          AND NOT t.tgisinternal
          AND t.tgqual IS NULL
          AND pg_catalog.cardinality(t.tgattr::smallint[]) = 2
          AND t.tgattr::smallint[] @>
              ARRAY[v_username_att, v_club_att]::smallint[]
    ) <> 1 THEN
        RAISE EXCEPTION
            'trg_proteger_identidad_usuario no coincide con la definicion aplicada';
    END IF;

    SELECT p.oid, pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef, p.proconfig, p.prosrc
    INTO v_trigger_function, v_owner, v_security_definer, v_config, v_source
    FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure(
        'public.registrar_username_retirado()'
    )
      AND p.prorettype = 'trigger'::regtype;
    v_source := pg_catalog.regexp_replace(
        pg_catalog.lower(v_source), '[[:space:]]', '', 'g'
    );
    IF v_trigger_function IS NULL
       OR v_owner <> 'postgres'
       OR NOT v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[], false
       )
       OR pg_catalog.strpos(v_source, 'ifold.left_atisnull') = 0
       OR pg_catalog.strpos(v_source, 'old.role=''lider''') = 0
       OR pg_catalog.strpos(
           v_source,
           'insertintopublic.usernames_retirados(username,club_path_key,username_path_key)'
       ) = 0 THEN
        RAISE EXCEPTION
            'La funcion registrar_username_retirado no coincide con la reserva aplicada';
    END IF;

    IF (
        SELECT count(*)
        FROM pg_catalog.pg_trigger t
        WHERE t.tgrelid = v_users
          AND t.tgname = 'trg_registrar_username_retirado'
          AND t.tgfoid = v_trigger_function
          AND t.tgtype = 11
          AND t.tgenabled IN ('O', 'A')
          AND NOT t.tgisinternal
          AND t.tgqual IS NULL
          AND pg_catalog.cardinality(t.tgattr::smallint[]) = 0
    ) <> 1 THEN
        RAISE EXCEPTION
            'trg_registrar_username_retirado no coincide con la definicion aplicada';
    END IF;
END;
$verify_applied_identity_contract$;

-- IF NOT EXISTS never replaces a same-named object. The catalog checks below
-- abort the transaction if either pre-existing index is incompatible.
CREATE UNIQUE INDEX IF NOT EXISTS users_username_lower_uq
    ON public.users (pg_catalog.lower(username));

CREATE UNIQUE INDEX IF NOT EXISTS users_storage_path_key_uq
    ON public.users (
        public.normalizar_ruta_storage(club_code),
        public.normalizar_ruta_storage(username)
    );

CREATE OR REPLACE FUNCTION public.crear_usuario_seguro(
    p_solicitante text,
    p_username text,
    p_password_hash text,
    p_club_code text,
    p_role text,
    p_full_name text,
    p_email text,
    p_dni text,
    p_address text,
    p_phone text,
    p_km integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_club_code text;
    v_created public.users%ROWTYPE;
    v_is_superadmin boolean := false;
BEGIN
    PERFORM pg_catalog.pg_advisory_xact_lock(20261127, 2);
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    IF p_solicitante IS NULL
       OR p_solicitante = ''
       OR p_solicitante <> pg_catalog.btrim(p_solicitante)
       OR p_username IS NULL
       OR p_username !~ '^[A-Za-z0-9_-]{1,100}$'
       OR public.normalizar_ruta_storage(p_username) = ''
       OR p_password_hash IS NULL
       OR p_password_hash !~ '^\$2[aby]\$(0[4-9]|[12][0-9]|3[01])\$[./A-Za-z0-9]{53}$'
       OR p_role IS NULL
       OR p_role NOT IN ('lider', 'administrador', 'voluntario')
       OR p_club_code IS NULL
       OR p_club_code !~ '^[A-Za-z0-9_-]{1,50}$'
       OR public.normalizar_ruta_storage(p_club_code) = ''
       OR p_km < 0
       OR COALESCE(pg_catalog.length(p_full_name), 0) > 200
       OR COALESCE(pg_catalog.length(p_email), 0) > 254
       OR COALESCE(pg_catalog.length(p_dni), 0) > 30
       OR COALESCE(pg_catalog.length(p_address), 0) > 500
       OR COALESCE(pg_catalog.length(p_phone), 0) > 40
       OR COALESCE(p_full_name, '') ~ '[[:cntrl:]]'
       OR COALESCE(p_email, '') ~ '[[:cntrl:]]'
       OR COALESCE(p_dni, '') ~ '[[:cntrl:]]'
       OR COALESCE(p_address, '') ~ '[[:cntrl:]]'
       OR COALESCE(p_phone, '') ~ '[[:cntrl:]]'
       OR (
           p_email IS NOT NULL
           AND p_email <> ''
           AND p_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
       ) THEN
        RAISE EXCEPTION 'Parametros de alta no validos'
            USING ERRCODE = '22023';
    END IF;

    SELECT u.*
    INTO v_actor
    FROM public.users u
    WHERE u.username = p_solicitante
    FOR UPDATE;

    IF NOT FOUND
       OR v_actor.role <> 'lider'
       OR v_actor.active IS DISTINCT FROM true
       OR v_actor.left_at IS NOT NULL THEN
        RAISE EXCEPTION 'Solicitante no autorizado o inactivo'
            USING ERRCODE = '42501';
    END IF;

    v_is_superadmin :=
        v_actor.username = 'superadmin'
        AND v_actor.role = 'lider'
        AND v_actor.club_code = 'SUPERADMIN';

    IF pg_catalog.lower(p_username) = 'superadmin'
       OR pg_catalog.upper(pg_catalog.btrim(p_club_code)) = 'SUPERADMIN' THEN
        RAISE EXCEPTION 'Identidad o club reservado'
            USING ERRCODE = '42501';
    END IF;

    IF p_role = 'lider' AND NOT v_is_superadmin THEN
        RAISE EXCEPTION 'Solo SUPERADMIN puede crear lideres'
            USING ERRCODE = '42501';
    END IF;

    IF NOT v_is_superadmin
       AND p_club_code IS DISTINCT FROM v_actor.club_code THEN
        RAISE EXCEPTION 'No autorizado para crear usuarios en otro club'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.club_code
    INTO v_club_code
    FROM public.clubs c
    WHERE c.club_code = p_club_code
    FOR KEY SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club de destino no encontrado'
            USING ERRCODE = 'P0002';
    END IF;

    INSERT INTO public.users (
        username,
        password,
        club_code,
        role,
        full_name,
        email,
        dni,
        address,
        phone,
        km,
        active,
        left_at
    )
    VALUES (
        p_username,
        p_password_hash,
        v_club_code,
        p_role,
        NULLIF(p_full_name, ''),
        NULLIF(p_email, ''),
        NULLIF(p_dni, ''),
        NULLIF(p_address, ''),
        NULLIF(p_phone, ''),
        p_km,
        true,
        NULL
    )
    RETURNING * INTO v_created;

    RETURN pg_catalog.jsonb_build_object(
        'success', true,
        'user', pg_catalog.jsonb_build_object(
            'username', v_created.username,
            'club_code', v_created.club_code,
            'role', v_created.role,
            'full_name', v_created.full_name,
            'email', v_created.email,
            'dni', v_created.dni,
            'address', v_created.address,
            'phone', v_created.phone,
            'km', v_created.km,
            'active', v_created.active,
            'left_at', v_created.left_at
        )
    );
END;
$function$;

ALTER FUNCTION public.crear_usuario_seguro(
    text, text, text, text, text, text, text, text, text, text, integer
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.crear_usuario_seguro(
    text, text, text, text, text, text, text, text, text, text, integer
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.crear_usuario_seguro(
    text, text, text, text, text, text, text, text, text, text, integer
) TO service_role;

DO $verify$
DECLARE
    v_function oid;
    v_owner text;
    v_security_definer boolean;
    v_config text[];
    v_index record;
    v_index_expression text;
    v_username_att smallint;
    v_club_att smallint;
    v_username_collation oid;
    v_club_collation oid;
    v_text_opclass oid;
BEGIN
    v_function := pg_catalog.to_regprocedure(
        'public.crear_usuario_seguro(text,text,text,text,text,text,text,text,text,text,integer)'
    );
    IF v_function IS NULL THEN
        RAISE EXCEPTION 'No se instalo crear_usuario_seguro con la firma prevista';
    END IF;

    SELECT pg_catalog.pg_get_userbyid(p.proowner),
           p.prosecdef,
           p.proconfig
    INTO v_owner, v_security_definer, v_config
    FROM pg_catalog.pg_proc p
    WHERE p.oid = v_function;
    IF v_owner <> 'postgres'
       OR NOT v_security_definer
       OR NOT COALESCE(
           v_config @> ARRAY['search_path=""']::text[],
           false
       )
       OR NOT pg_catalog.has_function_privilege(
           'service_role', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'anon', v_function, 'EXECUTE'
       )
       OR pg_catalog.has_function_privilege(
           'authenticated', v_function, 'EXECUTE'
       ) THEN
        RAISE EXCEPTION
            'Owner, SECURITY DEFINER, search_path o permisos inesperados';
    END IF;

    SELECT a.attnum, a.attcollation
    INTO v_username_att, v_username_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'username' AND a.attnum > 0 AND NOT a.attisdropped
      AND a.atttypid = 'text'::regtype AND a.attnotnull;
    SELECT a.attnum, a.attcollation
    INTO v_club_att, v_club_collation
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'club_code' AND a.attnum > 0 AND NOT a.attisdropped
      AND a.atttypid = 'text'::regtype AND a.attnotnull;
    SELECT o.oid INTO v_text_opclass
    FROM pg_catalog.pg_opclass o
    JOIN pg_catalog.pg_am am ON am.oid = o.opcmethod
    WHERE am.amname = 'btree'
      AND o.opcname = 'text_ops'
      AND o.opcintype = 'text'::regtype
      AND o.opcdefault;
    IF v_username_att IS NULL OR v_club_att IS NULL
       OR v_text_opclass IS NULL THEN
        RAISE EXCEPTION
            'users.username/club_code o la opclass text_ops no coincide con el contrato';
    END IF;

    SELECT i.indexrelid AS indexrelid, i.indrelid AS indrelid,
           i.indisunique AS indisunique, i.indisvalid AS indisvalid,
           i.indisready AS indisready, i.indislive AS indislive,
           i.indimmediate AS indimmediate,
           i.indpred AS indpred, i.indexprs AS indexprs,
           i.indnkeyatts AS indnkeyatts, i.indnatts AS indnatts,
           i.indnullsnotdistinct AS indnullsnotdistinct,
           i.indkey[0] AS key0, i.indclass[0] AS opclass0,
           i.indcollation[0] AS collation0, i.indoption[0] AS option0,
           am.amname AS amname,
           pg_catalog.pg_get_expr(i.indexprs, i.indrelid) AS expr
    INTO v_index
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class idx ON idx.oid = i.indexrelid
    JOIN pg_catalog.pg_am am ON am.oid = idx.relam
    WHERE i.indexrelid =
          pg_catalog.to_regclass('public.users_username_lower_uq');
    v_index_expression := pg_catalog.lower(pg_catalog.regexp_replace(
        pg_catalog.regexp_replace(v_index.expr,
            '("public"|"pg_catalog"|public|pg_catalog)[.]', '', 'g'),
        '[[:space:]"]', '', 'g'
    ));
    IF NOT FOUND
       OR v_index.indrelid <> 'public.users'::regclass
       OR NOT v_index.indisunique
       OR NOT v_index.indisvalid OR NOT v_index.indisready
       OR NOT v_index.indislive
       OR NOT v_index.indimmediate
       OR v_index.indpred IS NOT NULL
       OR v_index.indnkeyatts <> 1 OR v_index.indnatts <> 1
       OR v_index.indnullsnotdistinct
       OR v_index.key0 <> 0
       OR v_index.opclass0 <> v_text_opclass
       OR v_index.collation0 <> v_username_collation
       OR v_index.option0 <> 0
       OR v_index.amname <> 'btree'
       OR v_index_expression <> 'lower(username)' THEN
        RAISE EXCEPTION
            'users_username_lower_uq no es exactamente UNIQUE btree(lower(username)) sin predicado/columnas extra; no se reemplaza';
    END IF;

    SELECT i.indexrelid AS indexrelid, i.indrelid AS indrelid,
           i.indisunique AS indisunique, i.indisvalid AS indisvalid,
           i.indisready AS indisready, i.indislive AS indislive,
           i.indimmediate AS indimmediate,
           i.indpred AS indpred, i.indexprs AS indexprs,
           i.indnkeyatts AS indnkeyatts, i.indnatts AS indnatts,
           i.indnullsnotdistinct AS indnullsnotdistinct,
           i.indkey[0] AS key0, i.indkey[1] AS key1,
           i.indclass[0] AS opclass0, i.indclass[1] AS opclass1,
           i.indcollation[0] AS collation0, i.indcollation[1] AS collation1,
           i.indoption[0] AS option0, i.indoption[1] AS option1,
           am.amname AS amname,
           pg_catalog.pg_get_expr(i.indexprs, i.indrelid) AS expr
    INTO v_index
    FROM pg_catalog.pg_index i
    JOIN pg_catalog.pg_class idx ON idx.oid = i.indexrelid
    JOIN pg_catalog.pg_am am ON am.oid = idx.relam
    WHERE i.indexrelid =
          pg_catalog.to_regclass('public.users_storage_path_key_uq');
    v_index_expression := pg_catalog.lower(pg_catalog.regexp_replace(
        pg_catalog.regexp_replace(v_index.expr,
            '("public"|"pg_catalog"|public|pg_catalog)[.]', '', 'g'),
        '[[:space:]"]', '', 'g'
    ));
    IF NOT FOUND
       OR v_index.indrelid <> 'public.users'::regclass
       OR NOT v_index.indisunique
       OR NOT v_index.indisvalid OR NOT v_index.indisready
       OR NOT v_index.indislive
       OR NOT v_index.indimmediate
       OR v_index.indpred IS NOT NULL
       OR v_index.indnkeyatts <> 2 OR v_index.indnatts <> 2
       OR v_index.indnullsnotdistinct
       OR v_index.key0 <> 0 OR v_index.key1 <> 0
       OR v_index.opclass0 <> v_text_opclass
       OR v_index.opclass1 <> v_text_opclass
       OR v_index.collation0 <> v_club_collation
       OR v_index.collation1 <> v_username_collation
       OR v_index.option0 <> 0 OR v_index.option1 <> 0
       OR v_index.amname <> 'btree'
       OR v_index_expression <>
          'normalizar_ruta_storage(club_code),normalizar_ruta_storage(username)' THEN
        RAISE EXCEPTION
            'users_storage_path_key_uq no es exactamente UNIQUE btree de las dos rutas normalizadas, sin predicado/columnas extra; no se reemplaza';
    END IF;

    IF NOT pg_catalog.has_table_privilege(
        'service_role', 'public.users', 'INSERT'
    ) THEN
        RAISE EXCEPTION
            'INSERT directo de service_role debe permanecer durante esta fase';
    END IF;
END;
$verify$;

COMMIT;
