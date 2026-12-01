BEGIN;

-- 1. Permisos de usuarios y clubes
GRANT SELECT, INSERT, UPDATE
ON TABLE public.users, public.clubs
TO service_role;

REVOKE REFERENCES
ON TABLE public.users, public.clubs
FROM anon, authenticated;

-- 2. Club interno del sistema
INSERT INTO public.clubs (
    club_code,
    club_name
)
VALUES (
    'SUPERADMIN',
    'Administración del sistema'
)
ON CONFLICT (club_code) DO NOTHING;

-- 3. Restricciones de usuarios
ALTER TABLE public.users
    ADD CONSTRAINT users_username_no_vacio
    CHECK (BTRIM(username) <> ''),

    ADD CONSTRAINT users_role_valido
    CHECK (role IN ('lider', 'administrador', 'voluntario')),

    ADD CONSTRAINT users_club_fk
    FOREIGN KEY (club_code)
    REFERENCES public.clubs (club_code)
    ON UPDATE RESTRICT
    ON DELETE RESTRICT;

-- 4. Restricciones de clubes
ALTER TABLE public.clubs
    ADD CONSTRAINT clubs_codigo_no_vacio
    CHECK (BTRIM(club_code) <> '');

-- 5. Indice de usuarios por club
CREATE INDEX IF NOT EXISTS idx_users_club_code
    ON public.users (club_code);

COMMIT;
