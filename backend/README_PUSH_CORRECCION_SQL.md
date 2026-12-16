# Corrección SQL Push — revisión 3

Reemplaza únicamente las dos migraciones SQL de push_gestdevol_compatible_produccion.zip.
El backend JavaScript y la prueba SQL anterior no cambian.

Motivos: error 42P01 relativo a push_antes y error 42703 causado por el
conflicto entre la variable de columna y el alias pg_attribute a.
Se diferencian los nombres de variable y los alias de las claves foráneas. Se elimina la tabla temporal y se guarda
la huella de las tres tablas en variables locales de un único bloque DO atómico.
El resumen se obtiene mediante sql/migrations/tests/verificar_estructura_push.sql
en una consulta independiente de lectura. El aviso PASS sólo se emite si las
huellas de todos los registros coinciden. No se eliminan registros existentes.
La fase 1 es repetible si se encuentra el esquema compatible y sus restricciones.

Extraer sobre gestionclub y ejecutar primero migracion_push_estructura_compatible.sql
completo, en el proyecto SUPABASE DE PRUEBAS emmhwmlnetmjrxuslicd.
No ejecutar fase 2 hasta revisar el resultado de fase 1. No ejecutar en producción.
Los 14 tests JS ya superados siguen vigentes. Las migraciones corregidas requieren
verificación en PostgreSQL/Supabase real; no ejecutadas desde este entorno.
