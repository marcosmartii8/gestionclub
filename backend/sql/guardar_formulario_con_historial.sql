-- GestDeVol 2.0
-- Guardado transaccional de liquidaciones e historial
-- Ejecutar únicamente después de revisar la función completa.

CREATE OR REPLACE FUNCTION public.guardar_formulario_con_historial(
    p_formulario JSONB,
    p_desplazamientos JSONB,
    p_gastos_transporte JSONB,
    p_gastos_dietas JSONB,
    p_modificado_por TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_formulario_id BIGINT;
    v_formulario_anterior JSONB;
    v_datos_anteriores JSONB;
    v_datos_nuevos JSONB;
    v_hay_correcciones BOOLEAN := FALSE;
    v_resultado JSONB;
BEGIN
    -- Evitar guardados simultáneos de la misma liquidación
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            (p_formulario->>'username') || ':' ||
            (p_formulario->>'year') || ':' ||
            (p_formulario->>'month'),
            0
        )
    );
    -- Recuperar y bloquear el formulario anterior
    SELECT to_jsonb(f)
    INTO v_formulario_anterior
    FROM public.formularios AS f
    WHERE f.username = p_formulario->>'username'
      AND f.year = (p_formulario->>'year')::INTEGER
      AND f.month = (p_formulario->>'month')::INTEGER
    FOR UPDATE;
       -- Recuperar el estado anterior de la liquidación
    IF v_formulario_anterior IS NOT NULL THEN
        SELECT jsonb_build_object(
            'asistencia', f.asistencia,
            'semanas', f.semanas,
            'residence_address', f.residence_address,
            'residence_km', f.residence_km,
            'completado', f.completado,
            'desplazamientos', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'fecha', d.fecha,
                    'localidad', d.localidad,
                    'lugar', d.lugar,
                    'km', d.km
                ))
                FROM public.desplazamientos d
                WHERE d.formulario_id = f.id
            ), '[]'::jsonb),
            'gastos_transporte', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'fecha', g.fecha,
                    'concepto', g.concepto,
                    'importe', g.importe,
                    'archivo', g.archivo
                ))
                FROM public.gastos_transporte g
                WHERE g.formulario_id = f.id
            ), '[]'::jsonb),
            'gastos_dietas', COALESCE((
                SELECT jsonb_agg(jsonb_build_object(
                    'fecha', g.fecha,
                    'concepto', g.concepto,
                    'importe', g.importe,
                    'archivo', g.archivo
                ))
                FROM public.gastos_dietas g
                WHERE g.formulario_id = f.id
            ), '[]'::jsonb)
        )
        INTO v_datos_anteriores
        FROM public.formularios f
        WHERE f.id = (v_formulario_anterior->>'id')::BIGINT;
    END IF;
        -- Crear o actualizar el formulario
    INSERT INTO public.formularios (
        username,
        year,
        month,
        asistencia,
        semanas,
        residence_address,
        residence_km,
        completado,
        completado_at,
        completado_by,
        desplazamientos,
        gastos_transporte,
        gastos_dietas,
        updated_at
    )
    VALUES (
        p_formulario->>'username',
        (p_formulario->>'year')::INTEGER,
        (p_formulario->>'month')::INTEGER,
        (p_formulario->>'asistencia')::INTEGER,
        (p_formulario->>'semanas')::INTEGER,
        p_formulario->>'residence_address',
        (p_formulario->>'residence_km')::INTEGER,
        (p_formulario->>'completado')::BOOLEAN,
        (p_formulario->>'completado_at')::TIMESTAMPTZ,
        p_formulario->>'completado_by',
        '[]'::JSONB,
        '[]'::JSONB,
        '[]'::JSONB,
        NOW()
    )
    ON CONFLICT (username, year, month)
    DO UPDATE SET
        asistencia = EXCLUDED.asistencia,
        semanas = EXCLUDED.semanas,
        residence_address = EXCLUDED.residence_address,
        residence_km = EXCLUDED.residence_km,
        completado = EXCLUDED.completado,
        completado_at = EXCLUDED.completado_at,
        completado_by = EXCLUDED.completado_by,
        desplazamientos = '[]'::JSONB,
        gastos_transporte = '[]'::JSONB,
        gastos_dietas = '[]'::JSONB,
        updated_at = NOW()
    RETURNING id INTO v_formulario_id;
    -- Sustituir los desplazamientos de la liquidación
    DELETE FROM public.desplazamientos
    WHERE formulario_id = v_formulario_id;

    -- Insertar los desplazamientos actualizados
    INSERT INTO public.desplazamientos (
        formulario_id,
        fecha,
        localidad,
        lugar,
        km,
        created_at
    )
    SELECT
        v_formulario_id,
        d.fecha,
        COALESCE(d.localidad, ''),
        COALESCE(d.lugar, ''),
        COALESCE(d.km, 0),
        NOW()
    FROM jsonb_to_recordset(
        COALESCE(p_desplazamientos, '[]'::jsonb)
    ) AS d(
        fecha DATE,
        localidad TEXT,
        lugar TEXT,
        km NUMERIC
    );
    -- Sustituir los gastos de transporte
    DELETE FROM public.gastos_transporte
    WHERE formulario_id = v_formulario_id;

    -- Insertar los gastos de transporte actualizados
    INSERT INTO public.gastos_transporte (
        formulario_id,
        fecha,
        concepto,
        importe,
        archivo,
        created_at
    )
    SELECT
        v_formulario_id,
        g.fecha,
        COALESCE(g.concepto, ''),
        COALESCE(g.importe, 0),
        g.archivo,
        NOW()
    FROM jsonb_to_recordset(
        COALESCE(p_gastos_transporte, '[]'::jsonb)
    ) AS g(
        fecha DATE,
        concepto TEXT,
        importe NUMERIC,
        archivo TEXT
    );
    -- Sustituir los gastos de dietas
    DELETE FROM public.gastos_dietas
    WHERE formulario_id = v_formulario_id;

    -- Insertar los gastos de dietas actualizados
    INSERT INTO public.gastos_dietas (
        formulario_id,
        fecha,
        concepto,
        importe,
        archivo,
        created_at
    )
    SELECT
        v_formulario_id,
        g.fecha,
        COALESCE(g.concepto, ''),
        COALESCE(g.importe, 0),
        g.archivo,
        NOW()
    FROM jsonb_to_recordset(
        COALESCE(p_gastos_dietas, '[]'::jsonb)
    ) AS g(
        fecha DATE,
        concepto TEXT,
        importe NUMERIC,
        archivo TEXT
    );
    -- Preparar el estado nuevo para el historial
    SELECT jsonb_build_object(
        'asistencia', f.asistencia,
        'semanas', f.semanas,
        'residence_address', f.residence_address,
        'residence_km', f.residence_km,
        'completado', f.completado,
        'desplazamientos', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'fecha', d.fecha,
        'localidad', d.localidad,
        'lugar', d.lugar,
        'km', d.km
    ))
    FROM public.desplazamientos d
    WHERE d.formulario_id = f.id
), '[]'::jsonb),

