BEGIN;

-- Coordinar la migración con las operaciones de clubes y usuarios.
SELECT pg_catalog.pg_advisory_xact_lock(20261127, 2);
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

-- Crear una identidad de almacenamiento independiente del username.
ALTER TABLE public.users
ADD COLUMN storage_key text;

-- Conservar las rutas actuales de todos los usuarios existentes.
UPDATE public.users
SET storage_key = public.normalizar_ruta_storage(username);

-- Impedir identidades de almacenamiento nulas o inválidas.
ALTER TABLE public.users
ALTER COLUMN storage_key SET NOT NULL;

ALTER TABLE public.users
ADD CONSTRAINT users_storage_key_valid_ck
CHECK (
    storage_key ~ '^[a-z0-9_]+$'
);

-- Garantizar que dos usuarios del mismo club
-- no compartan una identidad de almacenamiento.
CREATE UNIQUE INDEX users_storage_identity_uq
ON public.users (
    public.normalizar_ruta_storage(club_code),
    storage_key
);

CREATE OR REPLACE FUNCTION public.proteger_identidad_usuario()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'UPDATE' THEN

        IF NEW.storage_key IS DISTINCT FROM OLD.storage_key THEN
            RAISE EXCEPTION 'storage_key es inmutable'
                USING ERRCODE = '23514';
        END IF;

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

        NEW.storage_key :=
            public.normalizar_ruta_storage(NEW.username);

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
                   AND r.username_path_key = NEW.storage_key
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
                   AND (
                       public.normalizar_ruta_storage(u.username) =
                           NEW.storage_key
                       OR u.storage_key = NEW.storage_key
                   )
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

ALTER FUNCTION public.proteger_identidad_usuario()
OWNER TO postgres;

REVOKE ALL ON FUNCTION public.proteger_identidad_usuario()
FROM PUBLIC, anon, authenticated, service_role;
-- Incorporar storage_key a la proteccion de identidad.
DROP TRIGGER trg_proteger_identidad_usuario
ON public.users;

CREATE TRIGGER trg_proteger_identidad_usuario
BEFORE INSERT OR UPDATE OF username, club_code, storage_key
ON public.users
FOR EACH ROW
EXECUTE FUNCTION public.proteger_identidad_usuario();
DO $migration$
DECLARE
    v_funcion regprocedure;
    v_definicion text;
    v_original text;
    v_esperadas integer;
    v_realizadas integer;
BEGIN
    FOREACH v_funcion IN ARRAY ARRAY[
        'public.eliminar_formulario_seguro(bigint)'::regprocedure,
        'public.eliminar_usuario_seguro(text,text)'::regprocedure,
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'::regprocedure,
        'public.registrar_caducidad_justificante(text,bigint,text,text)'::regprocedure,
        'public.registrar_justificante_pendiente(text,text,text,text,integer,integer)'::regprocedure
    ]
    LOOP
        v_original := pg_catalog.pg_get_functiondef(v_funcion);
        v_definicion := v_original;

        v_definicion := pg_catalog.replace(
            v_definicion,
            'public.normalizar_ruta_storage(f.username)',
            'u.storage_key'
        );

        v_definicion := pg_catalog.replace(
            v_definicion,
            'public.normalizar_ruta_storage(v_owner.username)',
            'v_owner.storage_key'
        );

        v_definicion := pg_catalog.replace(
            v_definicion,
            'public.normalizar_ruta_storage(v_objetivo.username)',
            'v_objetivo.storage_key'
        );

        v_definicion := pg_catalog.replace(
            v_definicion,
            'public.normalizar_ruta_storage(otro.username)',
            'otro.storage_key'
        );

        v_definicion := pg_catalog.replace(
            v_definicion,
            'public.normalizar_ruta_storage(propietario.username)',
            'propietario.storage_key'
        );
                v_esperadas := CASE
            WHEN v_funcion =
                'public.eliminar_formulario_seguro(bigint)'::regprocedure
                THEN 3
            WHEN v_funcion =
                'public.eliminar_usuario_seguro(text,text)'::regprocedure
                THEN 2
            WHEN v_funcion =
                'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'::regprocedure
                THEN 3
            ELSE 1
        END;

        v_realizadas :=
            (
                length(v_definicion) -
                length(replace(v_definicion, '.storage_key', ''))
            ) / length('.storage_key');

        IF v_realizadas <> v_esperadas THEN
            RAISE EXCEPTION
                'Sustituciones incorrectas en %: esperadas %, realizadas %',
                v_funcion,
                v_esperadas,
                v_realizadas;
        END IF;
        IF v_definicion = v_original THEN
            RAISE EXCEPTION
                'No se ha adaptado la funcion %',
                v_funcion;
        END IF;

        EXECUTE v_definicion;

        RAISE NOTICE
            'Funcion adaptada: %',
            v_funcion;
    END LOOP;
END;
$migration$;
-- Verificaciones finales de integridad y permisos.
DO $verification$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE storage_key IS DISTINCT FROM
            public.normalizar_ruta_storage(username)
    ) THEN
        RAISE EXCEPTION
            'Las rutas originales no se han conservado';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE storage_key IS NULL
           OR storage_key !~ '^[a-z0-9_]+$'
    ) THEN
        RAISE EXCEPTION
            'Existen identidades Storage invalidas';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_roles r
        WHERE r.rolname IN (
            'anon',
            'authenticated',
            'service_role'
        )
        AND (
            pg_catalog.has_column_privilege(
                r.rolname,
                'public.users',
                'storage_key',
                'UPDATE'
            )
            OR pg_catalog.has_column_privilege(
                r.rolname,
                'public.users',
                'storage_key',
                'INSERT'
            )
        )
    ) THEN
        RAISE EXCEPTION
            'Existen permisos directos sobre storage_key';
    END IF;

    RAISE NOTICE
        'Verificaciones de identidad Storage superadas';
END;
$verification$;

COMMIT;