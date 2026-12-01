BEGIN;

CREATE TABLE public.operaciones_escudos (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    club_code text NOT NULL,
    storage_path text NOT NULL UNIQUE,
    estado text NOT NULL DEFAULT 'pendiente',
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    intentos integer NOT NULL DEFAULT 0,
    ultimo_error text,

    CONSTRAINT operaciones_escudos_estado_check
        CHECK (estado IN (
            'pendiente',
            'confirmado',
            'limpieza_pendiente',
            'limpiando',
            'eliminado',
            'revision'
        )),

    CONSTRAINT operaciones_escudos_intentos_check
        CHECK (intentos >= 0),

    CONSTRAINT operaciones_escudos_ruta_check
        CHECK (
            storage_path ~
            '^shields/[a-zA-Z0-9_-]+\.(jpg|png|webp)$'
        )
);

CREATE INDEX idx_operaciones_escudos_estado_fecha
ON public.operaciones_escudos (estado, updated_at);

ALTER TABLE public.operaciones_escudos
ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.operaciones_escudos
FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE
ON public.operaciones_escudos
TO service_role;

COMMIT;