'gastos_transporte', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'fecha', g.fecha,
        'concepto', g.concepto,
        'importe', g.importe,
        'archivo', g.archivo
    ))
    FROM public.gastos_transporte g
    WHERE g.formulario_id = f.id
), '[]'::jsonb),

'gastos_dietas', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'fecha', g.fecha,
        'concepto', g.concepto,
        'importe', g.importe,
        'archivo', g.archivo
    ))
    FROM public.gastos_dietas g
    WHERE g.formulario_id = f.id
), '[]'::jsonb)
    )
    INTO v_datos_nuevos
    FROM public.formularios f
    WHERE f.id = v_formulario_id;
        -- Comparar los datos generales y los registros,
    -- independientemente del orden de las listas
    SELECT
        v_datos_anteriores IS NOT NULL
        AND (
            (v_datos_anteriores - 'desplazamientos'
                                 - 'gastos_transporte'
                                 - 'gastos_dietas')
            IS DISTINCT FROM
            (v_datos_nuevos - 'desplazamientos'
                            - 'gastos_transporte'
                            - 'gastos_dietas')

            OR (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_anteriores->'desplazamientos'
                ) AS x(valor)
            ) IS DISTINCT FROM (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_nuevos->'desplazamientos'
                ) AS x(valor)
            )

            OR (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_anteriores->'gastos_transporte'
                ) AS x(valor)
            ) IS DISTINCT FROM (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_nuevos->'gastos_transporte'
                ) AS x(valor)
            )

            OR (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_anteriores->'gastos_dietas'
                ) AS x(valor)
            ) IS DISTINCT FROM (
                SELECT COALESCE(
                    jsonb_agg(x.valor ORDER BY x.valor::text),
                    '[]'::jsonb
                )
                FROM jsonb_array_elements(
                    v_datos_nuevos->'gastos_dietas'
                ) AS x(valor)
            )
        )
    INTO v_hay_correcciones;
    -- Registrar únicamente las modificaciones reales
    IF v_hay_correcciones THEN
        INSERT INTO public.historial_correcciones (
            formulario_id,
            username,
            year,
            month,
            modificado_por,
            datos_anteriores,
            datos_nuevos,
            estado
        )
        VALUES (
            v_formulario_id,
            p_formulario->>'username',
            (p_formulario->>'year')::INTEGER,
            (p_formulario->>'month')::INTEGER,
            p_modificado_por,
            v_datos_anteriores,
            v_datos_nuevos,
            'pendiente'
        );
    END IF;
    -- Preparar el resultado del guardado
    v_resultado := jsonb_build_object(
        'id', v_formulario_id,
        'correccion_registrada', v_hay_correcciones,
        'formulario', v_datos_nuevos
    );
    RETURN v_resultado;
END;
$$;
-- Seguridad: impedir la ejecución desde clientes públicos
REVOKE ALL ON FUNCTION public.guardar_formulario_con_historial(
    JSONB, JSONB, JSONB, JSONB, TEXT
) FROM PUBLIC, anon, authenticated;

-- Permitir la ejecución únicamente desde el backend
GRANT EXECUTE ON FUNCTION public.guardar_formulario_con_historial(
    JSONB, JSONB, JSONB, JSONB, TEXT
) TO service_role;
