BEGIN;

SELECT pg_catalog.pg_advisory_xact_lock(20261127, 2);
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

-- Comprobar que la migracion A esta aplicada.

DO $preflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'users'
          AND column_name = 'storage_key'
    ) THEN
        RAISE EXCEPTION
            'La migracion de identidad Storage no esta aplicada';
    END IF;
END;
$preflight$;

-- Permitir la propagacion del cambio de username.
-- Mantener la proteccion frente a eliminaciones.

ALTER TABLE public.formularios
    DROP CONSTRAINT formularios_username_users_restrict_fk;

ALTER TABLE public.formularios
    ADD CONSTRAINT formularios_username_users_restrict_fk
    FOREIGN KEY (username)
    REFERENCES public.users(username)
    ON UPDATE CASCADE
    ON DELETE RESTRICT;
-- Adaptar la proteccion de identidad de usuarios.

CREATE OR REPLACE FUNCTION public.proteger_identidad_usuario()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN

    IF TG_OP = 'UPDATE' THEN

        IF NEW.storage_key IS DISTINCT FROM OLD.storage_key THEN
            RAISE EXCEPTION 'storage_key es inmutable'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.club_code IS DISTINCT FROM OLD.club_code THEN
            RAISE EXCEPTION 'club_code es inmutable'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.username IS DISTINCT FROM OLD.username THEN

            IF current_user <> 'postgres'
               OR pg_catalog.current_setting(
                   'gestdevol.username_change',
                   true
               ) IS DISTINCT FROM 'authorized'
            THEN
                RAISE EXCEPTION 'Cambio de username no autorizado'
                    USING ERRCODE = '23514';
            END IF;

        END IF;

        RETURN NEW;

    END IF;

    IF TG_OP = 'INSERT' THEN

        PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

        IF NEW.username !~ '^[A-Za-z0-9_-]{1,100}$'
           OR public.normalizar_ruta_storage(NEW.username) = ''
           OR public.normalizar_ruta_storage(NEW.club_code) = ''
        THEN
            RAISE EXCEPTION 'username o club_code no normalizable'
                USING ERRCODE = '23514';
        END IF;

        NEW.storage_key :=
            public.normalizar_ruta_storage(NEW.username);

        IF public.normalizar_ruta_storage(NEW.club_code) =
           public.normalizar_ruta_storage('SUPERADMIN')
        THEN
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
    -- Permitir exclusivamente la propagacion autorizada
-- del cambio de username.

