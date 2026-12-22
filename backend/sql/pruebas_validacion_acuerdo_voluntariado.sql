-- Ejecutar solo en el entorno de pruebas. No deja cambios: ROLLBACK.
-- Requiere al menos dos clubes con lideres activos y un usuario no lider activo.
BEGIN;
SET LOCAL lock_timeout = '10s';

DO $test$
DECLARE
    a record;
    b record;
    v record;
    r jsonb;
    n bigint;
    version_actual constant text := '2026-12-22-v1';
    rpc constant text := 'public.gestionar_validacion_acuerdo_voluntariado(text,text,text,boolean)';
BEGIN
    SELECT username, club_code INTO a FROM public.users
       WHERE role = 'lider' AND active IS TRUE AND left_at IS NULL
       AND lower(username) <> 'superadmin' AND upper(btrim(club_code)) <> 'SUPERADMIN'
       ORDER BY username LIMIT 1;
    SELECT username, club_code INTO b FROM public.users
       WHERE role = 'lider' AND active IS TRUE AND left_at IS NULL
       AND lower(username) <> 'superadmin' AND upper(btrim(club_code)) <> 'SUPERADMIN'
       AND club_code <> a.club_code ORDER BY username LIMIT 1;
    SELECT username, club_code INTO v FROM public.users
       WHERE role <> 'lider' AND active IS TRUE AND left_at IS NULL
       AND club_code = a.club_code LIMIT 1;
    IF a.username IS NULL OR b.username IS NULL OR v.username IS NULL THEN
        RAISE EXCEPTION 'El entorno de pruebas necesita dos clubes y un usuario no lider';
    END IF;
    IF has_function_privilege('anon', rpc, 'EXECUTE')
       OR has_function_privilege('authenticated', rpc, 'EXECUTE')
       OR NOT has_function_privilege('service_role', rpc, 'EXECUTE')
       OR has_table_privilege('anon', 'public.validaciones_acuerdo_voluntariado', 'SELECT')
       OR has_table_privilege('authenticated', 'public.validaciones_acuerdo_voluntariado', 'SELECT')
       OR has_table_privilege('service_role', 'public.validaciones_acuerdo_voluntariado', 'INSERT')
       OR has_table_privilege('service_role', 'public.validaciones_acuerdo_voluntariado', 'UPDATE')
       OR has_table_privilege('service_role', 'public.validaciones_acuerdo_voluntariado', 'DELETE') THEN
        RAISE EXCEPTION 'Permisos incorrectos';
    END IF;
    RAISE NOTICE 'PASS 01: permisos RPC y tabla';
    -- Estado limpio de la migracion (solo en copia de pruebas).
    IF EXISTS (SELECT 1 FROM public.validaciones_acuerdo_voluntariado) THEN
        RAISE EXCEPTION 'Ejecutar sobre la migracion recien instalada, antes de validar clubes';
    END IF;
    r := public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, version_actual, NULL);
    IF (r->>'validado')::boolean IS DISTINCT FROM false THEN RAISE EXCEPTION 'Estado inicial incorrecto'; END IF;
    RAISE NOTICE 'PASS 02: bloqueado por defecto';

    r := public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, version_actual, true);
    IF (r->>'validado')::boolean IS DISTINCT FROM true OR r->>'registradoAt' IS NULL
       THEN RAISE EXCEPTION 'Validacion incorrecta'; END IF;
    r := public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, version_actual, NULL);
    IF (r->>'validado')::boolean IS DISTINCT FROM true THEN RAISE EXCEPTION 'Persistencia incorrecta'; END IF;
    RAISE NOTICE 'PASS 03: validacion guardada con fecha';

    r := public.gestionar_validacion_acuerdo_voluntariado(b.username, b.club_code, version_actual, NULL);
    IF (r->>'validado')::boolean IS DISTINCT FROM false THEN RAISE EXCEPTION 'Aislamiento incorrecto'; END IF;
    BEGIN
        PERFORM public.gestionar_validacion_acuerdo_voluntariado(a.username, b.club_code, version_actual, true);
        RAISE EXCEPTION 'Un lider ha podido validar otro club';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    RAISE NOTICE 'PASS 04: aislamiento entre clubes';

    BEGIN
        PERFORM public.gestionar_validacion_acuerdo_voluntariado(v.username, v.club_code, version_actual, true);
        RAISE EXCEPTION 'Un usuario no lider ha podido validar';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM public.gestionar_validacion_acuerdo_voluntariado('superadmin', 'SUPERADMIN', version_actual, true);
        RAISE EXCEPTION 'Superadmin ha podido validar';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    RAISE NOTICE 'PASS 05: no lider y superadmin rechazados';
    BEGIN
        PERFORM public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, 'version-obsoleta', true);
        RAISE EXCEPTION 'Version obsoleta aceptada';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    RAISE NOTICE 'PASS 06: version obsoleta rechazada';

    PERFORM public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, version_actual, true);
    r := public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, version_actual, false);
    IF (r->>'validado')::boolean IS DISTINCT FROM false OR r->>'registradoAt' IS NULL
       THEN RAISE EXCEPTION 'Revocacion incorrecta'; END IF;
    r := public.gestionar_validacion_acuerdo_voluntariado(a.username, a.club_code, version_actual, NULL);
    IF (r->>'validado')::boolean IS DISTINCT FROM false THEN RAISE EXCEPTION 'Revocacion no persistida'; END IF;
    SELECT count(*) INTO n FROM public.validaciones_acuerdo_voluntariado
       WHERE club_code = a.club_code AND version = version_actual;
    IF n <> 2 THEN RAISE EXCEPTION 'Historial incorrecto (esperados dos cambios reales)'; END IF;
    RAISE NOTICE 'PASS 07: revocacion e historial; repeticion no duplica eventos';
END;
$test$;
ROLLBACK;
SELECT 'PASS: pruebas de validacion completadas y filas de prueba revertidas' AS resultado;
