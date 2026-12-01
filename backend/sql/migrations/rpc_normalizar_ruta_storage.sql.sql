CREATE OR REPLACE FUNCTION public.normalizar_ruta_storage(
    p_valor TEXT
)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path TO ''
AS $function$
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
$function$;

REVOKE ALL ON FUNCTION
    public.normalizar_ruta_storage(TEXT)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.normalizar_ruta_storage(TEXT)
TO service_role;