CREATE OR REPLACE FUNCTION
    public.impedir_reasignacion_formulario()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
    IF NEW.username IS DISTINCT FROM OLD.username THEN

        IF current_user <> 'postgres'
           OR pg_catalog.current_setting(
               'gestdevol.username_change',
               true
           ) IS DISTINCT FROM 'authorized' THEN

            RAISE EXCEPTION
                'No se permite reasignar el propietario del formulario'
                USING ERRCODE = '23514';

        END IF;

    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.impedir_reasignacion_formulario()
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.impedir_reasignacion_formulario()
    FROM PUBLIC, anon, authenticated, service_role;
    CREATE OR REPLACE FUNCTION public.cambiar_username_usuario_seguro(
    p_actor text,
    p_username_actual text,
    p_username_nuevo text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_objetivo public.users%ROWTYPE;
    v_club_path text;
    v_nuevo_path text;
    v_autorizacion_anterior text;
BEGIN

    -- Bloqueos compartidos con las operaciones existentes.

    PERFORM pg_catalog.pg_advisory_xact_lock(20261127, 2);
    PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);

    -- Validar parametros.

    IF p_actor IS NULL
       OR p_username_actual IS NULL
       OR p_username_nuevo IS NULL
       OR p_username_nuevo !~ '^[A-Za-z0-9_-]{1,100}$'
    THEN
        RAISE EXCEPTION 'Username no valido'
            USING ERRCODE = '22023';
    END IF;

    v_nuevo_path :=
        public.normalizar_ruta_storage(p_username_nuevo);

    IF v_nuevo_path = ''
       OR lower(p_username_nuevo) = 'superadmin'
       OR v_nuevo_path = 'superadmin'
    THEN
        RAISE EXCEPTION 'Username reservado o no valido'
            USING ERRCODE = '22023';
    END IF;

    -- Comprobar el usuario que solicita el cambio.

    SELECT *
    INTO v_actor
    FROM public.users
    WHERE username = p_actor
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Solicitante no encontrado'
            USING ERRCODE = '42501';
    END IF;

    IF v_actor.role IS DISTINCT FROM 'lider'
       OR v_actor.active IS DISTINCT FROM true
       OR v_actor.left_at IS NOT NULL
       OR public.normalizar_ruta_storage(v_actor.club_code)
          = public.normalizar_ruta_storage('SUPERADMIN')
    THEN
        RAISE EXCEPTION 'No autorizado para cambiar usernames'
            USING ERRCODE = '42501';
    END IF;

    -- Comprobar el usuario objetivo.

    SELECT *
    INTO v_objetivo
    FROM public.users
    WHERE username = p_username_actual
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Usuario no encontrado'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_objetivo.club_code IS DISTINCT FROM v_actor.club_code
       OR v_objetivo.username = v_actor.username
       OR lower(v_objetivo.username) = 'superadmin'
       OR v_objetivo.role NOT IN ('administrador', 'voluntario')
    THEN
        RAISE EXCEPTION 'Usuario protegido o no autorizado'
            USING ERRCODE = '42501';
    END IF;

    v_club_path :=
        public.normalizar_ruta_storage(v_objetivo.club_code);

    -- Impedir cambios equivalentes.

    IF lower(p_username_nuevo) = lower(v_objetivo.username)
       OR v_nuevo_path =
          public.normalizar_ruta_storage(v_objetivo.username)
    THEN
        RAISE EXCEPTION 'El nuevo username debe ser diferente'
            USING ERRCODE = '22023';
    END IF;

    -- Comprobar colisiones con usuarios existentes.

    IF EXISTS (
        SELECT 1
        FROM public.users u
        WHERE lower(u.username) = lower(p_username_nuevo)
           OR (
               public.normalizar_ruta_storage(u.club_code)
                   = v_club_path
               AND (
                   public.normalizar_ruta_storage(u.username)
                       = v_nuevo_path
                   OR u.storage_key = v_nuevo_path
               )
           )
    ) THEN
        RAISE EXCEPTION 'Username o ruta Storage ocupada'
            USING ERRCODE = '23505';
    END IF;

    -- Comprobar usernames retirados.

    IF EXISTS (
        SELECT 1
        FROM public.usernames_retirados r
        WHERE r.username_lower = lower(p_username_nuevo)
           OR (
               r.club_path_key = v_club_path
               AND r.username_path_key = v_nuevo_path
           )
    ) THEN
        RAISE EXCEPTION 'Username retirado o reservado'
            USING ERRCODE = '23505';
    END IF;
    -- Impedir cambios mientras existan subidas sin resolver.

IF EXISTS (
    SELECT 1
    FROM public.archivos_justificantes_pendientes a
    WHERE (
        a.propietario = p_username_actual
        OR a.actor = p_username_actual
    )
    AND a.estado IN (
        'pendiente',
        'subido',
        'subida_incierta'
    )
) THEN
    RAISE EXCEPTION
        'Existen subidas de justificantes pendientes de resolver'
        USING ERRCODE = '23514';
END IF;
    -- Reservar permanentemente el username anterior.

    INSERT INTO public.usernames_retirados (
        username,
        club_path_key,
        username_path_key
    )
    VALUES (
        v_objetivo.username,
        v_club_path,
        public.normalizar_ruta_storage(v_objetivo.username)
    );

    -- Autorizar temporalmente el cambio protegido.

    v_autorizacion_anterior :=
        pg_catalog.current_setting(
            'gestdevol.username_change',
            true
        );

    PERFORM pg_catalog.set_config(
        'gestdevol.username_change',
        'authorized',
        true
    );

    -- Actualizar el usuario.
    -- Los formularios se actualizan mediante ON UPDATE CASCADE.

    UPDATE public.users
    SET username = p_username_nuevo
    WHERE username = p_username_actual;

    -- Actualizar las referencias al propietario.

    UPDATE public.historial_correcciones
    SET username = p_username_nuevo
    WHERE username = p_username_actual;

    UPDATE public.archivos_justificantes_pendientes
    SET propietario = p_username_nuevo
    WHERE propietario = p_username_actual;

    -- Restaurar la autorizacion anterior.

    PERFORM pg_catalog.set_config(
        'gestdevol.username_change',
        COALESCE(v_autorizacion_anterior, ''),
        true
    );

    -- Devolver exclusivamente los datos necesarios.

    RETURN jsonb_build_object(
        'success', true,
        'username_anterior', p_username_actual,
        'username', p_username_nuevo,
        'storage_key', v_objetivo.storage_key,
        'club_code', v_objetivo.club_code
    );

