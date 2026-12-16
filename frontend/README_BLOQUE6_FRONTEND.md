# Bloque 6 — Integración frontend de firmas autorizadas

Base: commit ab55361 de la rama desarrollo-gestdevol-2.0 (backend revisión 3).
Este paquete contiene nueve archivos completos de frontend (tres nuevos, seis
modificados) y este documento. No sustituir la carpeta frontend entera: extraer
el ZIP en la raíz del repositorio para añadir/sobrescribir solo esos archivos.

## Funcionalidad

- Menú Firmas autorizadas: solo líder de un club ordinario. La página también
  valida la sesión y la autorización del servidor. El administrador, voluntario
  y superadministrador no tienen acceso.
- Consulta de firma vigente e historial paginado, selección y vista previa local
  de PNG/JPEG (2 MB), referencia de autorización y confirmación expresa; subida
  y vinculación separadas. Al sustituir, se exige la versión vigente esperada.
  Los conflictos se muestran y actualizan la información sin reintentar.
- Revocación con motivo y confirmación. La imagen se elimina posteriormente por
  el proceso seguro del backend. La interfaz no descarga la firma privada.
- En Hojas, PDF individual con firma autorizada: se solicita al backend con
  el ID real del formulario. Solo el líder de su propio club puede solicitarlo.
  El formulario debe estar completado y el servidor verifica las correcciones,
  la firma vigente y registra el hash. Si el servidor devuelve 409 indicando
  firma manual, el PDF manual sigue disponible. El voluntario firma a mano.
- Se conserva la generación manual original, tanto individual como por lotes.
  La firma de acuerdos de voluntariado permanece desactivada hasta revisión
  jurídica. No se altera el backend, las RPC, los buckets ni los datos.

## Verificación realizada

- Sintaxis de los cuatro JavaScript: node --check.
- 16 comprobaciones de interacción de interfaz con Chromium y API simulada:
  navegación y consultas, validación de tamaño, vista previa, confirmación,
  registro, sustitución, conflicto, revocación, paginación, móvil, descarga PDF
  firmado, rechazo 409 y PDF manual, formulario pendiente, denegación de tres
  roles, 403 del servidor y falta de datos del presidente.
- Inspección visual de escritorio y móvil. No equivale a una prueba contra
  Supabase real; el usuario debe verificar la integración local.
- La descarga masiva manual conserva el código original; no se ha probado
  nuevamente con JSZip y datos reales en esta entrega.

## Pruebas que quedan en el entorno de desarrollo

1. Confirmar que .env apunta a Supabase de pruebas y que los cron de limpieza
   y notificaciones están desactivados. Arrancar el backend de la rama desde
   la carpeta backend válida, en el puerto 3000.
2. Iniciar sesión con lider_prueba_a. Abrir Firmas autorizadas y verificar
   la firma vigente e historial del CLUB_A. CLUB_B no debe ver esos registros.
3. En Hojas, seleccionar voluntario_rename_625, noviembre 2026 (formulario 151).
   Descargar PDF con firma autorizada, comparar cálculo (145,85 euros),
   diseño y firma, comprobar el hash en historial_uso_firmas.
4. Seleccionar diciembre 2026 (formulario 93, pendiente); verificar que no
   permita firma automática y que la opción manual se mantenga.
5. Con autorizaciones e imágenes ficticias, probar registro, sustitución y
   revocación desde la interfaz, además de acceso directo denegado para los
   otros roles. Verificar los resultados en SQL. Probar también el lote manual.
6. Verificar en móvil, comprobar diff y hacer commit local específico de
   frontend. No añadir copias .env, temporales ni artefactos de pruebas.
7. No desplegar en producción hasta completar toda la regresión y las
   verificaciones previstas.
