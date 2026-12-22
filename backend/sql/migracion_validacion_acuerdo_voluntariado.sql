-- Ejecutar primero en un proyecto de pruebas. No modifica ninguna fila existente.
BEGIN;
SET LOCAL lock_timeout = '10s';
SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

CREATE TABLE public.validaciones_acuerdo_voluntariado (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    club_code text NOT NULL REFERENCES public.clubs(club_code) ON DELETE CASCADE,
    version text NOT NULL CHECK (version <> ''),
    validado boolean NOT NULL,
    actor_id text NOT NULL,
    actor_username text NOT NULL,
    registrado_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX validaciones_acuerdo_club_version_idx
    ON public.validaciones_acuerdo_voluntariado (club_code, version, id DESC);

ALTER TABLE public.validaciones_acuerdo_voluntariado OWNER TO postgres;
ALTER TABLE public.validaciones_acuerdo_voluntariado ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.validaciones_acuerdo_voluntariado
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON SEQUENCE public.validaciones_acuerdo_voluntariado_id_seq
    FROM PUBLIC, anon, authenticated, service_role;

-- NULL en p_validado significa consulta. true/false registra el cambio.
-- Solo el backend puede invocar esta RPC. Se verifica de nuevo el líder activo,
-- su pertenencia al club y la versión; no se confía en un club aportado por el cliente.
CREATE FUNCTION public.gestionar_validacion_acuerdo_voluntariado(
    p_solicitante text,
    p_club_code text,
    p_version text,
    p_validado boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor public.users%ROWTYPE;
    v_evento public.validaciones_acuerdo_voluntariado%ROWTYPE;
BEGIN
    IF p_version IS DISTINCT FROM '2026-12-22-v1' THEN
        RAISE EXCEPTION 'Version del acuerdo no valida' USING ERRCODE = '22023';
    END IF;

    -- Mismo cerrojo de escritura que las operaciones de usuarios existentes.
    IF p_validado IS NOT NULL THEN
        PERFORM pg_catalog.pg_advisory_xact_lock(20261125, 1);
    END IF;
    SELECT u.* INTO v_actor FROM public.users u
      WHERE u.username = p_solicitante
      FOR SHARE;
    IF NOT FOUND
      OR v_actor.active IS DISTINCT FROM true
      OR v_actor.left_at IS NOT NULL
      OR v_actor.role IS DISTINCT FROM 'lider'
      OR v_actor.club_code IS NULL
      OR pg_catalog.btrim(v_actor.club_code) = ''
      OR pg_catalog.lower(v_actor.username) = 'superadmin'
      OR pg_catalog.upper(pg_catalog.btrim(v_actor.club_code)) = 'SUPERADMIN'
      OR v_actor.club_code IS DISTINCT FROM p_club_code THEN
        RAISE EXCEPTION 'Lider no autorizado' USING ERRCODE = '42501';
    END IF;

    -- Impide la eliminación concurrente del club durante la operación.
    PERFORM 1 FROM public.clubs c WHERE c.club_code = v_actor.club_code FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Club no autorizado' USING ERRCODE = '42501';
    END IF;

    SELECT e.* INTO v_evento
      FROM public.validaciones_acuerdo_voluntariado e
      WHERE e.club_code = v_actor.club_code AND e.version = p_version
      ORDER BY e.id DESC LIMIT 1;

    IF p_validado IS NOT NULL AND p_validado IS DISTINCT FROM
        COALESCE(v_evento.validado, false) THEN
        INSERT INTO public.validaciones_acuerdo_voluntariado
            (club_code, version, validado, actor_id, actor_username)
        VALUES (v_actor.club_code, p_version, p_validado, v_actor.storage_key, v_actor.username)
        RETURNING * INTO v_evento;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'version', p_version,
        'validado', COALESCE(v_evento.validado, false),
        'registradoAt', v_evento.registrado_at
    );
END;
$function$;
ALTER FUNCTION public.gestionar_validacion_acuerdo_voluntariado(text,text,text,boolean)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.gestionar_validacion_acuerdo_voluntariado(text,text,text,boolean)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.gestionar_validacion_acuerdo_voluntariado(text,text,text,boolean)
    TO service_role;
COMMIT;
SELECT 'PASS: Validacion del acuerdo instalada; inicialmente bloqueada en todos los clubes' AS resultado;
