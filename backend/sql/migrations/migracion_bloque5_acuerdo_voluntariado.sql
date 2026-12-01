-- GestDeVol 2.0: datos institucionales para acuerdos de voluntariado.
BEGIN;

ALTER TABLE public.clubs
    ADD COLUMN IF NOT EXISTS legal_name text,
    ADD COLUMN IF NOT EXISTS registered_address text,
    ADD COLUMN IF NOT EXISTS registry_name text,
    ADD COLUMN IF NOT EXISTS registry_section text,
    ADD COLUMN IF NOT EXISTS registry_number text,
    ADD COLUMN IF NOT EXISTS registry_date date,
    ADD COLUMN IF NOT EXISTS signature_city text;

DO $validate_columns$
DECLARE
    v_registry_type text;
BEGIN
    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
    INTO v_registry_type
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.clubs'::regclass
      AND a.attname = 'registry_date'
      AND a.attnum > 0
      AND NOT a.attisdropped;

    IF v_registry_type IS DISTINCT FROM 'date' THEN
        RAISE EXCEPTION 'registry_date debe ser de tipo date';
    END IF;
END;
$validate_columns$;

COMMIT;
