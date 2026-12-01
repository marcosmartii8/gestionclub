BEGIN;

CREATE OR REPLACE FUNCTION public.proteger_codigo_club()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF NEW.club_code IS DISTINCT FROM OLD.club_code THEN
        RAISE EXCEPTION
            'No se permite modificar el código de un club existente'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.proteger_codigo_club()
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.proteger_codigo_club()
TO service_role;

CREATE TRIGGER trg_proteger_codigo_club
BEFORE UPDATE ON public.clubs
FOR EACH ROW
EXECUTE FUNCTION public.proteger_codigo_club();

COMMIT;