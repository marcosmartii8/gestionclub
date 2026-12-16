-- EXCLUSIVAMENTE SUPABASE DE PRUEBAS (proyecto emmhwmlnetmjrxuslicd).
-- Identidades ficticias de CLUB_A y TEST20 ya utilizadas durante GestDeVol 2.0.
-- No hace peticiones de red ni activa los cron. La transaccion se revierte.
BEGIN;
DO $test$
DECLARE
    v_user text := 'voluntario_rename_625';
    v_club text := 'CLUB_A';
    v_other text := 'vol_test20_1';
    v_other_club text := 'TEST20';
    v_ep text := 'https://fcm.googleapis.com/fcm/send/gestdevol-test-' || pg_catalog.gen_random_uuid()::text;
    v_legacy text := 'https://fcm.googleapis.com/fcm/send/gestdevol-legacy-' || pg_catalog.gen_random_uuid()::text;
    v_k text := pg_catalog.repeat('A',87);
    v_k2 text := pg_catalog.repeat('B',87);
    v_auth text := pg_catalog.repeat('C',22);
    v_hash text := pg_catalog.repeat('a',64);
    v_hash2 text := pg_catalog.repeat('b',64);
    v_completed_year integer;
    v_completed_month integer;
    v_rel regclass;
    v_device_id bigint;
    v_legacy_id bigint;
    v_guard boolean := false;
    v_role text;
    v_function regprocedure;
    n integer := 0;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.clubs WHERE club_code = v_club AND club_name = 'Club de Pruebas A')
       OR NOT EXISTS (SELECT 1 FROM public.users WHERE username = v_user AND club_code = v_club
           AND role = 'voluntario' AND active IS TRUE AND left_at IS NULL)
       OR NOT EXISTS (SELECT 1 FROM public.users WHERE username = v_other AND club_code = v_other_club
           AND role = 'voluntario' AND active IS TRUE AND left_at IS NULL)
       OR NOT EXISTS (SELECT 1 FROM public.users WHERE username = 'lider_prueba_a' AND club_code = v_club AND role = 'lider') THEN
        RAISE EXCEPTION 'No se reconocen las cuentas ficticias esperadas; detener';
    END IF;
    IF EXISTS (SELECT 1 FROM public.push_reminder_log WHERE username = v_user AND year = 2099)
       OR EXISTS (SELECT 1 FROM public.formularios WHERE username = v_user AND year = 2099) THEN
        RAISE EXCEPTION 'El periodo ficticio de pruebas ya esta ocupado; detener';
    END IF;

    FOREACH v_rel IN ARRAY ARRAY['public.push_subscriptions'::regclass,'public.push_reminder_log'::regclass,'public.push_transfer_challenges'::regclass] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_class WHERE oid = v_rel AND relrowsecurity) THEN
            RAISE EXCEPTION 'RLS no activado en %', v_rel;
        END IF;
        FOREACH v_role IN ARRAY ARRAY['anon','authenticated'] LOOP
            IF pg_catalog.has_table_privilege(v_role,v_rel,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
               OR pg_catalog.has_any_column_privilege(v_role,v_rel,'SELECT,INSERT,UPDATE,REFERENCES') THEN
                RAISE EXCEPTION 'Permiso no autorizado % %',v_role,v_rel;
            END IF;
        END LOOP;
        IF pg_catalog.has_table_privilege('service_role',v_rel,'TRUNCATE,REFERENCES,TRIGGER') THEN
            RAISE EXCEPTION 'Permiso estructural inesperado para service_role';
        END IF;
    END LOOP;
    IF pg_catalog.has_table_privilege('service_role','public.push_subscriptions','INSERT,UPDATE')
       OR pg_catalog.has_table_privilege('service_role','public.push_reminder_log','INSERT,DELETE')
       OR NOT pg_catalog.has_table_privilege('service_role','public.push_subscriptions','SELECT')
       OR NOT pg_catalog.has_table_privilege('service_role','public.push_subscriptions','DELETE')
       OR NOT pg_catalog.has_column_privilege('service_role','public.push_reminder_log','status','UPDATE')
       OR NOT pg_catalog.has_column_privilege('service_role','public.push_reminder_log','sent_at','UPDATE') THEN
        RAISE EXCEPTION 'ACL de service_role incorrecta';
    END IF;
    n := n+1;

    FOREACH v_function IN ARRAY ARRAY[
        'public.registrar_suscripcion_push(text,text,text,text,text,text,text)'::regprocedure,
        'public.claim_push_reminder(text,text,integer,integer,integer)'::regprocedure,
        'public.listar_voluntarios_push_pendientes(integer,integer,text,integer)'::regprocedure
    ] LOOP
        IF pg_catalog.has_function_privilege('anon',v_function,'EXECUTE')
           OR pg_catalog.has_function_privilege('authenticated',v_function,'EXECUTE')
           OR NOT pg_catalog.has_function_privilege('service_role',v_function,'EXECUTE')
           OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_proc WHERE oid = v_function AND prosecdef) THEN
            RAISE EXCEPTION 'Permisos RPC incorrectos: %',v_function;
        END IF;
    END LOOP;
    n := n+1;

    IF public.push_endpoint_permitido(v_ep) IS DISTINCT FROM true
       OR public.push_endpoint_permitido('https://web.push.apple.com/test') IS DISTINCT FROM true
       OR public.push_endpoint_permitido('https://updates.push.services.mozilla.com/wpush/test') IS DISTINCT FROM true
       OR public.push_endpoint_permitido('https://fcm.googleapis.com.example.invalid/test') IS DISTINCT FROM false
       OR public.push_endpoint_permitido('https://fcm.googleapis.com@other.invalid/test') IS DISTINCT FROM false
       OR public.push_endpoint_permitido('https://fcm.googleapis.com:444/test') IS DISTINCT FROM false
       OR public.push_endpoint_permitido('https://127.0.0.1/test') IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Validador de destino incorrecto';
    END IF;
    n := n+1;

    IF public.registrar_suscripcion_push('lider_prueba_a',v_club,v_ep,v_k,v_auth,v_hash,NULL) IS DISTINCT FROM false
       OR public.registrar_suscripcion_push(v_user,v_other_club,v_ep,v_k,v_auth,v_hash,NULL) IS DISTINCT FROM false
       OR public.registrar_suscripcion_push(v_user,v_club,'https://example.invalid/test',v_k,v_auth,v_hash,NULL) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Registro no autorizado permitido';
    END IF;
    n := n+1;

    IF public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k,v_auth,v_hash,NULL) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Alta valida fallida';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.push_subscriptions WHERE endpoint = v_ep AND username = v_user
          AND club_code = v_club AND revoke_token_hash = v_hash) THEN
        RAISE EXCEPTION 'Alta valida fallida';
    END IF;
    n := n+1;

    IF public.registrar_suscripcion_push(v_other,v_other_club,v_ep,v_k,v_auth,v_hash2,NULL) IS DISTINCT FROM false
       OR public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k2,v_auth,v_hash,NULL) IS DISTINCT FROM false
       OR public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k2,v_auth,v_hash,v_hash2) IS DISTINCT FROM false
       OR public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k2,v_auth,v_hash2,v_hash) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Dispositivo apropiado o actualizado sin credencial';
    END IF;
    n := n+1;

    SELECT id INTO v_device_id FROM public.push_subscriptions WHERE endpoint=v_ep;
    IF public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k2,v_auth,v_hash,v_hash) IS DISTINCT FROM false
       OR public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k,v_auth,v_hash,v_hash) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Actualizacion autenticada fallida';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.push_subscriptions WHERE endpoint = v_ep AND id=v_device_id AND p256dh=v_k AND auth=v_auth AND revoke_token_hash=v_hash)
       OR (SELECT count(*) FROM public.push_subscriptions WHERE endpoint = v_ep) <> 1 THEN
        RAISE EXCEPTION 'Actualizacion autenticada fallida';
    END IF;
    n := n+1;

    INSERT INTO public.push_subscriptions(username,club_code,endpoint,p256dh,auth)
    VALUES (v_user,v_club,v_legacy,v_k,v_auth) RETURNING id INTO v_legacy_id;
    IF public.registrar_suscripcion_push(v_user,v_club,v_legacy,v_k2,v_auth,v_hash,NULL) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Migracion de claves antiguas con claves distintas';
    END IF;
    IF public.registrar_suscripcion_push(v_user,v_club,v_legacy,v_k,v_auth,v_hash,NULL) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Migracion de claves antiguas incorrecta';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.push_subscriptions WHERE endpoint=v_legacy
        AND id=v_legacy_id AND p256dh=v_k AND auth=v_auth AND revoke_token_hash=v_hash) THEN
        RAISE EXCEPTION 'Migracion antigua cambio id o credenciales';
    END IF;
    n := n+1;

    -- Proteccion de propietario y credenciales aun ante UPDATE directo de postgres.
    BEGIN
        UPDATE public.push_subscriptions SET p256dh=v_k2 WHERE endpoint=v_ep;
    EXCEPTION WHEN raise_exception THEN
        v_guard := true;
    END;
    IF NOT v_guard THEN RAISE EXCEPTION 'Trigger no protege credenciales'; END IF;
    v_guard := false;
    BEGIN
        UPDATE public.push_subscriptions SET username=v_other,club_code=v_other_club WHERE endpoint=v_ep;
    EXCEPTION WHEN raise_exception THEN
        v_guard := true;
    END;
    IF NOT v_guard THEN RAISE EXCEPTION 'Trigger no protege propietario'; END IF;
    IF (SELECT count(*) FROM information_schema.columns WHERE table_schema='public'
        AND table_name IN ('push_subscriptions','push_reminder_log') AND column_name='id'
        AND data_type='bigint' AND identity_generation='ALWAYS')<>2 THEN
        RAISE EXCEPTION 'Identificadores historicos incompatibles';
    END IF;
    n := n+1;

    IF public.claim_push_reminder(v_user,v_other_club,2099,0,25) IS DISTINCT FROM false
       OR public.claim_push_reminder('lider_prueba_a',v_club,2099,0,25) IS DISTINCT FROM false
       OR public.claim_push_reminder(v_user,v_club,2099,12,25) IS DISTINCT FROM false
       OR public.claim_push_reminder(v_user,v_club,2099,0,26) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Reserva invalida aceptada';
    END IF;
    n := n+1;

    SELECT year, month INTO v_completed_year,v_completed_month
    FROM public.formularios WHERE username = v_user AND completado IS TRUE LIMIT 1;
    IF NOT FOUND THEN RAISE EXCEPTION 'Falta el formulario completado ficticio del bloque 6'; END IF;
    IF public.claim_push_reminder(v_user,v_club,v_completed_year,v_completed_month,25) IS DISTINCT FROM false
       OR EXISTS (SELECT 1 FROM public.listar_voluntarios_push_pendientes(v_completed_year,v_completed_month,NULL,500) x
           WHERE x.username = v_user) THEN
        RAISE EXCEPTION 'Recordatorio permitido para formulario completado';
    END IF;
    n := n+1;

    IF public.claim_push_reminder(v_user,v_club,2099,0,25) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Reserva valida fallida';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.push_reminder_log WHERE username=v_user AND club_code=v_club
        AND year=2099 AND month=0 AND reminder_day=25 AND claimed_at IS NOT NULL AND status='pending') THEN
        RAISE EXCEPTION 'Reserva sin fecha de reclamacion';
    END IF;
    IF public.claim_push_reminder(v_user,v_club,2099,0,25) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Reserva duplicada';
    END IF;
    UPDATE public.push_reminder_log SET status='sent', sent_at=pg_catalog.clock_timestamp()
    WHERE username=v_user AND club_code=v_club AND year=2099 AND month=0 AND reminder_day=25;
    IF public.claim_push_reminder(v_user,v_club,2099,0,25) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Reserva enviada duplicada';
    END IF;
    IF public.claim_push_reminder(v_user,v_club,2099,0,28) IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Deduplicacion por dia incorrecta';
    END IF;
    UPDATE public.push_reminder_log SET status='interrupted'
    WHERE username=v_user AND club_code=v_club AND year=2099 AND month=0 AND reminder_day=28;
    IF public.claim_push_reminder(v_user,v_club,2099,0,28) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Reserva interrumpida duplicada';
    END IF;
    n := n+1;

    IF NOT EXISTS (SELECT 1 FROM public.listar_voluntarios_push_pendientes(2099,0,NULL,500) x WHERE x.username = v_user)
       OR EXISTS (SELECT 1 FROM public.listar_voluntarios_push_pendientes(2099,0,NULL,500) x WHERE x.username = 'lider_prueba_a')
       OR EXISTS (SELECT 1 FROM public.listar_voluntarios_push_pendientes(2099,0,v_user,500) x
           WHERE x.username COLLATE "C" <= v_user COLLATE "C") THEN
        RAISE EXCEPTION 'Listado paginado incorrecto';
    END IF;
    n := n+1;

    -- Solo la cuenta ficticia del bloque 6; el ROLLBACK restaura su estado.
    UPDATE public.users SET active = false WHERE username = v_user AND club_code = v_club;
    IF EXISTS (SELECT 1 FROM public.push_subscriptions WHERE username = v_user)
       OR public.registrar_suscripcion_push(v_user,v_club,v_ep,v_k,v_auth,v_hash,NULL) IS DISTINCT FROM false
       OR public.claim_push_reminder(v_user,v_club,2099,1,25) IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Baja/desactivacion no invalida suscripciones';
    END IF;
    n := n+1;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid='public.push_subscriptions'::regclass AND confrelid='public.users'::regclass
          AND contype='f' AND convalidated AND confupdtype='c' AND confdeltype='c')
       OR EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid='public.push_reminder_log'::regclass AND confrelid='public.users'::regclass AND contype='f')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger WHERE tgrelid='public.users'::regclass
          AND tgname='trg_sincronizar_push_usuario' AND tgenabled='O') THEN
        RAISE EXCEPTION 'Integracion con ciclo de vida del usuario incorrecta';
    END IF;
    n := n+1;
    IF n <> 15 THEN RAISE EXCEPTION 'Numero inesperado de comprobaciones: %', n; END IF;
    RAISE NOTICE 'PASS %/15: pruebas SQL correctas; sin envios reales', n;
END;
$test$;

-- Comprueba acceso real de service_role a una reserva rechazada: no crea datos.
SET LOCAL ROLE service_role;
DO $service$
BEGIN
    IF public.claim_push_reminder('gestdevol_usuario_inexistente','CLUB_A',2099,0,25)
       IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'Reserva de usuario inexistente';
    END IF;
END;
$service$;
RESET ROLE;

SELECT 'PASS 15/15: pruebas SQL correctas; service_role comprobado; rollback solicitado' AS resultado;
ROLLBACK;
