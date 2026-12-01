BEGIN;

ALTER TABLE public.users
    ADD COLUMN IF NOT EXISTS email text,
    ADD COLUMN IF NOT EXISTS dni text,
    ADD COLUMN IF NOT EXISTS address text,
    ADD COLUMN IF NOT EXISTS phone text,
    ADD COLUMN IF NOT EXISTS km integer,
    ADD COLUMN IF NOT EXISTS city text,
    ADD COLUMN IF NOT EXISTS postal_code text;

ALTER TABLE public.users
    ADD CONSTRAINT users_km_no_negativo
    CHECK (km >= 0);

COMMIT;
