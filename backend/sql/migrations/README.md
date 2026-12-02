# GestDeVol 2.0: migraciones de seguridad e integridad

Este directorio conserva las versiones seleccionadas para los bloques 1 y 2,
validadas en el entorno GestDeVol-Pruebas. No es una instruccion para volver a
ejecutarlas sobre una base que ya las tenga instaladas. Antes de aplicar nada,
contrastar cada objeto y permiso con el estado real de la base y disponer de un
respaldo verificado. No usar este conjunto contra produccion sin una revision y
un procedimiento de despliegue propios.

## Orden y fases

Aplicar una sola vez, respetando dependencias. Detener el backend y cualquier
otro escritor local, y mantener desactivados los programadores opcionales
durante los cambios de esquema, la creacion de indices y los preflights.

1. **Compatibilidad de esquema y normalizacion**
   - `migracion_campos_usuarios.sql` (solo si faltan las columnas y la
     restriccion de `km`; no es idempotente).
   - `rpc_normalizar_ruta_storage.sql.sql`.
   - `migracion_integridad_usuarios_clubes.sql` (FK y restricciones base; esta
     fase concede temporalmente INSERT a `service_role`).
   - `migracion_integridad_historial_aplicada_pruebas.sql` es una migracion
     historica especifica del entorno de pruebas. Su preflight exige exactamente
     21 correcciones huerfanas. Ya aplicada en GestDeVol-Pruebas: no volver a
     ejecutarla ni usarla como migracion generica.
2. **Clubes y escudos**
   - `migracion_integridad_clubes.sql`.
   - `migracion_inmutabilidad_codigo_club.sql`.
   - `migracion_codigos_clubes_retirados.sql`.
   - `migracion_operaciones_escudos.sql`.
   - `migracion_rpc_escudos_bloqueo_compartido.sql`.
   - `migracion_rpc_limpieza_escudos.sql`.
   - `migracion_rpc_eliminar_club_seguro.sql`.
3. **Usuarios, formularios y justificantes**
   - `migracion_integridad_eliminacion_usuarios.sql` (requiere el normalizador
     y las tablas/relaciones existentes; aborta ante inconsistencias).
   - `rpc_eliminar_formulario_seguro.sql`.
   - `rpc_registrar_caducidad_justificante.sql`.
   - `migracion_rpc_eliminacion_usuarios.sql`.
   - `migracion_rpc_crear_usuario_seguro.sql`.
   - `migracion_corregir_guardado_concurrente.sql`.
4. **Despliegue por fases**
   - Reiniciar el backend actualizado y completar la prueba inicial de
     integracion mientras el INSERT directo de `service_role` sigue permitido.
   - Solo tras superar esa prueba, aplicar
     `migracion_revocar_insert_directo_usuarios.sql`.
   - Ejecutar las pruebas SQL de `tests/` y las pruebas HTTP/concurrencia
     definitivas en el entorno de pruebas.

Las RPC de creacion de usuarios y las operaciones de clubes coordinan los
bloqueos advisory en orden `(20261127, 2)` y despues `(20261125, 1)`. No
reordenar esos bloqueos ni ejecutar migraciones mientras haya escritores
concurrentes. La revocacion de INSERT es la ultima migracion: no hay fallback
de backend a INSERT directo.

## Variantes sustituidas o no ejecutables

- Las versiones independientes `migracion_rpc_confirmar_escudo_seguro.sql` y
  `migracion_rpc_desvincular_escudo_seguro.sql` no usan la coordinacion
  compartida; quedan sustituidas por
  `migracion_rpc_escudos_bloqueo_compartido.sql`.
- `rpc_guardar_formulario_caducidad.sql` y
  `rpc_completar_formulario_seguro.sql.sql` son definiciones anteriores.
  Las definiciones transaccionales vigentes estan en
  `migracion_rpc_eliminacion_usuarios.sql`, con la correccion posterior de
  `migracion_corregir_guardado_concurrente.sql`.
- `migracion_integridad_historial.sql` es otra variante local. No combinarla
  con `migracion_integridad_historial_aplicada_pruebas.sql`.
  `migracion_integridad_historial_prueba.sql` es una prueba con ROLLBACK, no una
  migracion de despliegue.
- No ejecutar respaldos SQL, propuestas, diagnosticos ni scripts de prueba
  HTTP/concurrencia guardados en Descargas como si fueran migraciones.

## Bloque 3: formularios e historial

Aplicar despues de las migraciones validadas de los bloques 1 y 2 y de
`migracion_corregir_guardado_concurrente.sql`. La migracion sustituye las RPC
instaladas de guardado y completado; su preflight aborta si sus definiciones,
permisos o configuracion no coinciden con lo esperado.

1. Detener el backend y los demas escritores; confirmar que no quedan
   transacciones concurrentes.
2. Aplicar una sola vez `migracion_bloque3_formularios_historial.sql`.
3. Desplegar conjuntamente el backend y el frontend actualizados, que envian
   y conservan la version del formulario.
4. Ejecutar `tests/pruebas_bloque3_formularios_rollback.sql` en
   GestDeVol-Pruebas y confirmar su resultado explicito y el `ROLLBACK`.
5. Completar las pruebas funcionales y de concurrencia en GestDeVol-Pruebas.

No ejecutar esta migracion durante escrituras concurrentes, ni volver a
aplicarla sobre una base donde ya se haya instalado. El archivo de pruebas usa
fixtures transaccionales y debe terminar siempre en `ROLLBACK`. Este orden
documenta el despliegue validado en el entorno de pruebas; no autoriza su uso
en produccion.

## Bloque 4: justificantes y huérfanos

