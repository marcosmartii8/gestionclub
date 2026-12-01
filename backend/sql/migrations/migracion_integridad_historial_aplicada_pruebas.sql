BEGIN;

SELECT pg_catalog.pg_advisory_xact_lock(20261125, 1);

LOCK TABLE public.formularios,
           public.historial_correcciones
IN ACCESS EXCLUSIVE MODE;

-- Comprobaciones previas
DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.formularios
        WHERE month NOT BETWEEN 0 AND 11
    ) OR EXISTS (
        SELECT 1
        FROM public.historial_correcciones
        WHERE month NOT BETWEEN 0 AND 11
    ) THEN
        RAISE EXCEPTION 'Existen meses incompatibles';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.historial_correcciones
        WHERE formulario_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Existen referencias nulas';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.historial_correcciones h
        JOIN public.formularios f
          ON f.id = h.formulario_id
        WHERE h.username IS DISTINCT FROM f.username
           OR h.year IS DISTINCT FROM f.year
           OR h.month IS DISTINCT FROM f.month
    ) THEN
        RAISE EXCEPTION 'Existen referencias incoherentes';
    END IF;
    IF (
        SELECT COUNT(*)
        FROM public.historial_correcciones h
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.formularios f
            WHERE f.id = h.formulario_id
        )
    ) <> 21 THEN
        RAISE EXCEPTION 'Ha cambiado el numero de correcciones huerfanas';
    END IF;
END;
$$;

-- Eliminar exclusivamente correcciones huerfanas
DELETE FROM public.historial_correcciones h
WHERE NOT EXISTS (
    SELECT 1
    FROM public.formularios f
    WHERE f.id = h.formulario_id
);

-- Corregir meses de formularios
ALTER TABLE public.formularios
DROP CONSTRAINT formularios_month_check;

ALTER TABLE public.formularios
ADD CONSTRAINT formularios_month_check
CHECK (month BETWEEN 0 AND 11);

-- Corregir meses del historial
ALTER TABLE public.historial_correcciones
DROP CONSTRAINT historial_correcciones_month_check;

ALTER TABLE public.historial_correcciones
ADD CONSTRAINT historial_correcciones_month_check
CHECK (month BETWEEN 0 AND 11);

-- Impedir referencias nulas
ALTER TABLE public.historial_correcciones
ALTER COLUMN formulario_id SET NOT NULL;

-- Garantizar integridad referencial
ALTER TABLE public.historial_correcciones
ADD CONSTRAINT historial_correcciones_formulario_id_fkey
FOREIGN KEY (formulario_id)
REFERENCES public.formularios(id)
ON DELETE CASCADE;

-- Optimizar consultas y eliminaciones
CREATE INDEX idx_historial_correcciones_formulario_id
ON public.historial_correcciones(formulario_id);

COMMIT;
