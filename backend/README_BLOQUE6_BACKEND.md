# Bloque 6 — Integración backend de firmas autorizadas

## Contenido

- `src/server.js`: integra el módulo de firmas y el programador de limpieza opcional.
- `src/firmas.js`: endpoints de gestión de firma, generación de hoja de gastos firmada y limpieza mediante Storage API.
- `src/firmas.test.js`: pruebas locales de normalización de imagen y generación PDF.
- `package.json` y `package-lock.json`: dependencias instaladas y override de minimatch ya comprobado en el entorno del proyecto.

## Reglas aplicadas

- Gestión de firmas exclusivamente por usuarios activos con rol `lider` de un club ordinario.
- No se permite al rol `administrador` ni a `superadmin` gestionar firmas.
- La imagen se valida por contenido con Sharp, se normaliza y se almacena en el bucket privado `firmas-presidentes`.
- El registro, confirmación, vinculación, revocación y autorización de uso se realizan mediante las RPC de la migración del bloque 6.
- La autorización automática del acuerdo de voluntariado permanece desactivada (`autoriza_acuerdos = false`) hasta la revisión jurídica.
- La generación automática de hoja de gastos solo se entrega si la RPC de autorización confirma que el formulario está completado, no tiene correcciones pendientes y existe una firma vigente que autoriza hojas de gastos. Si la RPC devuelve `MANUAL`, el endpoint devuelve HTTP 409 y no crea un PDF firmado.
- El hash SHA-256 del PDF se registra mediante `finalizar_uso_firma_hoja_seguro`; si el estado cambió durante la generación, el PDF no se entrega.
- La limpieza elimina objetos exclusivamente mediante Supabase Storage API; no se ejecuta DELETE directo sobre `storage.objects`.

## Endpoints

- `POST /api/firmas/subidas` — multipart, campo `firma`.
- `POST /api/firmas/vincular` — JSON: `operacionId`, `evidencia`, `firmaAnteriorEsperada` (UUID o `null`).
- `GET /api/firmas/vigente`.
- `GET /api/firmas/historial?limit=50&offset=0`.
- `POST /api/firmas/revocar` — JSON: `firmaId`, `motivo`.
- `GET /api/formularios/:formularioId/hoja-gastos-firmada` — descarga PDF si la RPC lo autoriza.

Todas las rutas requieren el JWT habitual del backend. La gestión de firma y la generación automática de PDF son exclusivas del líder.

## Limpieza programada

La limpieza queda desactivada por defecto. Activarla únicamente después de validar el flujo en Supabase de pruebas, estableciendo `ENABLE_SIGNATURE_CLEANUP=true`. Se ejecuta cada hora y utiliza las RPC de reserva/finalización y la API de Storage.

## Pruebas locales

Desde `backend`:

```powershell
node --test src/firmas.test.js
node --check src/server.js
node --check src/firmas.js
npm audit
```

## Importante

Esta entrega no modifica la interfaz frontend. La pantalla de configuración de firma y el botón de descarga del PDF firmado deberán integrarse en una fase frontend posterior. No desplegar en producción sin completar pruebas de integración con Supabase de pruebas.

## Revisión 2
- El PDF usa exclusivamente `authorization.datos`, sin volver a leer tablas.
- Validación de identificadores y rutas de Storage; limpieza pendiente separada de eliminaciones confirmadas.
- Confirmación de revocación y cierre fallido; espacio para firma manual del voluntario y filas de texto multilínea.
- Pruebas nuevas de captura autorizada. Ejecutar `npm ci` y `node --test src/firmas.test.js` en la copia de revisión. Sintaxis comprobada; ejecución de pruebas pendiente (dependencias no disponibles en caché del entorno de preparación).
- Pendiente contrastar importes y presentación con el PDF original, y pruebas HTTP/Storage reales. No desplegar todavía.

## Revisión 3 — Hoja firmada con la plantilla original

- El diseño de la descarga firmada reproduce la hoja individual de `frontend/js/hojas.js`: A4, encabezado centrado, cajas de datos y recorrido, tablas de desplazamientos/transporte/dietas, bloque semanal, total rosa y firmas en paralelo.
- La imagen de firma del presidente se dibuja únicamente en el lado izquierdo de la hoja; el solicitante conserva el espacio de firma manual a la derecha.
- Mantiene la captura autorizada y el registro de la huella SHA-256 del documento definitivo. No cambia ninguna ruta, RPC, permiso, limpieza programada ni dependencia. No requiere migraciones SQL adicionales.
- Los redondeos y el importe semanal aplicado siguen la plantilla individual original. Se conserva el rótulo `CIF` de la plantilla (el valor utilizado sigue siendo el código del club, no un NIF fiscal verificado).
- Se adaptan los textos largos y se repiten los encabezados de tablas cuando hay saltos de página. Para documentos con varias páginas se mantiene una cabecera legible en lugar de reducirla innecesariamente.
- Validación local de revisión 3: 10 pruebas unitarias correctas y comprobación de sintaxis de ambos módulos. Se inspeccionaron una vista previa de una página con total 145,85 euros y un ejemplo multipágina.
- Pendiente: repetir la descarga autenticada del formulario 151 en el servidor local conectado exclusivamente al proyecto Supabase de pruebas; verificar visualmente el PDF y comparar su nuevo SHA-256 con `historial_uso_firmas`. La vista previa se ha generado con datos y firma ficticios; no es una descarga autenticada.

La revisión 3 reemplaza únicamente `src/firmas.js`, `src/firmas.test.js` y este README respecto a la revisión 2. El ZIP incluye también los cuatro archivos completos e inalterados del backend anterior. No contiene `.env`, credenciales ni `node_modules`. No desplegar en producción todavía.
