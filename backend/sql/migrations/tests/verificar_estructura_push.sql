-- Consulta independiente, solo lectura. Ejecutar tras la fase 1.
SELECT jsonb_build_object(
    'suscripciones',(SELECT count(*) FROM public.push_subscriptions),
    'protegidas',(SELECT count(*) FROM public.push_subscriptions WHERE revoke_token_hash IS NOT NULL),
    'antiguas',(SELECT count(*) FROM public.push_subscriptions WHERE revoke_token_hash IS NULL),
    'recordatorios',(SELECT count(*) FROM public.push_reminder_log),
    'desafios',(SELECT count(*) FROM public.push_transfer_challenges),
    'fk_validada',EXISTS(SELECT 1 FROM pg_catalog.pg_constraint c
      WHERE c.conrelid='public.push_subscriptions'::regclass
        AND c.confrelid='public.users'::regclass
        AND c.contype='f' AND c.convalidated
        AND c.confupdtype='c' AND c.confdeltype='c'),
    'rls_activado',(SELECT count(*)=3 FROM pg_catalog.pg_class c
      WHERE c.oid IN ('public.push_subscriptions'::regclass,'public.push_reminder_log'::regclass,
        'public.push_transfer_challenges'::regclass) AND c.relrowsecurity)
) AS push_estructura_compatible;