Aplicar después de las migraciones validadas del bloque 3 y de desplegar
conjuntamente el backend y el frontend actualizados.

1. Mantener desactivados los programadores opcionales.
2. Ejecutar una sola vez
   `migracion_bloque4_justificantes_huerfanos.sql`.
   La migración crea el seguimiento persistente, instala los triggers de
   referencia y sustituye las RPC de caducidad y eliminación de formularios
   por definiciones que usan `configuracion_storage_segura`.
3. Ejecutar `tests/pruebas_bloque4_justificantes_rollback.sql` en una única
   sesión y confirmar el `ROLLBACK`.
4. Reiniciar el backend con el programador diario habilitado solo si procede
   para el entorno.

RPC sustituidas en el bloque 4:

- `registrar_caducidad_justificante(text,bigint,text,text)`
- `eliminar_formulario_seguro(bigint)`

La migración conserva el periodo de caducidad de tres meses, el periodo de
gracia de 24 horas para archivos pendientes y las comprobaciones de rutas,
permisos, referencias y concurrencia. No concede privilegios DELETE adicionales
a `service_role`.

## Pruebas SQL

`tests/pruebas_eliminacion_usuarios_rollback.sql` y
`tests/pruebas_crear_usuario_seguro_rollback.sql` son pruebas transaccionales.
Ejecutarlas en una unica sesion con los privilegios de prueba indicados dentro
de cada archivo y confirmar el resultado explicito de exito. Ambas deben
terminar en ROLLBACK. No retirar ni debilitar sus aserciones para hacerlas pasar.

Los runners HTTP y de concurrencia usados para la validacion se conservaron
fuera del repositorio porque dependen de la configuracion, credenciales y
fixtures del entorno local. Los resultados funcionales previos no sustituyen
la verificacion del estado de una base destino antes de desplegar.

## Bloque 5: acuerdo de voluntariado

Aplicar después del bloque 4 y desplegar conjuntamente el backend y el
frontend actualizados.

1. Ejecutar una sola vez
   `migracion_bloque5_acuerdo_voluntariado.sql`.
   Añade los datos institucionales utilizados por el acuerdo sin duplicar
   `city` ni `postal_code` de usuarios.
2. Ejecutar `tests/pruebas_bloque5_acuerdo_voluntariado_rollback.sql` en una
   única sesión y confirmar el `ROLLBACK`.
3. Mantener desactivados los programadores opcionales durante el despliegue.
4. Validar que líder y superadministrador pueden editar únicamente los datos
   permitidos por su rol y que el acuerdo permanece bloqueado en producción
   mientras la cláusula quinta esté pendiente de revisión jurídica.
## Bloque 5.1: identidad Storage y cambio seguro de username

Aplicar despues de los bloques 1, 2, 3, 4 y de la migracion
del acuerdo de voluntariado.

Orden obligatorio de las nuevas migraciones:

1. migracion_identidad_storage_usuarios.sql
2. migracion_cambio_username_seguro.sql

Ambas migraciones se han aplicado y validado en GestDeVol-Pruebas.

### Identidad permanente de almacenamiento

- users.storage_key identifica permanentemente la ruta Storage.
- Se inicializa a partir del username original.
- No cambia cuando se modifica el username.
- No requiere mover ni renombrar los justificantes existentes.
- Las RPC y el backend utilizan storage_key para validar las rutas.

### Cambio seguro de username

- Solo el lider puede cambiar el username de administradores
  y voluntarios de su propio club.
- No se permite cambiar el username propio.
- Los usernames anteriores quedan reservados permanentemente.
- El cambio de username y contraseña debe realizarse por separado.
- Los formularios y las referencias de propietario se actualizan
  de forma transaccional.
- Se conservan los actores y datos historicos de auditoria.
- Las sesiones asociadas al username anterior dejan de ser validas
  en las rutas que verifican la identidad actual.
- Los datos personales solo pueden editarse desde el propio perfil.
- El cambio se bloquea si existen justificantes pendientes
  de procesar.

### Pruebas SQL

- tests/pruebas_identidad_storage_rollback.sql
- tests/pruebas_cambio_username_rollback.sql

Ejecutar exclusivamente en un entorno de pruebas compatible.
Ambos archivos deben finalizar con ROLLBACK.

Revisar los fixtures antes de repetir las pruebas, especialmente
si los usernames originales ya han sido modificados.

### Validaciones realizadas

- Cambio real de username.
- Conservacion de formularios, gastos y justificantes.
- Acceso con el nuevo username.
- Rechazo del acceso con el username anterior.
- Subida y descarga de justificantes despues del cambio.
- Descarga ZIP.
- Siete pruebas HTTP negativas de seguridad superadas.
- Bloqueo concurrente de la RPC en PostgreSQL.
- Registro de caducidad y cola de eliminacion con ROLLBACK.
- Cambio de contraseña y edicion del perfil personal.

### Requisitos antes del despliegue en produccion

- Realizar copias de seguridad de base de datos y Storage.
- Validar las migraciones sobre una copia aislada de produccion.
- Revisar referencias adicionales a users.username, incluyendo
  las tablas y funcionalidades de notificaciones Push.
- Revisar el alcance de la autorizacion interna de los triggers.
- Validar justificantes existentes antes de las migraciones.
- Validar la eliminacion fisica automatica de justificantes.
- Completar las pruebas de concurrencia HTTP.
- Detener los escritores y programadores durante la migracion.
- Desplegar conjuntamente el backend y frontend compatibles.

No volver a ejecutar migraciones ya aplicadas.
No ejecutar archivos de respaldo ni variantes duplicadas.

La validacion en GestDeVol-Pruebas no autoriza el despliegue
en produccion.