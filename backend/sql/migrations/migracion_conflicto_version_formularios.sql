BEGIN;

DO $migration$
DECLARE
    v_definicion TEXT;
    v_fragmento TEXT;
    v_sustitucion TEXT;
    v_coincidencias INTEGER;
BEGIN
    SELECT pg_catalog.pg_get_functiondef(
        'public.guardar_formulario_con_historial(jsonb,jsonb,jsonb,jsonb,text)'::regprocedure
    )
    INTO v_definicion;

    v_fragmento := $old$USING ERRCODE = '40001';$old$;

    v_sustitucion := $new$USING ERRCODE = 'PT409';$new$;

    v_coincidencias := (
        length(v_definicion)
        - length(replace(v_definicion, v_fragmento, ''))
    ) / length(v_fragmento);

    IF v_coincidencias <> 1 THEN
        RAISE EXCEPTION
            'Se esperaba exactamente una coincidencia. Encontradas: %',
            v_coincidencias;
    END IF;

    IF strpos(
        v_definicion,
        'RAISE EXCEPTION ''Formulario obsoleto'''
    ) = 0 THEN
        RAISE EXCEPTION
            'No se encuentra el conflicto de version esperado';
    END IF;

    v_definicion := replace(
        v_definicion,
        v_fragmento,
        v_sustitucion
    );

    EXECUTE v_definicion;
END;
$migration$;

COMMIT;