END;
$function$;

ALTER FUNCTION public.cambiar_username_usuario_seguro(
    text, text, text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.cambiar_username_usuario_seguro(
    text, text, text
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.cambiar_username_usuario_seguro(
    text, text, text
) TO service_role;
-- Verificar permisos y protecciones de la migracion.

DO $verification$
DECLARE
    v_rol text;
BEGIN

    FOREACH v_rol IN ARRAY ARRAY[
        'anon',
        'authenticated',
        'service_role'
    ]
    LOOP

        IF pg_catalog.has_column_privilege(
            v_rol, 'public.users', 'username', 'UPDATE'
        ) OR pg_catalog.has_column_privilege(
            v_rol, 'public.users', 'storage_key', 'UPDATE'
        ) OR pg_catalog.has_column_privilege(
            v_rol, 'public.users', 'club_code', 'UPDATE'
        ) THEN
            RAISE EXCEPTION
                'Permisos de identidad incorrectos para %', v_rol;
        END IF;

    END LOOP;

    IF pg_catalog.has_function_privilege(
        'anon',
        'public.cambiar_username_usuario_seguro(text,text,text)',
        'EXECUTE'
    ) OR pg_catalog.has_function_privilege(
        'authenticated',
        'public.cambiar_username_usuario_seguro(text,text,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'La RPC permite acceso no autorizado';
    END IF;

    IF NOT pg_catalog.has_function_privilege(
        'service_role',
        'public.cambiar_username_usuario_seguro(text,text,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'service_role no puede ejecutar la RPC';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.formularios'::regclass
          AND conname =
              'formularios_username_users_restrict_fk'
          AND confupdtype = 'c'
          AND confdeltype = 'r'
    ) THEN
        RAISE EXCEPTION
            'Relacion de formularios incorrecta';
    END IF;

    RAISE NOTICE
        'Verificaciones de migracion B superadas';

END;
$verification$;
-- PRUEBAS FUNCIONALES DEL CAMBIO DE USERNAME.

DO $test$
DECLARE
    v_lider text;
    v_resultado jsonb;
    v_storage_key text;
    v_formulario jsonb;
    v_gasto jsonb;
    v_nuevo_username text := 'voluntario_rename_625';
BEGIN

    SELECT username
    INTO STRICT v_lider
    FROM public.users
    WHERE club_code = 'CLUB_A'
      AND role = 'lider'
      AND active = true
      AND left_at IS NULL;

    SELECT storage_key
    INTO STRICT v_storage_key
    FROM public.users
    WHERE username = 'voluntario_prueba';

    SELECT to_jsonb(f)
    INTO STRICT v_formulario
    FROM public.formularios f
    WHERE id = 93
      AND username = 'voluntario_prueba';

    SELECT to_jsonb(g)
    INTO STRICT v_gasto
    FROM public.gastos_transporte g
    WHERE id = 31;

    -- Ejecutar cambio de username.

    v_resultado :=
        public.cambiar_username_usuario_seguro(
            v_lider,
            'voluntario_prueba',
            v_nuevo_username
        );

    IF (v_resultado->>'success')
        IS DISTINCT FROM 'true'
    THEN
        RAISE EXCEPTION 'Error cambiando username';
    END IF;

    -- Verificar identidad Storage.

    IF NOT EXISTS (
        SELECT 1
        FROM public.users
        WHERE username = v_nuevo_username
          AND storage_key = v_storage_key
          AND club_code = 'CLUB_A'
    ) THEN
        RAISE EXCEPTION 'Identidad Storage incorrecta';
    END IF;

    -- Verificar desaparicion del username anterior.

    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE username = 'voluntario_prueba'
    ) THEN
        RAISE EXCEPTION 'El username anterior sigue activo';
    END IF;

    -- Verificar conservacion del formulario.

    IF NOT EXISTS (
        SELECT 1
        FROM public.formularios f
        WHERE id = 93
          AND username = v_nuevo_username
          AND (to_jsonb(f) - 'username')
              = (v_formulario - 'username')
    ) THEN
        RAISE EXCEPTION 'Formulario alterado o perdido';
    END IF;

    -- Verificar conservacion integra del gasto.

    IF NOT EXISTS (
        SELECT 1
        FROM public.gastos_transporte g
        WHERE id = 31
          AND to_jsonb(g) = v_gasto
    ) THEN
        RAISE EXCEPTION 'Gasto o justificante alterado';
    END IF;

    -- Verificar reserva del username anterior.

    IF NOT EXISTS (
        SELECT 1
        FROM public.usernames_retirados
        WHERE username = 'voluntario_prueba'
    ) THEN
        RAISE EXCEPTION 'Username anterior no reservado';
    END IF;

    -- Verificar referencia del justificante vinculado.

    IF NOT EXISTS (
        SELECT 1
        FROM public.archivos_justificantes_pendientes
        WHERE propietario = v_nuevo_username
          AND estado = 'vinculado'
    ) THEN
        RAISE EXCEPTION 'Referencia del justificante incorrecta';
    END IF;

    RAISE NOTICE 'PASS: cambio de username';
    RAISE NOTICE 'PASS: identidad Storage conservada';
    RAISE NOTICE 'PASS: formulario 93 conservado';
    RAISE NOTICE 'PASS: gasto 31 y justificante conservados';
    RAISE NOTICE 'PASS: username anterior reservado';
    RAISE NOTICE 'PASS: justificante vinculado actualizado';

END;
$test$;
-- PRUEBAS NEGATIVAS DE SEGURIDAD.

DO $negative$
DECLARE
    v_lider text;
    v_otro_lider text;
    v_username text := 'voluntario_rename_625';
BEGIN

    SELECT username INTO STRICT v_lider
    FROM public.users
    WHERE club_code = 'CLUB_A'
      AND role = 'lider'
      AND active = true
      AND left_at IS NULL;

    SELECT username INTO STRICT v_otro_lider
    FROM public.users
    WHERE club_code = 'CLUB_B'
      AND role = 'lider'
      AND active = true
      AND left_at IS NULL;

    -- 1. Voluntario sin permisos.

    BEGIN
        PERFORM public.cambiar_username_usuario_seguro(
            v_username,
            v_username,
            'rename_no_autorizado'
        );

        RAISE EXCEPTION 'FAIL: voluntario autorizado';

    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: voluntario bloqueado';
    END;

    -- 2. Lider de otro club.

    BEGIN
        PERFORM public.cambiar_username_usuario_seguro(
            v_otro_lider,
            v_username,
            'rename_otro_club'
        );

        RAISE EXCEPTION 'FAIL: cambio entre clubes permitido';

    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: cambio entre clubes bloqueado';
    END;

    -- 3. Username anterior reservado.

    BEGIN
        PERFORM public.cambiar_username_usuario_seguro(
            v_lider,
            v_username,
            'voluntario_prueba'
        );

        RAISE EXCEPTION 'FAIL: username retirado reutilizado';

    EXCEPTION
        WHEN unique_violation THEN
            RAISE NOTICE 'PASS: username retirado protegido';
    END;

    -- 4. Username ocupado.

    BEGIN
        PERFORM public.cambiar_username_usuario_seguro(
            v_lider,
            v_username,
            v_lider
        );

        RAISE EXCEPTION 'FAIL: username ocupado permitido';

    EXCEPTION
        WHEN unique_violation THEN
            RAISE NOTICE 'PASS: username ocupado bloqueado';
    END;

    -- 5. Modificacion directa del username.

    BEGIN
        UPDATE public.users
        SET username = 'rename_directo_625'
        WHERE username = v_username;

        RAISE EXCEPTION 'FAIL: cambio directo permitido';

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS: cambio directo bloqueado';
    END;

    -- 6. Modificacion de storage_key.

    BEGIN
        UPDATE public.users
        SET storage_key = 'storage_modificado_625'
        WHERE username = v_username;

        RAISE EXCEPTION 'FAIL: storage_key modificable';

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS: storage_key inmutable';
    END;

    -- 7. Reasignacion directa de formulario.

    BEGIN
        UPDATE public.formularios
        SET username = v_lider
        WHERE id = 93;

        RAISE EXCEPTION 'FAIL: formulario reasignado';

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS: reasignacion bloqueada';
    END;

END;
$negative$;
DO $final_tests$
DECLARE
    v_lider text;
    v_admin text;
    v_username text := 'voluntario_rename_625';
BEGIN

    SELECT username INTO STRICT v_lider
    FROM public.users
    WHERE club_code = 'CLUB_A'
      AND role = 'lider'
      AND active = true
      AND left_at IS NULL;

    SELECT username INTO v_admin
    FROM public.users
    WHERE club_code = 'CLUB_A'
      AND role = 'administrador'
      AND active = true
      AND left_at IS NULL
    LIMIT 1;

    -- Administrador sin permisos.

    IF v_admin IS NOT NULL THEN
        BEGIN
            PERFORM public.cambiar_username_usuario_seguro(
                v_admin,
                v_username,
                'rename_admin_625'
            );

            RAISE EXCEPTION 'FAIL: administrador autorizado';

        EXCEPTION
            WHEN insufficient_privilege THEN
                RAISE NOTICE 'PASS: administrador bloqueado';
        END;
    ELSE
        RAISE NOTICE 'SKIP: no existe administrador activo';
    END IF;

    -- Lider no puede cambiar su propio username.

    BEGIN
        PERFORM public.cambiar_username_usuario_seguro(
            v_lider,
            v_lider,
            'rename_lider_625'
        );

        RAISE EXCEPTION 'FAIL: cambio de lider permitido';

    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: lider protegido';
    END;

    -- Cambio equivalente en mayusculas.

    BEGIN
        PERFORM public.cambiar_username_usuario_seguro(
            v_lider,
            v_username,
            upper(v_username)
        );

        RAISE EXCEPTION 'FAIL: cambio equivalente permitido';

    EXCEPTION
        WHEN invalid_parameter_value THEN
            RAISE NOTICE 'PASS: cambio equivalente bloqueado';
    END;

    -- Simular una subida pendiente.

    BEGIN
        UPDATE public.archivos_justificantes_pendientes
        SET estado = 'pendiente'
        WHERE propietario = v_username
          AND estado = 'vinculado';

        IF NOT FOUND THEN
            RAISE EXCEPTION 'No existe justificante de prueba';
        END IF;

        PERFORM public.cambiar_username_usuario_seguro(
            v_lider,
            v_username,
            'rename_pendiente_625'
        );

        RAISE EXCEPTION 'FAIL: cambio con subida pendiente';

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS: subida pendiente protegida';
    END;

    -- Verificar que la prueba anterior no altero el estado.

    IF NOT EXISTS (
        SELECT 1
        FROM public.archivos_justificantes_pendientes
        WHERE propietario = v_username
          AND estado = 'vinculado'
    ) THEN
        RAISE EXCEPTION 'Estado del justificante alterado';
    END IF;

END;
$final_tests$;

-- Verificar que service_role no puede eludir los triggers.

SET LOCAL ROLE service_role;

DO $permissions$
BEGIN

    PERFORM pg_catalog.set_config(
        'gestdevol.username_change',
        'authorized',
        true
    );

    BEGIN
        UPDATE public.users
        SET username = 'rename_ilegal_625'
        WHERE username = 'voluntario_rename_625';

        RAISE EXCEPTION 'FAIL: modificacion directa permitida';

    EXCEPTION
        WHEN insufficient_privilege THEN
            RAISE NOTICE 'PASS: permisos directos bloqueados';
    END;

    BEGIN
        UPDATE public.formularios
        SET username = 'voluntario_prueba'
        WHERE id = 93;

        RAISE EXCEPTION 'FAIL: trigger eludido';

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS: trigger no eludible';
    END;

    PERFORM pg_catalog.set_config(
        'gestdevol.username_change',
        '',
        true
    );

END;
$permissions$;

RESET ROLE;
DO $regression$
DECLARE
    v_lider text;
    v_resultado jsonb;
    v_formulario_id bigint;
    v_historial_id bigint;
    v_original text := 'prueba_ciclo_625';
    v_nuevo text := 'prueba_ciclo_nuevo_625';
BEGIN

    SELECT username INTO STRICT v_lider
    FROM public.users
    WHERE club_code = 'CLUB_A'
      AND role = 'lider'
      AND active = true
      AND left_at IS NULL;

    -- 1. Crear usuario temporal.

    v_resultado := public.crear_usuario_seguro(
        v_lider,
        v_original,
        '$2b$12$' || repeat('A', 53),
        'CLUB_A',
        'voluntario',
        'Prueba ciclo username',
        NULL,
        NULL,
        NULL,
        NULL,
        0
    );

    IF (v_resultado->>'success')
        IS DISTINCT FROM 'true'
    THEN
        RAISE EXCEPTION 'FAIL: creacion de usuario';
    END IF;

    -- 2. Crear formulario.

    v_resultado :=
        public.guardar_formulario_con_historial(
            jsonb_build_object(
                'username', v_original,
                'year', 2026,
                'month', 11,
                'asistencia', 0,
                'semanas', 0,
                'residence_km', 0
            ),
            '[]'::jsonb,
            '[]'::jsonb,
            '[]'::jsonb,
            v_original
        );

    v_formulario_id :=
        (v_resultado->>'id')::bigint;

    -- 3. Crear historial de prueba.

    INSERT INTO public.historial_correcciones (
        formulario_id,
        username,
        year,
        month,
        modificado_por,
        fecha,
        datos_anteriores,
        datos_nuevos,
        estado
    )
    VALUES (
        v_formulario_id,
        v_original,
        2026,
        11,
        v_original,
        clock_timestamp(),
        '{"semanas":0}'::jsonb,
        '{"semanas":1}'::jsonb,
        'pendiente'
    )
    RETURNING id INTO v_historial_id;

    -- 4. Cambiar username.

    v_resultado :=
        public.cambiar_username_usuario_seguro(
            v_lider,
            v_original,
            v_nuevo
        );

    IF (v_resultado->>'success')
        IS DISTINCT FROM 'true'
    THEN
        RAISE EXCEPTION 'FAIL: cambio de username';
    END IF;

    -- 5. Comprobar historial y actor original.

    IF NOT EXISTS (
        SELECT 1
        FROM public.historial_correcciones
        WHERE id = v_historial_id
          AND formulario_id = v_formulario_id
          AND username = v_nuevo
          AND modificado_por = v_original
          AND datos_anteriores = '{"semanas":0}'::jsonb
          AND datos_nuevos = '{"semanas":1}'::jsonb
    ) THEN
        RAISE EXCEPTION 'FAIL: historial alterado';
    END IF;

    -- 6. Dar de baja al usuario renombrado.

    v_resultado :=
        public.gestionar_estado_usuario_seguro(
            v_lider,
            v_nuevo,
            'leave'
        );

    IF (v_resultado->>'success')
        IS DISTINCT FROM 'true'
    THEN
        RAISE EXCEPTION 'FAIL: baja de usuario';
    END IF;

    -- 7. Eliminar usuario renombrado.

    v_resultado :=
        public.eliminar_usuario_seguro(
            v_lider,
            v_nuevo
        );

    IF (v_resultado->>'success')
        IS DISTINCT FROM 'true'
    THEN
        RAISE EXCEPTION 'FAIL: eliminacion de usuario';
    END IF;

    -- 8. Comprobar eliminacion y reservas.

    IF EXISTS (
        SELECT 1
        FROM public.users
        WHERE username IN (v_original, v_nuevo)
    ) OR EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE id = v_formulario_id
    ) OR EXISTS (
        SELECT 1
        FROM public.historial_correcciones
        WHERE id = v_historial_id
    ) THEN
        RAISE EXCEPTION 'FAIL: eliminacion incompleta';
    END IF;

    IF (
        SELECT count(*)
        FROM public.usernames_retirados
        WHERE username IN (v_original, v_nuevo)
    ) <> 2 THEN
        RAISE EXCEPTION 'FAIL: usernames no reservados';
    END IF;

    RAISE NOTICE 'PASS: ciclo completo de usuario renombrado';

END;
$regression$;
SELECT jsonb_build_object(
    'success', true,
    'mensaje', 'Pruebas SQL de cambio de username superadas'
) AS resultado;
ROLLBACK;
