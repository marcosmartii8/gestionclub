BEGIN;

ALTER TABLE public.clubs

ADD CONSTRAINT clubs_codigo_formato_valido
CHECK (
    club_code ~ '^[a-zA-Z0-9_-]{1,50}$'
    AND club_code ~ '[a-zA-Z0-9]'
),

ADD CONSTRAINT clubs_codigo_reservado_valido
CHECK (
    UPPER(BTRIM(club_code)) <> 'SUPERADMIN'
    OR club_code = 'SUPERADMIN'
),

ADD CONSTRAINT clubs_nombre_valido
CHECK (
    BTRIM(club_name) <> ''
    AND club_name !~ '[[:cntrl:]]'
),

ADD CONSTRAINT clubs_presidente_valido
CHECK (
    LENGTH(nom_presidente) <= 200
    AND nom_presidente !~ '[[:cntrl:]]'
),

ADD CONSTRAINT clubs_dni_presidente_valido
CHECK (
    LENGTH(dni_presidente) <= 30
    AND dni_presidente !~ '[[:cntrl:]]'
),

ADD CONSTRAINT clubs_colores_validos
CHECK (
    color_primary IS NOT NULL
    AND color_secondary IS NOT NULL
    AND text_color IS NOT NULL
    AND accent_color IS NOT NULL
    AND color_primary ~ '^#[0-9a-fA-F]{6}$'
    AND color_secondary ~ '^#[0-9a-fA-F]{6}$'
    AND text_color ~ '^#[0-9a-fA-F]{6}$'
    AND accent_color ~ '^#[0-9a-fA-F]{6}$'
);

CREATE UNIQUE INDEX clubs_codigo_normalizado_unique
ON public.clubs (
    LOWER(
        TRIM(BOTH '_' FROM
            REGEXP_REPLACE(
                club_code,
                '[^a-zA-Z0-9]+',
                '_',
                'g'
            )
        ) COLLATE "C"
    )
);

COMMIT;
