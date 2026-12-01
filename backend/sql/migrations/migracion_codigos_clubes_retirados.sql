BEGIN;

CREATE TABLE public.codigos_clubes_retirados (
    codigo_normalizado text PRIMARY KEY,
    retirado_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.codigos_clubes_retirados
ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.codigos_clubes_retirados
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.controlar_codigos_clubes_retirados()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_codigo text;
BEGIN
    PERFORM pg_advisory_xact_lock(20261127, 2);

    IF TG_OP = 'DELETE' THEN

        v_codigo := OLD.club_code;

        IF upper(v_codigo) = 'SUPERADMIN' THEN
            RAISE EXCEPTION
                'No se permite eliminar el club reservado'
                USING ERRCODE = '23514';
        END IF;

    ELSE

        v_codigo := NEW.club_code;

    END IF;

    v_codigo := lower(
        trim(both '_' from
            regexp_replace(
                v_codigo,
                '[^a-zA-Z0-9]+',
                '_',
                'g'
            )
        ) COLLATE "C"
    );

    IF TG_OP = 'DELETE' THEN

        INSERT INTO public.codigos_clubes_retirados (
            codigo_normalizado
        )
        VALUES (v_codigo)
        ON CONFLICT (codigo_normalizado) DO NOTHING;

        RETURN OLD;

    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.codigos_clubes_retirados
        WHERE codigo_normalizado = v_codigo
    ) THEN
        RAISE EXCEPTION
            'El cÃ³digo del club ha sido retirado permanentemente'
            USING
                ERRCODE = '23505',
                CONSTRAINT = 'clubs_codigo_retirado';
    END IF;

    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.controlar_codigos_clubes_retirados()
OWNER TO postgres;

REVOKE ALL ON FUNCTION
public.controlar_codigos_clubes_retirados()
FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER trg_impedir_codigo_club_retirado BEFORE INSERT ON public.clubs FOR EACH ROW EXECUTE FUNCTION controlar_codigos_clubes_retirados();

CREATE TRIGGER trg_registrar_codigo_club_retirado AFTER DELETE ON public.clubs FOR EACH ROW EXECUTE FUNCTION controlar_codigos_clubes_retirados();

COMMIT;