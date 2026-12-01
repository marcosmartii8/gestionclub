-- Prueba SQL del bloque 5 con rollback obligatorio.
BEGIN;

DO $test$
DECLARE
    v_club text;
    v_user text;
    v_columns integer;
    v_type text;
BEGIN
    v_club := 'zzb5_' || pg_catalog.txid_current()::text;
    v_user := 'zzb5_user_' || pg_catalog.txid_current()::text;

    SELECT pg_catalog.count(*)
    INTO v_columns
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.clubs'::regclass
      AND a.attname IN (
          'legal_name', 'registered_address', 'registry_name',
          'registry_section', 'registry_number', 'registry_date',
          'signature_city'
      )
      AND a.attnum > 0
      AND NOT a.attisdropped;

    IF v_columns <> 7 THEN
        RAISE EXCEPTION 'No existen las siete columnas institucionales';
    END IF;

    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
    INTO v_type
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'city'
      AND a.attnum > 0
      AND NOT a.attisdropped;

    IF v_type IS NULL THEN
        RAISE EXCEPTION 'Falta users.city';
    END IF;

    SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
    INTO v_type
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = 'public.users'::regclass
      AND a.attname = 'postal_code'
      AND a.attnum > 0
      AND NOT a.attisdropped;

    IF v_type IS NULL THEN
        RAISE EXCEPTION 'Falta users.postal_code';
    END IF;

    INSERT INTO public.clubs (
        club_code,
        club_name,
        nom_presidente,
        dni_presidente,
        legal_name,
        registered_address,
        registry_name,
        registry_section,
        registry_number,
        registry_date,
        signature_city
    )
    VALUES (
        v_club,
        'Club temporal',
        'Presidente temporal',
        '00000000T',
        'Entidad temporal',
        'Dirección temporal',
        'Registro temporal',
        'Sección temporal',
        'Número temporal',
        DATE '2024-01-15',
        'Población temporal'
    );

    INSERT INTO public.users (
        username,
        role,
        club_code,
        city,
        postal_code,
        active,
        left_at
    )
    VALUES (
        v_user,
        'voluntario',
        v_club,
        'Población',
        '46000',
        true,
        null
    );

    IF NOT EXISTS (
        SELECT 1
        FROM public.clubs c
        JOIN public.users u ON u.club_code = c.club_code
        WHERE c.club_code = v_club
          AND c.registry_date = DATE '2024-01-15'
          AND u.city = 'Población'
          AND u.postal_code = '46000'
    ) THEN
        RAISE EXCEPTION 'El fixture institucional no se guardo correctamente';
    END IF;

    RAISE NOTICE 'Prueba bloque 5: OK';
END;
$test$;

ROLLBACK;
