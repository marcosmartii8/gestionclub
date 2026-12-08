BEGIN;

SELECT pg_advisory_xact_lock(20261125, 1);

REVOKE EXECUTE ON FUNCTION
public.configurar_importe_semanal_seguro(
    text, text, integer, integer, numeric, boolean
)
FROM service_role;

REVOKE EXECUTE ON FUNCTION
public.consultar_importes_semanales_seguro(
    text, integer, integer
)
FROM service_role;

COMMIT;