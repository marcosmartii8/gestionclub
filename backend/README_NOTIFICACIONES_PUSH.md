# GestDeVol 2.0 — compatibilidad Push con producción

## Alcance e instalación segura

Este paquete **sustituye completamente la propuesta revision_final_push_gestdevol.zip**.
La auditoría inicial de pruebas mostraba tablas ausentes, pero producción ya tiene
tres tablas Push. No sustituirlas por tablas nuevas con UUID.

Producción (auditoría aportada, no acceso directo): 4 clubes, 74 usuarios con
contraseñas bcrypt, 220 formularios, 186 archivos Storage, 3 suscripciones Push
(2 protegidas y 1 antigua sin hash), 1 registro de recordatorio y 0 desafíos de
transferencia. No hay suscripciones sin usuario ni de otro club.

El ZIP contiene los archivos backend completos afectados, dos migraciones y
una prueba SQL con rollback. No incluye .env, claves VAPID, hashes de usuarios,
tokens, hashes de dispositivos, datos reales, cambios frontend ni dependencias.

1. Confirmar rama desarrollo-gestdevol-2.0 y hash SHA-256 de server.js normalizado LF:
   - base previa: 2968b6c01ce3f90cd722d37faadb0dc9fc5787635b0f747e154364658f870a7c
   - propuesta Push anterior: 7c5c3728a0ba7c0dc3ef71b67dc14f4e9f4658ae5b6340ad344da340745e0bea
   Si es otro, no sobrescribir: revisar el diff contra la versión local.
2. Extraer el ZIP en la raíz gestionclub. No usar git add . ni git add -A.
3. En Supabase DE PRUEBAS (emmhwmlnetmjrxuslicd), ejecutar primero
   sql/migrations/migracion_push_estructura_compatible.sql.
   Si el entorno está vacío, crea el esquema con bigint identity y desafío UUID.
   Si existe el esquema real auditado, conserva las filas y añade la FK simple
   validada que exige la RPC de borrado seguro. Un esquema parcial, incompatible
   o con huérfanos se rechaza; no intentar corregirlo mediante borrados.
4. Si las migraciones anteriores de usuarios ya están instaladas (como en el
   proyecto de pruebas), ejecutar después sql/migrations/migracion_notificaciones_push.sql.
   Si se prepara una copia de producción desde la versión anterior, la primera
   fase debe preceder a la migración RPC de eliminación de usuarios; la fase 2
   debe ir después de las migraciones de usuarios. No aplicar el orden por fecha
   o nombre de archivo sin revisar el conjunto de migraciones.
5. Ejecutar sql/migrations/tests/pruebas_notificaciones_push_rollback.sql
   completa SOLO en el proyecto de pruebas. Usa cuentas ficticias ya existentes,
   el formulario completado del bloque 6 y el año 2099. No envía notificaciones.
   ROLLBACK restaura las filas y estados, pero las secuencias identity pueden
   avanzar (comportamiento normal de PostgreSQL).
6. Con Node 22 ejecutar node --check src/server.js, node --check src/push-seguro.js
   y node --test src/push-seguro.test.js src/firmas.test.js desde backend.
7. Arrancar solo contra el proyecto de pruebas con ENABLE_PUSH_REMINDERS=false,
   ENABLE_SIGNATURE_CLEANUP=false, ENABLE_TICKET_CLEANUP=false,
   ENABLE_SHIELD_CLEANUP=false. Validar activación, envío de prueba voluntario,
   desactivación, reactivación y aislamiento de cuentas con un dispositivo propio.
8. Repetir pruebas de eliminación y cambio de username, concurrencia de reservas
   y funcionamiento en navegadores. Ensayar todas las migraciones en una copia
   de producción con sus datos; verificar también los usuarios, formularios,
   cálculos económicos y archivos del sistema anterior.

## Compatibilidad y alcance de cambios

- Se conservan bigint GENERATED ALWAYS AS IDENTITY en las dos tablas existentes,
  UUID en desafíos, fechas, claves de dispositivo, endpoints y hashes antiguos.
  Los scripts comparan una huella de todos los campos de las tres tablas antes
  y después de su DDL dentro de cada transacción, sin exponer los valores.
- Se conserva el trigger de propietario inmutable y se prohíbe también cambiar el
  endpoint. Una fila protegida se actualiza sólo con el mismo propietario, club,
  claves y hash vigente. Una fila antigua sin hash continúa existiendo y sólo se
  protege al volver a vincular con las mismas claves. No se resetean secuencias.
- La primera fase conserva permisos de escritura del backend anterior para
  preparar la migración. No utilizar esta fase aislada como despliegue final.
  La segunda fase protege las RPC de registro y reserva mediante SECURITY DEFINER,
  search_path vacío y acceso service_role; RLS activado sin FORCE, sin políticas
  públicas. Se mantiene la tabla de desafíos y su acceso de backend.
- El log técnico no referencia users mediante FK por compatibilidad con el
  borrado seguro anterior. Tras un cambio FUTURO de nombre, club, rol o estado de
  la cuenta se desvincula el dispositivo y se eliminan desafíos asociados.
  Si el usuario cambia de nombre deberá activar Push de nuevo; para cambio
  directo de username se conserva la deduplicación del log. Al eliminar cuenta
  se elimina su log técnico. Es necesario probar las RPC reales de ciclo de vida.
- Se mantiene reserva atómica por username, club, año, mes (0–11) y día (25/28),
  sólo para voluntarios activos con dispositivo y formulario no completado.
  Los recordatorios fallidos/interrumpidos no se reenvían automáticamente.
  Un envío ya iniciado no se puede retirar por una modificación simultánea.
- Sólo se admiten dominios conocidos de Google, Mozilla, Apple y WNS. Validación
  en registro y envío. Si una suscripción histórica no cumple el formato, fase 2
  aborta SIN eliminarla: revisar el proveedor sin compartir su URL ni claves.
  Caducidad de notificaciones de 12 h y timeout de 10 s.
- No se introduce una purga temporal del log técnico de cuentas activas. Definir
  la retención antes de producción.
- Se mantienen los días 25 y 28, 10:00 Europe/Madrid y el cron apagado por defecto.
  Preservar el par VAPID real existente al desplegar: cambiar las claves puede
  impedir entregar las notificaciones ya suscritas.
- No se cambia login, contraseñas, datos de clubes, formularios, cálculos, firmas
  del presidente autorizadas ni la firma manual del voluntario.

## Validación de esta entrega

Node: 4 pruebas Push y 10 pruebas previas de firmas pasadas en local con datos
sintéticos y dobles de prueba. No se hicieron llamadas a Supabase ni envíos.
SQL: diseñado y revisado, 15 comprobaciones preparadas pero NO ejecutadas:
este entorno no dispone de PostgreSQL local. Queda por probar el esquema vacío,
el esquema con datos existentes, los flujos reales de usuario y Web Push.

No ejecutar en producción hasta disponer de copia de seguridad verificable,
ensayo en copia aislada (incluido Storage, que no se respalda sólo con una copia
SQL), plan de retorno y validación de regresión. Ninguna de estas migraciones
se ha ejecutado en producción desde esta conversación.
