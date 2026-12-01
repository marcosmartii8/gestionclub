-- Prueba SQL del bloque 4 con rollback obligatorio.
-- No aplica cambios persistentes.
BEGIN;

DO $test$
DECLARE
    v_pending_id bigint;
    v_result jsonb;
    v_caducidad_def text;
    v_eliminar_def text;
    v_reconciliar_def text;
    v_trigger_def text;
BEGIN
    IF pg_catalog.to_regclass('public.archivos_justificantes_pendientes') IS NULL THEN
        RAISE EXCEPTION 'Ejecuta primero migracion_bloque4_justificantes_huerfanos.sql';
    END IF;

    IF pg_catalog.to_regprocedure(
        'public.registrar_justificante_pendiente(text,text,text,text,integer,integer)'
    ) IS NULL
    OR pg_catalog.to_regprocedure(
        'public.reconciliar_justificantes_huerfanos()'
    ) IS NULL THEN
        RAISE EXCEPTION 'Faltan RPC de seguimiento o reconciliacion';
    END IF;

    v_result := public.registrar_justificante_pendiente(
        'usuario-inexistente',
        'propietario-inexistente',
        'clubs/test/usuarios/test/2026/12/transporte/test.pdf',
        'transporte',
        2026,
        11
    );
    IF v_result->>'estado' IS DISTINCT FROM 'DENEGADO' THEN
        RAISE EXCEPTION 'El registro pendiente no rechazo propietario o actor inexistente';
    END IF;

    INSERT INTO public.archivos_justificantes_pendientes (
        storage_path,
        categoria,
        propietario,
        actor,
        year,
        month,
        estado,
        created_at
    )
    VALUES (
        'clubs/test/usuarios/test/2026/12/transporte/prueba-bloque4.pdf',
        'transporte',
        'propietario-inexistente',
        'actor-inexistente',
        2026,
        11,
        'subido',
        pg_catalog.clock_timestamp() - interval '25 hours'
    )
    RETURNING id INTO v_pending_id;

    v_result := public.reconciliar_justificantes_huerfanos();
    IF v_result->>'estado' IS DISTINCT FROM 'OK' THEN
        RAISE EXCEPTION 'La reconciliacion no finalizo correctamente';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.archivos_justificantes_pendientes
        WHERE id = v_pending_id
          AND estado = 'ausente'
    ) THEN
        RAISE EXCEPTION 'El periodo de gracia o el estado ausente no funciona';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.cola_eliminacion_justificantes
        WHERE storage_path =
            'clubs/test/usuarios/test/2026/12/transporte/prueba-bloque4.pdf'
    ) THEN
        RAISE EXCEPTION 'Se encolo un archivo sin objeto real';
    END IF;

    v_caducidad_def := pg_catalog.pg_get_functiondef(
        'public.registrar_caducidad_justificante(text,bigint,text,text)'::regprocedure
    );
    v_eliminar_def := pg_catalog.pg_get_functiondef(
        'public.eliminar_formulario_seguro(bigint)'::regprocedure
    );
    v_reconciliar_def := pg_catalog.pg_get_functiondef(
        'public.reconciliar_justificantes_huerfanos()'::regprocedure
    );
    v_trigger_def := pg_catalog.pg_get_functiondef(
        'public.gestionar_referencia_justificante()'::regprocedure
    );

    IF v_caducidad_def LIKE '%emmhwmlnetmjrxuslicd.supabase.co%'
       OR v_eliminar_def LIKE '%emmhwmlnetmjrxuslicd.supabase.co%' THEN
        RAISE EXCEPTION 'Persisten orígenes Supabase fijados';
    END IF;

    IF v_caducidad_def NOT LIKE '%configuracion_storage_segura%'
       OR v_eliminar_def NOT LIKE '%configuracion_storage_segura%' THEN
        RAISE EXCEPTION 'Las RPC no usan configuracion_storage_segura';
    END IF;

    IF v_reconciliar_def NOT LIKE '%interval ''24 hours''%'
       OR v_trigger_def LIKE '%FROM pg_catalog.length%'
       OR v_reconciliar_def LIKE '%FROM pg_catalog.length%' THEN
        RAISE EXCEPTION 'Periodo de gracia o sintaxis substring no valida';
    END IF;
END;
$test$;

ROLLBACK;
