import { prepararDatosFormularioRPC } from './formulario-rpc.js';
import { ACUERDO_VERSION, puedeValidarAcuerdo, obtenerValidacionAcuerdo, registerAcuerdoValidacionRoutes } from './acuerdo-validacion.js';
import { registerFirmaRoutes, runFirmaCleanup } from './firmas.js';
import { esEndpointPushPermitido, enviarPushSeguro, listarVoluntariosPushPendientes } from './push-seguro.js';
import express from "express";
import cors from "cors";
import multer from "multer";
import path from "path";
import { fileURLToPath } from "url";
import { createClient } from '@supabase/supabase-js';
import bcrypt from 'bcryptjs';
import jwt from 'jsonwebtoken';
import dotenv from 'dotenv';
import webpush from 'web-push';
import cron from 'node-cron';
import fs from 'fs';
import crypto from 'node:crypto';
import { ZipArchive } from 'archiver';
import { rateLimit } from 'express-rate-limit';
function generarTokenRevocacionPush() {
  return crypto.randomBytes(32).toString('hex');
}

function calcularHashTokenRevocacionPush(token) {
  return crypto.createHash('sha256')
    .update(token)
    .digest('hex');
}
dotenv.config();
// ==========================================
// CONFIGURACIÓN DE NOTIFICACIONES WEB PUSH
// ==========================================

const VAPID_PUBLIC_KEY = process.env.VAPID_PUBLIC_KEY;
const VAPID_PRIVATE_KEY = process.env.VAPID_PRIVATE_KEY;

if (VAPID_PUBLIC_KEY && VAPID_PRIVATE_KEY) {
    webpush.setVapidDetails(
        'mailto:marcosmarticordoba@gmail.com',
        VAPID_PUBLIC_KEY,
        VAPID_PRIVATE_KEY
    );

    console.log('✓ Web Push configurado correctamente');
} else {
    console.warn('⚠ Web Push no configurado: faltan claves VAPID');
}

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const app = express();

// Railway termina el trafico HTTPS en su proxy HTTP; solo se confia en el salto inmediato.
// Mantener la confianza desactivada en local y si se configura un proxy TCP publico.
if (process.env.RAILWAY_SERVICE_ID && !process.env.RAILWAY_TCP_PROXY_DOMAIN) {
    app.set('trust proxy', 1);
    console.log('[Login] Proxy HTTP de Railway configurado (1 salto)');
}
// ==========================================
// PROTECCIÓN CONTRA FUERZA BRUTA EN LOGIN
// ==========================================

const loginLimiter = rateLimit({
    windowMs: 15 * 60 * 1000,
    limit: 10,
    standardHeaders: 'draft-8',
    legacyHeaders: false,
    skipSuccessfulRequests: true,
    message: {
        message: 'Demasiados intentos de inicio de sesión. Inténtalo de nuevo más tarde.'
    }
});
// Clave pública para suscripciones Web Push
app.get('/api/push/public-key', (req, res) => {
    if (!VAPID_PUBLIC_KEY || !VAPID_PRIVATE_KEY) {
        return res.status(503).json({
            error: 'Las notificaciones no están configuradas'
        });
    }

    res.json({
        publicKey: VAPID_PUBLIC_KEY
    });
});
const ticketUpload = multer({
  storage: multer.memoryStorage(),
  limits: {
    fileSize: 10 * 1024 * 1024
  },
  fileFilter: (req, file, callback) => {
    const allowedTypes = [
      'image/jpeg',
      'image/png',
      'image/gif',
      'image/webp',
      'application/pdf'
    ];

    if (!allowedTypes.includes(file.mimetype)) {
      return callback(new Error('Tipo de archivo no permitido'));
    }

    callback(null, true);
  }
});
const clubShieldUpload = multer({
  storage: multer.memoryStorage(),
  limits: {
    fileSize: 2 * 1024 * 1024
  },
  fileFilter: (req, file, callback) => {
    const allowedTypes = [
      'image/jpeg',
      'image/png',
      'image/webp'
    ];

    if (!allowedTypes.includes(file.mimetype)) {
      return callback(new Error('El escudo debe ser una imagen JPG, PNG o WebP'));
    }

    callback(null, true);
  }
});

const CLUB_ASSETS_BUCKET = 'club-assets';

function getClubShieldStoragePath(fileUrl, clubCode) {
  if (
    typeof fileUrl !== 'string' ||
    typeof clubCode !== 'string' ||
    !/^[a-zA-Z0-9_-]+$/.test(clubCode)
  ) {
    return null;
  }

  try {
    const url = new URL(fileUrl);
    const supabaseOrigin =
      new URL(process.env.SUPABASE_URL).origin;

    if (
      url.origin !== supabaseOrigin ||
      url.username ||
      url.password ||
      url.search ||
      url.hash
    ) {
      return null;
    }

    const marker =
      `/storage/v1/object/public/${CLUB_ASSETS_BUCKET}/`;

    if (!url.pathname.startsWith(marker)) {
      return null;
    }

    const filePath = decodeURIComponent(
      url.pathname.slice(marker.length)
    );

    const prefix = `shields/${clubCode}-`;

    if (!filePath.startsWith(prefix)) {
      return null;
    }

    const suffix = filePath.slice(prefix.length);

    const legacyPattern =
      /^\d{13}\.(jpg|png|webp)$/;

    const uuidPattern =
      /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$/i;

    if (
      !legacyPattern.test(suffix) &&
      !uuidPattern.test(suffix)
    ) {
      return null;
    }

    return filePath;

  } catch {
    return null;
  }
}

function isValidClubShield(file) {
  if (!file?.buffer || !file?.mimetype) {
    return false;
  }

  const buffer = file.buffer;

  switch (file.mimetype) {
    case 'image/jpeg':
      return (
        buffer.length >= 3 &&
        buffer[0] === 0xff &&
        buffer[1] === 0xd8 &&
        buffer[2] === 0xff
      );

    case 'image/png':
      return (
        buffer.length >= 8 &&
        buffer[0] === 0x89 &&
        buffer[1] === 0x50 &&
        buffer[2] === 0x4e &&
        buffer[3] === 0x47 &&
        buffer[4] === 0x0d &&
        buffer[5] === 0x0a &&
        buffer[6] === 0x1a &&
        buffer[7] === 0x0a
      );

    case 'image/webp':
      return (
        buffer.length >= 12 &&
        buffer.subarray(0, 4).toString('ascii') === 'RIFF' &&
        buffer.subarray(8, 12).toString('ascii') === 'WEBP'
      );

    default:
      return false;
  }
}
const TICKET_BUCKET = 'formularios-archivos';
function isValidTicketFile(file) {
  if (!file?.buffer || !file?.mimetype) {
    return false;
  }

  const buffer = file.buffer;

  switch (file.mimetype) {
    case 'application/pdf':
      return (
        buffer.length >= 5 &&
        buffer.subarray(0, 5).toString('ascii') === '%PDF-'
      );

    case 'image/jpeg':
      return (
        buffer.length >= 3 &&
        buffer[0] === 0xff &&
        buffer[1] === 0xd8 &&
        buffer[2] === 0xff
      );

    case 'image/png':
      return (
        buffer.length >= 8 &&
        buffer[0] === 0x89 &&
        buffer[1] === 0x50 &&
        buffer[2] === 0x4e &&
        buffer[3] === 0x47 &&
        buffer[4] === 0x0d &&
        buffer[5] === 0x0a &&
        buffer[6] === 0x1a &&
        buffer[7] === 0x0a
      );

    case 'image/gif':
      if (buffer.length < 6) return false;

      const gifHeader = buffer.subarray(0, 6).toString('ascii');
      return gifHeader === 'GIF87a' || gifHeader === 'GIF89a';

    case 'image/webp':
      return (
        buffer.length >= 12 &&
        buffer.subarray(0, 4).toString('ascii') === 'RIFF' &&
        buffer.subarray(8, 12).toString('ascii') === 'WEBP'
      );

    default:
      return false;
  }
}
function getTicketStoragePath(fileUrl) {
  if (!fileUrl || typeof fileUrl !== 'string') {
    return null;
  }

  try {
    const url = new URL(fileUrl);
    const supabaseOrigin = new URL(process.env.SUPABASE_URL).origin;

if (url.origin !== supabaseOrigin) {
  return null;
}
    const marker = `/storage/v1/object/public/${TICKET_BUCKET}/`;

    const markerIndex = url.pathname.indexOf(marker);

    if (markerIndex !== 0) {
  return null;
}

    const filePath = decodeURIComponent(
      url.pathname.slice(markerIndex + marker.length)
    );

    if (
  !filePath ||
  !filePath.startsWith('clubs/') ||
  filePath.includes('\\') ||
  filePath.split('/').some(
    part => !part || part === '.' || part === '..'
  )
) {
  return null;
}

return filePath;
  } catch {
    return null;
  }
}
async function cleanupExpiredTicketFiles() {
  const madridDateParts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Madrid',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit'
  }).formatToParts(new Date());

  const madridDate = Object.fromEntries(
    madridDateParts.map(({ type, value }) => [type, value])
  );

  // Seleccionar candidatos hasta el final del mes
  // correspondiente a tres meses atrás.
  const candidateDate = new Date(
    Date.UTC(
      Number(madridDate.year),
      Number(madridDate.month) - 3,
      0
    )
  );

  const cutoff = candidateDate.toISOString().slice(0, 10);

  const categories = [
    { table: 'gastos_transporte', category: 'transporte' },
    { table: 'gastos_dietas', category: 'dietas' }
  ];

  let registrados = 0;

  for (const { table, category } of categories) {
    let lastId = 0;

    while (true) {
      const { data: expenses, error: selectError } = await supabase
        .from(table)
        .select('id, archivo')
        .not('archivo', 'is', null)
        .lte('fecha', cutoff)
        .gt('id', lastId)
        .order('id', { ascending: true })
        .limit(100);

      if (selectError) throw selectError;

      if (!expenses || expenses.length === 0) break;

      for (const expense of expenses) {
        lastId = expense.id;

        const storagePath = getTicketStoragePath(expense.archivo);

        if (!storagePath) {
          console.error(
            `Ruta no válida: ${table} #${expense.id}`
          );
          continue;
        }

        const { data: registered, error: rpcError } = await supabase
          .rpc('registrar_caducidad_justificante', {
            p_categoria: category,
            p_gasto_id: expense.id,
            p_archivo: expense.archivo,
            p_storage_path: storagePath
          });

        if (rpcError) {
          logSafeError(
  `Error registrando caducidad ${table} #${expense.id}:`,
  rpcError
);
          continue;
        }

        if (registered === true) {
          registrados++;
        }
      }
    }
  }

  console.log(
    `[Caducidad] Justificantes registrados en cola: ${registrados}`
  );
}
async function processTicketDeletionQueue() {
  let lastId = 0;

  while (true) {
    const { data: pending, error: queueError } = await supabase
      .from('cola_eliminacion_justificantes')
      .select('id, storage_path, intentos')
      .is('eliminado_at', null)
      .gt('id', lastId)
      .order('id', { ascending: true })
      .limit(100);

    if (queueError) throw queueError;

    if (!pending || pending.length === 0) break;

    for (const item of pending) {
      lastId = item.id;

      const updateData = {
        intentos: (item.intentos || 0) + 1,
        ultimo_intento_at: new Date().toISOString(),
        ultimo_error: null
      };

      try {
        const path = item.storage_path;

        if (
          !/^clubs\/[a-z0-9_]+\/usuarios\/[a-z0-9_]+\/[0-9]{4}\/(0[1-9]|1[0-2])\/(transporte|dietas)\/[a-zA-Z0-9_.-]+$/.test(path)
          || path.split('/').some(
            part => part === '.' || part === '..'
          )
        ) {
          throw new Error('Ruta de Storage no válida');
        }

        // Comprobar que ningún gasto sigue utilizando el archivo.
        for (const table of [
          'gastos_transporte',
          'gastos_dietas'
        ]) {
          let lastExpenseId = 0;

          while (true) {
            const { data: references, error } = await supabase
              .from(table)
              .select('id, archivo')
              .not('archivo', 'is', null)
              .gt('id', lastExpenseId)
              .order('id', { ascending: true })
              .limit(100);

            if (error) throw error;

            if (!references || references.length === 0) break;

            if (references.some(
              expense =>
                getTicketStoragePath(expense.archivo) === path
            )) {
              throw new Error(
                'El justificante sigue referenciado por otro gasto'
              );
            }

            lastExpenseId = references[references.length - 1].id;
          }
        }

        // Eliminar únicamente cuando no existen referencias.
        const { error: storageError } = await supabase.storage
          .from(TICKET_BUCKET)
          .remove([path]);

        if (storageError) throw storageError;

        updateData.eliminado_at = new Date().toISOString();

        await supabase
          .from('archivos_justificantes_pendientes')
          .update({
            estado: 'eliminado',
            updated_at: new Date().toISOString()
          })
          .eq('storage_path', path);

        console.log(
          `[Caducidad] Archivo eliminado. Cola #${item.id}`
        );

      } catch (error) {
        updateData.ultimo_error = getSafeErrorCode(error);

        logSafeError(
  `[Caducidad] Error procesando cola #${item.id}:`,
  error
);
      }

      const { error: updateError } = await supabase
        .from('cola_eliminacion_justificantes')
        .update(updateData)
        .eq('id', item.id)
        .is('eliminado_at', null);

      if (updateError) {
        logSafeError(
          `[Caducidad] Error actualizando cola #${item.id}:`,
          updateError
        );
      }
    }
  }
}
// ========== LIMPIEZA SEGURA DE ESCUDOS ==========

let shieldCleanupRunning = false;

async function processShieldCleanupQueue() {
  const storageOrigin = new URL(
    process.env.SUPABASE_URL
  ).origin;

  const { data: recovery, error: recoveryError } =
    await supabase.rpc('recuperar_escudos_reaparecidos');

  if (recoveryError) throw recoveryError;

  if (recovery?.estado !== 'OK') {
    throw new Error('RECUPERACION_ESCUDOS_NO_COMPLETADA');
  }

  const pendingCutoff = new Date(
    Date.now() - 24 * 60 * 60 * 1000
  ).toISOString();

  const cleaningCutoff = new Date(
    Date.now() - 30 * 60 * 1000
  ).toISOString();

  const operations = [];
const pageSize = 100;
let lastId = null;

while (true) {
  let query = supabase
    .from('operaciones_escudos')
    .select('id')
    .or(
      'estado.eq.limpieza_pendiente,' +
      `and(estado.eq.pendiente,updated_at.lte.${pendingCutoff}),` +
      `and(estado.eq.limpiando,updated_at.lte.${cleaningCutoff})`
    )
    .order('id', { ascending: true })
    .limit(pageSize);

  if (lastId !== null) {
    query = query.gt('id', lastId);
  }

  const { data: page, error: queueError } = await query;

  if (queueError) throw queueError;

  if (!page || page.length === 0) break;

  operations.push(...page);

  lastId = page[page.length - 1].id;

  if (page.length < pageSize) break;
}

  const stats = {
    recuperados: recovery.recuperados || 0,
    revisados: 0,
    eliminados: 0,
    omitidos: 0,
    errores: 0
  };

  for (const operation of operations || []) {
    stats.revisados++;

    try {
      const { data: authorization, error: authorizationError } =
        await supabase.rpc('autorizar_limpieza_escudo', {
          p_operacion_id: operation.id,
          p_storage_origin: storageOrigin
        });

      if (authorizationError) throw authorizationError;

      if (authorization?.estado !== 'OK') {
  stats.omitidos++;

  if ([
    'ARCHIVO_EN_USO',
    'REFERENCIAS_NO_CANONICAS',
    'RUTA_NO_VALIDA'
  ].includes(authorization?.estado)) {
    console.warn('[Escudos] Limpieza bloqueada:', {
      estado: authorization.estado
    });
  }

  continue;
}
      if (
        authorization.operacion_id !== operation.id ||
        !Number.isInteger(authorization.intento) ||
        authorization.intento < 1 ||
        typeof authorization.storage_path !== 'string' ||
        !/^shields\/[a-zA-Z0-9_-]+\.(jpg|png|webp)$/.test(
          authorization.storage_path
        )
      ) {
        throw new Error('AUTORIZACION_ESCUDO_NO_VALIDA');
      }

      let storageSuccess = false;

      try {
        const { error: storageError } =
          await supabase.storage
            .from(CLUB_ASSETS_BUCKET)
            .remove([authorization.storage_path]);

        if (storageError) throw storageError;

        storageSuccess = true;

      } catch (error) {
        logSafeError(
          '[Escudos] Error eliminando archivo:',
          error
        );
      }

      const { data: result, error: finishError } =
        await supabase.rpc('finalizar_limpieza_escudo', {
          p_operacion_id: operation.id,
          p_intento: authorization.intento,
          p_exito: storageSuccess
        });

      if (finishError) throw finishError;

      if (
        result?.estado === 'OK' &&
        result.estado_operacion === 'eliminado'
      ) {
        stats.eliminados++;
      } else {
        stats.errores++;
      }

    } catch (error) {
      stats.errores++;

      logSafeError(
        '[Escudos] Error procesando operacion:',
        error
      );
    }
  }

  console.log('[Escudos] Resultado de limpieza:', stats);

  return stats;
}

async function runShieldCleanup() {
  if (shieldCleanupRunning) return;

  shieldCleanupRunning = true;

  try {
    return await processShieldCleanupQueue();

  } catch (error) {
    logSafeError(
      '[Escudos] Error procesando la cola:',
      error
    );

  } finally {
    shieldCleanupRunning = false;
  }
}

// ========== FIN LIMPIEZA SEGURA DE ESCUDOS ==========
let ticketCleanupRunning = false;

async function runTicketCleanup() {
  if (ticketCleanupRunning) return;

  ticketCleanupRunning = true;

  try {
    const { data: reconciliation, error: reconciliationError } =
      await supabase.rpc('reconciliar_justificantes_huerfanos');

    if (reconciliationError) throw reconciliationError;

    if (reconciliation?.estado !== 'OK') {
      throw new Error('RECONCILIACION_JUSTIFICANTES_NO_COMPLETADA');
    }
  } catch (error) {
    logSafeError(
      '[Huérfanos] Error reconciliando justificantes:',
      error
    );
  }

  try {
    await cleanupExpiredTicketFiles();
  } catch (error) {
    logSafeError(
  '[Caducidad] Error detectando justificantes:',
  error
);
  }

  try {
    await processTicketDeletionQueue();
  } catch (error) {
    logSafeError(
      '[Caducidad] Error procesando la cola:',
      error
    );
  } finally {
    ticketCleanupRunning = false;
  }
}
function normalizeStoragePart(value) {
  return String(value || '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-zA-Z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .toLowerCase();
}

function getTicketExtension(file) {
  const extensionsByMime = {
    'image/jpeg': 'jpg',
    'image/png': 'png',
    'image/gif': 'gif',
    'image/webp': 'webp',
    'application/pdf': 'pdf'
  };

  return extensionsByMime[file.mimetype] || null;
}

const CORS_ALLOWED_ORIGINS = (process.env.CORS_ALLOWED_ORIGINS || 'http://localhost:3000,http://127.0.0.1:3000,http://localhost:5173,http://127.0.0.1:5173,http://192.168.0.24:3000')
  .split(',')
  .map((origin) => origin.trim())
  .filter(Boolean);

app.use(cors({
  origin(origin, callback) {
    // Permitir requests sin Origin (curl, herramientas locales, mismo host servidor-servidor)
    if (!origin) return callback(null, true);

    if (CORS_ALLOWED_ORIGINS.includes(origin)) {
      return callback(null, true);
    }

    console.warn('CORS bloqueado para origen no permitido');

    const corsError = new Error('Origen no permitido por CORS');
    corsError.status = 403;
    return callback(corsError);
  },
  credentials: true
}));
app.use(express.json({ limit: '1mb' }));

// Cabeceras básicas de seguridad sin afectar compatibilidad actual.
app.use((req, res, next) => {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'SAMEORIGIN');
  res.setHeader('Referrer-Policy', 'strict-origin-when-cross-origin');
  res.setHeader('Permissions-Policy', 'geolocation=(), microphone=(), camera=()');
  next();
});

// Frontend static folder - INTELIGENTE: buscar en múltiples rutas
const possiblePaths = [
  '/app/frontend',
  '/frontend',
  path.join(process.cwd(), 'frontend'),
  path.join(__dirname, '../../frontend'),
];

let frontendPath = null;
console.log('🔍 Buscando carpeta frontend en posibles rutas...');
for (const testPath of possiblePaths) {
  const indexPath = path.join(testPath, 'index.html');
  console.log(`  → Probando: ${testPath} ... index.html exists: ${fs.existsSync(indexPath)}`);
  if (fs.existsSync(indexPath)) {
    frontendPath = testPath;
    console.log(`✅ ¡ENCONTRADO! Frontend en: ${frontendPath}`);
    break;
  }
}

if (frontendPath) {
  app.use(express.static(frontendPath, { index: false }));
  console.log('✅ Frontend servido exitosamente desde:', frontendPath);
} else {
  console.log('ℹ️ Frontend no encontrado en este contenedor. Ejecutando en modo API-only (esperado en Railway + Hostinger).');
  console.log('   Rutas probadas:', possiblePaths);
}

// Ruta raíz - servir index.html
app.get('/', (req, res) => {
  if (frontendPath) {
    res.sendFile(path.resolve(frontendPath, 'index.html'));
  } else {
    res.status(200).json({
      status: 'ok',
      service: 'GestDeVol backend',
      frontend: 'not-configured'
    });
  }
});

app.get('/index.html', (req, res) => {
  if (frontendPath) {
    res.sendFile(path.resolve(frontendPath, 'index.html'));
  } else {
    res.status(404).send('Frontend no encontrado en este entorno');
  }
});

app.get('/health', (req, res) => {
  res.status(200).json({ status: 'ok' });
});

// Inicializar Supabase
if (!process.env.SUPABASE_URL) {
  throw new Error('SUPABASE_URL es obligatorio para iniciar el servidor');
}

if (!process.env.SUPABASE_SERVICE_KEY) {
  throw new Error('SUPABASE_SERVICE_KEY es obligatorio para iniciar el servidor');
}

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SERVICE_KEY
);

const BCRYPT_ROUNDS = 10;

const DUMMY_PASSWORD_HASH = bcrypt.hashSync(
  crypto.randomBytes(32).toString('hex'),
  BCRYPT_ROUNDS
);

if (!process.env.JWT_SECRET) {
  throw new Error('JWT_SECRET es obligatorio para iniciar el servidor');
}

const JWT_SECRET = process.env.JWT_SECRET;
const JWT_EXPIRES_IN = process.env.JWT_EXPIRES_IN || '12h';


function isBcryptHash(value) {
  return typeof value === 'string' &&
    value.length === 60 &&
    /^\$2[aby]\$(0[4-9]|[12][0-9]|3[01])\$[./A-Za-z0-9]{53}$/.test(value);
}

async function hashPassword(password) {
  return bcrypt.hash(password, BCRYPT_ROUNDS);
}
// Validaciones comunes para la gestión de usuarios

function isValidUsername(value) {
  return (
    typeof value === 'string' &&
    value.length >= 1 &&
    value.length <= 100 &&
    /^[a-zA-Z0-9_-]+$/.test(value)
  );
}

function isValidNewPassword(value) {
  return (
    typeof value === 'string' &&
    value.length >= 8 &&
    value.trim().length > 0 &&
    Buffer.byteLength(value, 'utf8') <= 72
  );
}

function isValidOptionalText(value, maxLength) {
  return (
    value === undefined ||
    value === null ||
    (
      typeof value === 'string' &&
      value.length <= maxLength &&
      !/[\u0000-\u001F\u007F]/.test(value)
    )
  );
}
function isValidClubCode(value) {
  return (
    typeof value === 'string' &&
    value.length >= 1 &&
    value.length <= 50 &&
    !/[^a-zA-Z0-9_-]/.test(value) &&
    normalizeStoragePart(value).length > 0
  );
}

function isValidClubName(value) {
  return (
    typeof value === 'string' &&
    value.trim().length > 0 &&
    isValidOptionalText(value, 255)
  );
}

function isValidClubColor(value) {
  return (
    typeof value === 'string' &&
    value.length === 7 &&
    /^#[0-9a-fA-F]{6}$/.test(value)
  );
}

function validateClubFields(fields) {
  if (
    fields.club_name !== undefined &&
    !isValidClubName(fields.club_name)
  ) {
    return 'Nombre del club no válido';
  }

  if (!isValidOptionalText(fields.nom_presidente, 200)) {
    return 'Nombre del presidente no válido';
  }

  if (!isValidOptionalText(fields.dni_presidente, 30)) {
    return 'DNI del presidente no válido';
  }

  const institutionalTextFields = [
    ['legal_name', 255],
    ['registered_address', 500],
    ['registry_name', 255],
    ['registry_section', 100],
    ['registry_number', 100],
    ['signature_city', 100]
  ];

  for (const [field, maxLength] of institutionalTextFields) {
    if (!isValidOptionalText(fields[field], maxLength)) {
      return `Dato institucional no válido: ${field}`;
    }
  }

  if (
    fields.registry_date !== undefined &&
    fields.registry_date !== null &&
    fields.registry_date !== '' &&
    (
      typeof fields.registry_date !== 'string' ||
      !/^\d{4}-\d{2}-\d{2}$/.test(fields.registry_date) ||
      Number.isNaN(Date.parse(`${fields.registry_date}T00:00:00Z`)) ||
      new Date(`${fields.registry_date}T00:00:00Z`).toISOString().slice(0, 10) !== fields.registry_date
    )
  ) {
    return 'Fecha de registro no válida';
  }

  const colorFields = [
    'color_primary',
    'color_secondary',
    'text_color',
    'accent_color'
  ];

  for (const field of colorFields) {
    if (
      fields[field] !== undefined &&
      !isValidClubColor(fields[field])
    ) {
      return `Color no válido: ${field}`;
    }
  }

  return null;
}
function isValidOptionalEmail(value) {
  if (
    value === undefined ||
    value === null ||
    value === ''
  ) {
    return true;
  }

  return (
    isValidOptionalText(value, 254) &&
    /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value)
  );
}

function normalizeUserKm(value) {
  if (
    value === undefined ||
    value === null ||
    value === ''
  ) {
    return null;
  }

  if (
    typeof value !== 'number' &&
    (
      typeof value !== 'string' ||
      !/^\d+$/.test(value)
    )
  ) {
    throw new Error('KM_INVALIDOS');
  }

  const km = Number(value);

  if (
    !Number.isSafeInteger(km) ||
    km < 0 ||
    km > 2147483647
  ) {
    throw new Error('KM_INVALIDOS');
  }

  return km;
}
function getSafeErrorCode(error) {
  const code = error?.code;

  if (
    typeof code === 'string' &&
    /^[A-Z0-9_]{1,32}$/.test(code)
  ) {
    return code;
  }

  const status = error?.statusCode ?? error?.status;

  if (
    Number.isInteger(status) &&
    status >= 100 &&
    status <= 599
  ) {
    return `HTTP_${status}`;
  }

  return 'ERROR_INTERNO';
}

function logSafeError(context, error) {
  console.error(context, {
    code: getSafeErrorCode(error)
  });
}

function respondUserRpcError(res, error, context, responseField = 'message') {
  logSafeError(context, error);

  const knownErrors = {
    '22023': { status: 400, message: 'La solicitud no es válida' },
    '22P02': { status: 400, message: 'La solicitud no es válida' },
    '22001': { status: 400, message: 'La solicitud no es válida' },
    '22003': { status: 400, message: 'La solicitud no es válida' },
    '22007': { status: 400, message: 'La fecha del formulario no es válida' },
    '22008': { status: 400, message: 'La fecha del formulario no es válida' },
    'PT409': { status: 409, message: 'Los datos han cambiado. Genera una nueva vista previa antes de confirmar la operación' },
    '40001': { status: 409, message: 'La operación entró en conflicto; inténtalo de nuevo' },
    '40P01': { status: 409, message: 'La operación entró en conflicto; inténtalo de nuevo' },
    '42501': { status: 403, message: 'No tienes permisos para realizar esta acción' },
    P0002: { status: 404, message: 'Usuario no encontrado' },
    '23503': { status: 409, message: 'La operación no es compatible con las referencias existentes' },
    '23502': { status: 400, message: 'La solicitud no es válida' },
    '23505': { status: 409, message: 'Ya existe un usuario con datos coincidentes' },
    '23514': { status: 409, message: 'No se puede completar la operación con el estado actual' },
    '55000': { status: 409, message: 'La operación está bloqueada por una condición de seguridad' }
  };
  const publicError = Object.prototype.hasOwnProperty.call(
    knownErrors,
    error?.code
  ) ? knownErrors[error.code] : {
    status: 500,
    message: 'No se pudo completar la operación'
  };

  return res.status(publicError.status).json({
    [responseField]: publicError.message
  });
}
function parseImporteSemanalAplicado(value) {
  if (
    (typeof value !== 'number' &&
      typeof value !== 'string') ||
    !/^\d+(?:\.\d{1,2})?$/.test(String(value))
  ) {
    throw new Error('Importe semanal aplicado no válido');
  }

  const importe = Number(value);

  if (
    !Number.isFinite(importe) ||
    importe < 0 ||
    importe > 99999999.99
  ) {
    throw new Error('Importe semanal aplicado fuera de rango');
  }

  return importe;
}
function formValidationError(message) {
  return Object.assign(new Error(message), { code: 'FORM_VALIDATION' });
}

function parseFormInteger(value, field, { min = 0, max = Number.MAX_SAFE_INTEGER } = {}) {
  let parsed;

  if (typeof value === 'number') {
    parsed = value;
  } else if (typeof value === 'string' && /^\d+$/.test(value)) {
    parsed = Number(value);
  } else {
    throw formValidationError(`${field} debe ser un número entero válido`);
  }

  if (!Number.isSafeInteger(parsed) || parsed < min || parsed > max) {
    throw formValidationError(`${field} está fuera del rango permitido`);
  }

  return parsed;
}

function parseFormAmount(value, field) {
  if (
    (typeof value !== 'number' && typeof value !== 'string') ||
    (typeof value === 'string' &&
      !/^(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(value))
  ) {
    throw formValidationError(`${field} debe ser un importe válido`);
  }

  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed < 0) {
    throw formValidationError(`${field} debe ser un importe válido`);
  }

  return parsed;
}

function validateFormPeriod(year, month) {
  const parts = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Madrid',
    year: 'numeric',
    month: 'numeric',
    day: 'numeric'
  }).formatToParts(new Date());
  const current = Object.fromEntries(
    parts
      .filter(part => part.type !== 'literal')
      .map(part => [part.type, Number(part.value)])
  );
  const isCurrentPeriod =
    year === current.year && month === current.month - 1;
  const isPreviousPeriod =
    (year === current.year && month === current.month - 2) ||
    (current.month === 1 && year === current.year - 1 && month === 11);

  if (!isCurrentPeriod && !(isPreviousPeriod && current.day <= 5)) {
    throw formValidationError(
      'Solo se pueden guardar formularios del mes actual o del anterior hasta el día 5'
    );
  }
}

function validateFormDetailDate(value, year, month, field) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    throw formValidationError(`${field} debe tener una fecha válida`);
  }

  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (
    Number.isNaN(parsed.getTime()) ||
    parsed.toISOString().slice(0, 10) !== value ||
    parsed.getUTCFullYear() !== year ||
    parsed.getUTCMonth() !== month
  ) {
    throw formValidationError(`${field} debe pertenecer al periodo del formulario`);
  }

  return value;
}

function normalizeFormDetails(items, field, year, month, type) {
  const values = items === undefined ? [] : items;
  if (!Array.isArray(values)) {
    throw formValidationError(`${field} debe ser una lista`);
  }

  return values.map((item, index) => {
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      throw formValidationError(`${field} contiene un elemento no válido`);
    }

    const position = `${field} (${index + 1})`;
    const date = validateFormDetailDate(item.date, year, month, `${position}: fecha`);

    if (type === 'displacement') {
      if (
        typeof item.locality !== 'string' || item.locality.trim() === '' ||
        typeof item.place !== 'string' || item.place.trim() === ''
      ) {
        throw formValidationError(`${position}: localidad y equipo son obligatorios`);
      }

      return {
        ...item,
        date,
        km: parseFormInteger(item.km, `${position}: kilómetros`)
      };
    }

    if (typeof item.concept !== 'string' || item.concept.trim() === '') {
      throw formValidationError(`${position}: concepto es obligatorio`);
    }

    return {
      ...item,
      date,
      amount: parseFormAmount(item.amount, `${position}: importe`)
    };
  });
}

async function callUserStateRpc(req, res, username, action) {
  const requester = req.requester || getRequesterIdentity(req);
  if (!requester.username) {
    res.status(401).json({ message: 'Autenticación requerida' });
    return null;
  }

  const { data, error } = await supabase.rpc(
    'gestionar_estado_usuario_seguro',
    {
      p_solicitante: requester.username,
      p_username: username,
      p_accion: action
    }
  );
  if (error) {
    respondUserRpcError(
      res,
      error,
      `Error en gestionar_estado_usuario_seguro (${action})`
    );
    return null;
  }

  if (data?.success !== true || data.codigo !== action.toUpperCase()) {
    logSafeError(
      `Respuesta no válida de gestionar_estado_usuario_seguro (${action})`,
      { code: 'RPC_RESPONSE_INVALID' }
    );
    res.status(500).json({ message: 'No se pudo confirmar la operación' });
    return null;
  }

  return data;
}

function mapUserForClient(user, includeActive = false) {
  const mapped = {
    username: user.username,
    clubCode: user.club_code,
    role: user.role,
    fullName: user.full_name || '',
    email: user.email || '',
    dni: user.dni || '',
    address: user.address || '',
    phone: user.phone || '',
    km: user.km ? user.km.toString() : '',
    city: user.city || '',
    postalCode: user.postal_code || '',
    leftAt: user.left_at || null
  };

  if (includeActive) {
    mapped.active = user.active === true;
  }

  return mapped;
}

function buildUserSessionPayload(user) {
  return {
    username: user.username,
    role: user.role,
    clubCode: user.club_code,
    fullName: user.full_name,
    email: user.email,
    dni: user.dni,
    address: user.address,
    phone: user.phone,
    km: user.km ? user.km.toString() : ''
  };
}

function issueAccessToken(user) {
  return jwt.sign(
    {
      username: user.username,
      role: user.role,
      clubCode: user.club_code
    },
    JWT_SECRET,
    { expiresIn: JWT_EXPIRES_IN }
  );
}

function getRequesterIdentity(req) {
  const authHeader = req.header('authorization') || '';
  if (authHeader.startsWith('Bearer ')) {
    const token = authHeader.slice('Bearer '.length).trim();
    try {
      const payload = jwt.verify(token, JWT_SECRET);
      return {
        username: payload.username || '',
        role: (payload.role || '').toLowerCase().trim(),
        clubCode: payload.clubCode || '',
        source: 'jwt'
      };
    } catch (error) {
      console.warn('JWT inválido o expirado');
    }
  }
  return { username: '', role: '', clubCode: '', source: 'none' };
}
async function getCurrentRequester(req) {
  const requester = getRequesterIdentity(req);

  if (!requester.username) {
    return requester;
  }

  const { data: user, error } = await supabase
    .from('users')
    .select('username, role, club_code, active, left_at')
    .eq('username', requester.username)
    .maybeSingle();

  if (error) {
    throw error;
  }

if (!user) {
    return {
      username: '',
      role: '',
      clubCode: '',
      source: 'none'
    };
  }

  if (user.active !== true || user.left_at !== null) {
    return {
      username: '',
      role: '',
      clubCode: '',
      source: 'none'
    };
  }

  return {
    username: user.username,
    role: (user.role || '').toLowerCase().trim(),
    clubCode: user.club_code || '',
    source: requester.source
  };
}
function requireRole(roles) {
  const normalizedRoles = roles.map((role) => role.toLowerCase());

  return async (req, res, next) => {
    try {
      const requester = await getCurrentRequester(req);
      req.requester = requester;
      if (!requester.username) {
  return res.status(401).json({
    message: 'Sesión no válida o no autenticada'
  });
}

      const hasAllowedRole =
        requester.role && normalizedRoles.includes(requester.role);

      if (hasAllowedRole) {
        return next();
      }

      console.warn('Acceso denegado por política de seguridad');

      return res.status(403).json({
        message: 'Acceso denegado por política de seguridad',
        requiredRoles: roles
      });
    } catch (error) {
      logSafeError('Error validando rol actual:', error);

      return res.status(500).json({
        message: 'Error validando la sesión'
      });
    }
  };
}

function isManagerRole(role) {
  const normalizedRole = (role || '').toLowerCase().trim();
  return normalizedRole === 'lider' || normalizedRole === 'administrador';
}
function isReservedClubCode(clubCode) {
  return (
    typeof clubCode === 'string' &&
    clubCode.trim().toUpperCase() === 'SUPERADMIN'
  );
}

function protectReservedClub(req, res, next) {
  if (isReservedClubCode(req.params.club_code)) {
    return res.status(403).json({
      message: 'El club SUPERADMIN es un club reservado del sistema'
    });
  }

  return next();
}
function isSuperadmin(requester) {
  return (
    requester?.username === 'superadmin' &&
    requester?.clubCode === 'SUPERADMIN' &&
    requester?.role === 'lider'
  );
}
async function requireSuperadmin(req, res, next) {
  try {
    const requester = req.requester || await getCurrentRequester(req);
    req.requester = requester;
    if (!requester.username) {
  return res.status(401).json({
    message: 'Sesión no válida o no autenticada'
  });
}

    if (isSuperadmin(requester)) {
      return next();
    }

    return res.status(403).json({
      message: 'Acceso exclusivo para superadministrador'
    });
  } catch (error) {
    logSafeError('Error validando sesión de superadministrador:', error);

    return res.status(500).json({
      message: 'Error validando la sesión'
    });
  }
}

async function fetchUserClubCode(username) {
  const { data, error } = await supabase
    .from('users')
    .select('club_code')
    .eq('username', username)
    .maybeSingle();

  if (error) {
    throw error;
  }

  if (!data) {
    return null;
  }

  return data.club_code || null;
}

async function requireAuthenticated(req, res, next) {
  try {
    const requester = await getCurrentRequester(req);
    req.requester = requester;

    if (requester.username) {
      return next();
    }

    return res.status(401).json({ message: 'Autenticación requerida' });
  } catch (error) {
    logSafeError('Error validando sesión actual:', error);

    return res.status(500).json({
      message: 'Error validando la sesión'
    });
  }
}

function requireSelfOrRole(paramName, roles) {
  const normalizedRoles = roles.map((role) => role.toLowerCase());

  return async (req, res, next) => {
    try {
      const requester = req.requester || await getCurrentRequester(req);
      req.requester = requester;

      if (!requester.username) {
        return res.status(401).json({
          message: 'Sesión no válida o no autenticada'
        });
      }

      const targetValue = req.params?.[paramName] || '';

      const isSelf =
        requester.username &&
        targetValue &&
        requester.username === targetValue;

      const hasRole =
        requester.role &&
        normalizedRoles.includes(requester.role);

      if (isSelf || hasRole) {
        return next();
      }

      return res.status(403).json({
        message: 'Acceso denegado por política de seguridad',
        required: `self o rol (${roles.join(', ')})`
      });

    } catch (error) {
      logSafeError('Error validando sesión y permisos:', error);

      return res.status(500).json({
        message: 'Error validando la sesión'
      });
    }
  };
}
// ==========================================
// NOTIFICACIONES PUSH - DESACTIVAR DISPOSITIVO
// ==========================================
// Comprobar si la suscripción pertenece a la cuenta autenticada.
app.post('/api/push/check-owner', requireAuthenticated, async (req, res) => {
  try {
    const { endpoint } = req.body || {};
    const { username, clubCode } = req.requester;

    if (
      typeof endpoint !== 'string' ||
      endpoint.length > 2048 ||
      !endpoint.startsWith('https://')
    ) {
      return res.status(400).json({
        message: 'Endpoint no válido'
      });
    }

    const { data, error } = await supabase
      .from('push_subscriptions')
      .select('username, club_code')
      .eq('endpoint', endpoint)
      .maybeSingle();

    if (error) throw error;

    return res.json({
      registered: Boolean(data),
      belongsToCurrentUser: Boolean(
        data &&
        data.username === username &&
        data.club_code === clubCode
      )
    });
  } catch (error) {
    logSafeError('Error comprobando propietario push:', error);
    return res.status(500).json({
      message: 'No se pudo comprobar la suscripción'
    });
  }
});
app.delete('/api/push/subscribe', requireAuthenticated, async (req, res) => {
  try {
    const { username, clubCode } = req.requester;
    const endpoint = req.body?.endpoint;

    if (typeof endpoint !== 'string' || !endpoint || endpoint.length > 2048) {
      return res.status(400).json({
        message: 'Endpoint de suscripción no válido'
      });
    }

    const { error } = await supabase
      .from('push_subscriptions')
      .delete()
      .eq('username', username)
      .eq('club_code', clubCode)
      .eq('endpoint', endpoint);

    if (error) {
      throw error;
    }

    return res.json({
      subscribed: false,
      message: 'Notificaciones desactivadas correctamente'
    });

  } catch (error) {
    logSafeError('Error desactivando notificaciones:', error);

    return res.status(500).json({
      message: 'No se pudieron desactivar las notificaciones'
    });
  }
});
// ==========================================
// NOTIFICACIONES PUSH - REGISTRAR DISPOSITIVO
// ==========================================
// Desvincular una suscripción push mediante su credencial de dispositivo.
app.post('/api/push/revoke-device', requireAuthenticated, async (req, res) => {
  try {
    const { endpoint, revokeToken } = req.body || {};

    if (
      typeof endpoint !== 'string' ||
      endpoint.length > 2048 ||
      !endpoint.startsWith('https://') ||
      typeof revokeToken !== 'string' ||
      !/^[a-f0-9]{64}$/.test(revokeToken)
    ) {
      return res.status(400).json({
        message: 'Datos de desvinculación no válidos'
      });
    }

    const tokenHash = calcularHashTokenRevocacionPush(revokeToken);

    const { data, error } = await supabase
      .from('push_subscriptions')
      .delete()
      .eq('endpoint', endpoint)
      .eq('revoke_token_hash', tokenHash)
      .select('id');

    if (error) {
      throw error;
    }

    if (!data || data.length === 0) {
      return res.status(403).json({
        message: 'No se ha podido verificar la credencial del dispositivo'
      });
    }

    return res.status(200).json({
      revoked: true,
      message: 'Dispositivo desvinculado correctamente'
    });

  } catch (error) {
    logSafeError('Error desvinculando dispositivo push:', error);

    return res.status(500).json({
      message: 'No se pudo desvincular el dispositivo'
    });
  }
});
app.post('/api/push/subscribe', requireAuthenticated, async (req, res) => {
  try {
    const { username, clubCode, role } = req.requester;
    const subscription = req.body?.subscription;
    const suppliedRevokeToken = req.body?.revokeToken;
    const isLegacySubscription = req.body?.legacyMigration === true;

    if (role !== 'voluntario') {
      return res.status(403).json({
        message: 'Las notificaciones están disponibles para voluntarios'
      });
    }

    if (!clubCode) {
      return res.status(400).json({
        message: 'El usuario no tiene un club asociado'
      });
    }

    const endpoint = subscription?.endpoint;
    const p256dh = subscription?.keys?.p256dh;
    const auth = subscription?.keys?.auth;

    if (
      !esEndpointPushPermitido(endpoint) ||
      typeof p256dh !== 'string' ||
      !/^[A-Za-z0-9_-]{80,120}$/.test(p256dh) ||
      typeof auth !== 'string' ||
      !/^[A-Za-z0-9_-]{16,40}$/.test(auth)
    ) {
      return res.status(400).json({
        message: 'Suscripción push no válida'
      });
    }

    const { data: existing, error: lookupError } = await supabase
  .from('push_subscriptions')
  .select('username, club_code, revoke_token_hash, p256dh, auth')
  .eq('endpoint', endpoint)
  .maybeSingle();

if (lookupError) {
  throw lookupError;
}

if (
  existing &&
  (existing.username !== username || existing.club_code !== clubCode)
) {
  return res.status(409).json({
    message: 'Este dispositivo ya está asociado a otra cuenta'
  });

}
// Validar las claves de una suscripción antigua antes de migrarla.
if (existing && !existing.revoke_token_hash) {
  if (
    existing.p256dh !== p256dh ||
    existing.auth !== auth
  ) {
    return res.status(409).json({
      message: 'Las claves de la suscripción antigua no coinciden'
    });
  }
}
if (existing?.revoke_token_hash) {
  if (
    typeof suppliedRevokeToken !== 'string' ||
    suppliedRevokeToken.length !== 64 ||
    !/^[a-f0-9]{64}$/.test(suppliedRevokeToken) ||
    calcularHashTokenRevocacionPush(suppliedRevokeToken) !==
      existing.revoke_token_hash
  ) {
    return res.status(409).json({
      message: 'La suscripción ya está protegida. Es necesario volver a vincular el dispositivo.'
    });
  }
}
const revokeToken = existing?.revoke_token_hash
  ? null
  : generarTokenRevocacionPush();

const revokeTokenHash = revokeToken
  ? calcularHashTokenRevocacionPush(revokeToken)
  : existing?.revoke_token_hash;
const { data: registrado, error } = await supabase.rpc(
  'registrar_suscripcion_push',
  {
    p_username: username,
    p_club_code: clubCode,
    p_endpoint: endpoint,
    p_p256dh: p256dh,
    p_auth: auth,
    p_revoke_token_hash: revokeTokenHash,
    p_existing_token_hash:
      typeof suppliedRevokeToken === 'string' &&
      /^[a-f0-9]{64}$/.test(suppliedRevokeToken)
        ? calcularHashTokenRevocacionPush(suppliedRevokeToken)
        : null
  }
);

if (error) {
  throw error;
}

if (registrado !== true) {
  return res.status(409).json({
    message: 'No se pudo verificar la propiedad de la suscripción push'
  });
}

    return res.status(200).json({
  subscribed: true,
  revokeToken,
  message: 'Notificaciones activadas correctamente'
});

  } catch (error) {
    logSafeError('Error registrando suscripción push:', error);

    return res.status(500).json({
      message: 'No se pudo registrar la suscripción'
    });
  }
});

// ==========================================
// NOTIFICACIONES PUSH - CONSULTAR SUSCRIPCIÓN
// ==========================================

app.get('/api/push/subscription', requireAuthenticated, async (req, res) => {
    try {
        const { username, clubCode } = req.requester;

        const endpoint = req.query.endpoint;

        if (typeof endpoint !== 'string' || !endpoint) {
            return res.status(400).json({
                message: 'Endpoint de suscripción requerido'
            });
        }

        const { data, error } = await supabase
            .from('push_subscriptions')
            .select('id')
            .eq('username', username)
            .eq('club_code', clubCode)
            .eq('endpoint', endpoint)
            .maybeSingle();

        if (error) {
            throw error;
        }

        return res.json({
            subscribed: Boolean(data)
        });

    } catch (error) {
        logSafeError('Error consultando suscripción push:', error);

        return res.status(500).json({
            message: 'Error consultando las notificaciones'
        });
    }
});

 // ==========================================
 // NOTIFICACIONES PUSH - ENVÍO DE PRUEBA LOCAL
 // ==========================================

app.post('/api/push/test', requireAuthenticated, async (req, res) => {
    try {
        // Esta ruta solo debe funcionar en desarrollo local
        if (process.env.NODE_ENV === 'production' ||
            !['localhost', '127.0.0.1'].includes(req.hostname)) {
            return res.status(404).json({
                message: 'Ruta no disponible'
            });
        }

        if (!VAPID_PUBLIC_KEY || !VAPID_PRIVATE_KEY) {
            return res.status(503).json({
                message: 'Web Push no está configurado'
            });
        }

        const { username, clubCode } = req.requester;

        const { data: subscriptions, error } = await supabase
            .from('push_subscriptions')
            .select('endpoint, p256dh, auth')
            .eq('username', username)
            .eq('club_code', clubCode);

        if (error) {
            throw error;
        }

        if (!subscriptions?.length) {
            return res.status(404).json({
                message: 'No tienes dispositivos registrados'
            });
        }

        const payload = JSON.stringify({
  title: 'GestDeVol - Notificación de prueba',
  body: '¡Las notificaciones push funcionan correctamente!',
  url: '/interfaz_personalizada.html'
});

        let enviados = 0;
        let fallidos = 0;

        for (const item of subscriptions) {
            try {
                await enviarPushSeguro(webpush, {
                    endpoint: item.endpoint,
                    keys: {
                        p256dh: item.p256dh,
                        auth: item.auth
                    }
                }, payload);

                enviados++;
            } catch (pushError) {
                fallidos++;

                // Eliminar suscripciones caducadas
                if ([404, 410].includes(pushError.statusCode)) {
                    await supabase
                        .from('push_subscriptions')
                        .delete()
                        .eq('username', username)
                        .eq('club_code', clubCode)
                        .eq('endpoint', item.endpoint);
                }

                logSafeError('Error enviando notificacion de prueba:', pushError);
            }
        }

        return res.json({
            message: 'Prueba de notificaciones finalizada',
            enviados,
            fallidos
        });

    } catch (error) {
        logSafeError('Error en prueba Web Push:', error);

        return res.status(500).json({
            message: 'No se pudo realizar la prueba'
        });
    }
});

// ========== LOGIN ==========
app.post('/api/login', loginLimiter, async (req, res) => {
  try {
    const { username, password } = req.body || {};

    if (
      typeof username !== 'string' ||
      typeof password !== 'string' ||
      username.trim().length === 0 ||
      password.length === 0
    ) {
      return res.status(400).json({
        error: 'Usuario y contraseña obligatorios y válidos'
      });
    }
        if (
      username.length > 100 ||
      Buffer.byteLength(password, 'utf8') > 1024
    ) {
      return res.status(400).json({
        error: 'Las credenciales superan la longitud permitida'
      });
    }
    const { data, error } = await supabase
      .from('users')
      .select('*')
      .eq('username', username)
      .maybeSingle();

    if (error) {
      throw error;
    }

    const storedPassword = data?.password || '';
const hasValidHash = isBcryptHash(storedPassword);

const hashToCompare = hasValidHash
  ? storedPassword
  : DUMMY_PASSWORD_HASH;

const validPassword = await bcrypt.compare(
  password,
  hashToCompare
);

if (!data || !hasValidHash || !validPassword) {
  return res.status(401).json({
    error: 'Credenciales inválidas'
  });
}
    // Verificar si el usuario está activo
    if (data.active !== true) {
      return res.status(403).json({ error: 'Acceso denegado. Usuario desactivado.' });
    }
    
    if (data.left_at !== null) {
      return res.status(403).json({ error: 'Ya no perteneces a este club.' });
    }

    res.json({
      user: buildUserSessionPayload(data),
      token: issueAccessToken(data),
      tokenType: 'Bearer',
      expiresIn: JWT_EXPIRES_IN
    });
  } catch (error) {
    logSafeError('Error en login:', error);
    res.status(500).json({ error: 'Error en el servidor' });
  }
});

// ========== USUARIOS ==========
app.get('/api/users', requireRole(['lider', 'administrador']), async (req, res) => {
  try {
    const requester = req.requester || getRequesterIdentity(req);

    if (!requester.clubCode) {
      return res.status(403).json({ message: 'No se ha podido identificar el club del usuario' });
    }

    let query = supabase
      .from('users')
      .select('*');

    if (!isSuperadmin(requester)) {
      query = query.eq('club_code', requester.clubCode);
    }

    const { data, error } = await query.order('username');

    if (error) throw error;

    const users = data.map(user => mapUserForClient(user, true));

    res.json(users);
  } catch (error) {
    logSafeError('Error al obtener usuarios:', error);
    res.status(500).json({ message: 'Error al obtener usuarios', error: 'Error interno del servidor' });
  }
});

app.get('/api/users/:username', requireAuthenticated, requireSelfOrRole('username', ['lider', 'administrador']), async (req, res) => {
  try {
    const requester = req.requester || getRequesterIdentity(req);

    const { data, error } = await supabase
      .from('users')
      .select('*')
      .eq('username', req.params.username)
      .maybeSingle();

    if (error) {
      throw error;
    }

    if (!data) {
      return res.status(404).json({ message: 'Usuario no encontrado' });
    }
    const isSelf = requester.username === data.username;
    const isManager = requester.role === 'lider' || requester.role === 'administrador';
    const requesterIsSuperadmin = isSuperadmin(requester);

    if (
      !requesterIsSuperadmin &&
      !isSelf &&
      isManager &&
      data.club_code !== requester.clubCode
    ) {
      return res.status(403).json({
        message: 'No tienes permisos para acceder a usuarios de otro club'
      });
    }

    res.json(mapUserForClient(data, true));
  } catch (error) {
    logSafeError('Error al obtener usuario:', error);
    res.status(500).json({ message: 'Error al obtener usuario' });
  }
});

registerAcuerdoValidacionRoutes({ app, supabase, requireRole, logSafeError });

app.get('/api/users/:username/acuerdo', requireRole(['lider']), async (req, res) => {
  res.set('Cache-Control', 'no-store');
  try {
    const requester = req.requester || getRequesterIdentity(req);

    if (!puedeValidarAcuerdo(requester)) {
      return res.status(403).json({
        message: 'El acuerdo se descarga exclusivamente desde el club del líder'
      });
    }

    // Evita que una versión antigua del frontend genere un PDF con otro modelo.
    if (req.query.version !== ACUERDO_VERSION) {
      return res.status(409).json({
        message: 'El modelo de acuerdo ha cambiado. Actualiza la página (Ctrl+F5).'
      });
    }

    const username = req.params.username;
    if (typeof username !== 'string' || username.trim() === '') {
      return res.status(400).json({ message: 'Voluntario no válido' });
    }

    const { data: user, error: userError } = await supabase
      .from('users')
      .select('username, club_code, role, full_name, dni, address, city, postal_code')
      .eq('username', username)
      .maybeSingle();

    if (userError) throw userError;
    if (!user) {
      return res.status(404).json({ message: 'Voluntario no encontrado' });
    }
    if (user.role !== 'voluntario') {
      return res.status(400).json({ message: 'El acuerdo solo está disponible para voluntarios' });
    }
    if (
      !requester.clubCode ||
      user.club_code !== requester.clubCode
    ) {
      return res.status(403).json({
        message: 'No autorizado para descargar acuerdos de otro club'
      });
    }

    const { data: club, error: clubError } = await supabase
      .from('clubs')
      .select('*')
      .eq('club_code', user.club_code)
      .maybeSingle();

    if (clubError) throw clubError;
    if (!club) {
      return res.status(404).json({ message: 'Club no encontrado' });
    }

    // La autorización se comprueba en el servidor, justo antes de entregar los datos.
    const validacion = await obtenerValidacionAcuerdo(supabase, requester);
    if (!validacion.validado) {
      return res.status(403).json({
        message: 'El líder debe validar el acuerdo de voluntariado desde su perfil antes de descargarlo.'
      });
    }

    const missing = [];
    if (!club.legal_name?.trim()) missing.push('Nombre legal del club');
    if (!club.registered_address?.trim()) missing.push('Domicilio social del club');
    if (!club.registry_name?.trim()) missing.push('Registro institucional');
    if (!club.registry_section?.trim()) missing.push('Sección del registro');
    if (!club.registry_number?.trim()) missing.push('Número de registro');
    if (!club.registry_date) missing.push('Fecha de inscripción en el registro');
    if (!club.nom_presidente?.trim()) missing.push('Nombre del presidente');
    if (!club.dni_presidente?.trim()) missing.push('DNI del presidente');
    if (!club.signature_city?.trim()) missing.push('Población de firma');
    if (!user.full_name?.trim()) missing.push('Nombre completo del voluntario');
    if (!user.dni?.trim()) missing.push('DNI del voluntario');
    if (!user.address?.trim()) missing.push('Domicilio del voluntario');
    if (!user.city?.trim()) missing.push('Población del voluntario');
    if (!user.postal_code?.trim()) missing.push('Código postal del voluntario');

    return res.json({
      acuerdoVersion: ACUERDO_VERSION,
      user: {
        username: user.username,
        fullName: user.full_name || '',
        dni: user.dni || '',
        address: user.address || '',
        city: user.city || '',
        postalCode: user.postal_code || ''
      },
      club: {
        clubCode: club.club_code,
        clubName: club.club_name || '',
        legalName: club.legal_name || '',
        registeredAddress: club.registered_address || '',
        registryName: club.registry_name || '',
        registrySection: club.registry_section || '',
        registryNumber: club.registry_number || '',
        registryDate: club.registry_date || '',
        presidentName: club.nom_presidente || '',
        presidentDni: club.dni_presidente || '',
        signatureCity: club.signature_city || ''
      },
      missing
    });
  } catch (error) {
    logSafeError('Error preparando acuerdo de voluntariado:', error);
    return res.status(500).json({
      message: 'No se pudo preparar el acuerdo'
    });
  }
});

app.post('/api/users', requireRole(['lider']), async (req, res) => {
    if (!req.body || typeof req.body !== 'object' || Array.isArray(req.body)) {
        return res.status(400).json({
            error: 'Datos de usuario no válidos'
        });
    }

    const { username, password, role, fullName, email, dni, address, phone, km, clubCode } = req.body;

    if (!isValidUsername(username)) {
        return res.status(400).json({
            error: 'El usuario debe tener entre 1 y 100 caracteres y solo puede contener letras, números, guiones y guiones bajos'
        });
    }

    if (username.toLowerCase() === 'superadmin') {
        return res.status(403).json({
            error: 'Nombre de usuario reservado'
        });
    }

    if (!isValidNewPassword(password)) {
        return res.status(400).json({
            error: 'La contraseña debe tener al menos 8 caracteres y un máximo de 72 bytes'
        });
    }

    if (
        !isValidOptionalText(fullName, 200) ||
        !isValidOptionalEmail(email) ||
        !isValidOptionalText(dni, 30) ||
        !isValidOptionalText(address, 500) ||
        !isValidOptionalText(phone, 40) ||
        !isValidOptionalText(city, 100) ||
        !isValidOptionalText(postalCode, 20)
    ) {
        return res.status(400).json({
            error: 'Los datos personales no son válidos'
        });
    }

    let normalizedKm;

    try {
        normalizedKm = normalizeUserKm(km);
    } catch {
        return res.status(400).json({
            error: 'Los kilómetros deben ser un número entero no negativo'
        });
    }
    const requester = req.requester || getRequesterIdentity(req);
    const allowedRoles = ['lider', 'administrador', 'voluntario'];

    if (!allowedRoles.includes(role)) {
      return res.status(400).json({
        error: 'Rol no válido'
      });
    }

    if (role === 'lider' && !isSuperadmin(requester)) {
      return res.status(403).json({
        error: 'Solo el superadministrador puede crear usuarios con rol de líder'
      });
    }

    try {
        if (!requester.clubCode) {
            return res.status(403).json({ error: 'No se ha podido identificar el club del usuario' });
        }
        const requesterIsSuperadmin = isSuperadmin(requester);

if (
    !requesterIsSuperadmin &&
    clubCode !== undefined &&
    clubCode !== requester.clubCode
) {
    return res.status(403).json({
        error: 'No puedes crear usuarios en otro club'
    });
}

const targetClubCode = requesterIsSuperadmin
    ? clubCode
    : requester.clubCode;

if (
    typeof targetClubCode !== 'string' ||
    targetClubCode.trim().length === 0 ||
    targetClubCode !== targetClubCode.trim()
) {
    return res.status(400).json({
        error: 'El código del club no es válido'
    });
}

if (isReservedClubCode(targetClubCode)) {
    return res.status(403).json({
        error: 'No se pueden crear usuarios en el club reservado SUPERADMIN'
    });
}

const { data: targetClub, error: targetClubError } = await supabase
    .from('clubs')
    .select('club_code')
    .eq('club_code', targetClubCode)
    .maybeSingle();

if (targetClubError) {
    throw targetClubError;
}

if (!targetClub) {
    return res.status(404).json({
        error: 'El club indicado no existe'
    });
}
    const hashedPassword = await hashPassword(password);

    const { data, error } = await supabase.rpc('crear_usuario_seguro', {
      p_solicitante: requester.username,
      p_username: username,
      p_password_hash: hashedPassword,
      p_club_code: targetClubCode,
      p_role: role,
      p_full_name: fullName || null,
      p_email: email || null,
      p_dni: dni || null,
      p_address: address || null,
      p_phone: phone || null,
      p_km: normalizedKm
    });

    if (error) throw error;

    if (
      data?.success !== true ||
      data.user?.username !== username ||
      data.user?.club_code !== targetClubCode ||
      data.user?.role !== role ||
      data.user?.active !== true
    ) {
      logSafeError('Respuesta no válida de crear_usuario_seguro', {
        code: 'RPC_RESPONSE_INVALID'
      });
      return res.status(500).json({
        error: 'No se pudo crear el usuario'
      });
    }

    return res.status(201).json({
      message: 'Usuario creado exitosamente',
      user: mapUserForClient(data.user, true)
    });
  } catch (error) {
    if (error?.code === 'P0002') {
      logSafeError('Error al crear usuario:', error);
      return res.status(404).json({
        error: 'El club indicado no existe'
      });
    }

    if (
      ['22023', '40001', '40P01', '42501', '23503', '23505', '23514', '55000']
        .includes(error?.code)
    ) {
      return respondUserRpcError(
        res,
        error,
        'Error al crear usuario',
        'error'
      );
    }

    logSafeError('Error al crear usuario:', error);
    return res.status(500).json({
      error: 'No se pudo crear el usuario'
    });
}
});

app.put('/api/users/:username', requireAuthenticated, requireSelfOrRole('username', ['lider', 'administrador']), async (req, res) => {
  if (!req.body || typeof req.body !== 'object' || Array.isArray(req.body)) {
    return res.status(400).json({
        error: 'Datos de usuario no válidos'
    });
}
  const oldUsername = req.params.username;
  const { username: newUsername, password, clubCode, role, fullName, email, dni, address, phone, km, city, postalCode } = req.body || {};
  const requester = req.requester || getRequesterIdentity(req);
  const isLeader = requester.role === 'lider';
  const requesterIsSuperadmin = isSuperadmin(requester);
  if (newUsername !== undefined && newUsername !== oldUsername) {
    if (!isValidUsername(newUsername)) {
        return res.status(400).json({
            error: 'El nuevo nombre de usuario no es válido'
        });
    }

    if (newUsername.toLowerCase() === 'superadmin') {
        return res.status(403).json({
            error: 'Nombre de usuario reservado'
        });
    }
}

  try {
    const { data: targetUser, error: targetUserError } = await supabase
      .from('users')
      .select('username, club_code, role, full_name, email, dni, address, phone, km, city, postal_code, left_at, active')
      .eq('username', oldUsername)
      .maybeSingle();

    if (targetUserError) {
      throw targetUserError;
    }

    if (!targetUser) {
      return res.status(404).json({ error: 'Usuario no encontrado' });
    }

    if (!requesterIsSuperadmin && targetUser.club_code !== requester.clubCode) {
      return res.status(403).json({
        error: 'No tienes permisos para modificar usuarios de otro club'
      });
    }
    // Proteger la jerarquía de permisos entre usuarios.
const isSelf = requester.username === oldUsername;

// Los datos personales solo puede modificarlos
// el propio titular de la cuenta.
const personalFields = [
    'fullName',
    'email',
    'dni',
    'address',
    'phone',
    'km',
    'city',
    'postalCode'
];

if (
    !isSelf &&
    personalFields.some(field =>
        Object.prototype.hasOwnProperty.call(req.body, field)
    )
) {
    return res.status(403).json({
        error: 'Los datos personales solo pueden modificarse desde el perfil del propio usuario'
    });
}

if (!requesterIsSuperadmin && !isSelf) {
    if (
        targetUser.role === 'lider' ||
        targetUser.username.toLowerCase() === 'superadmin' ||
        targetUser.club_code.toUpperCase() === 'SUPERADMIN'
    ) {
        return res.status(403).json({
            error: 'No tienes permisos para modificar este usuario'
        });
    }

    if (
        requester.role === 'administrador' &&
        targetUser.role !== 'voluntario'
    ) {
        return res.status(403).json({
            error: 'No tienes permisos para modificar este usuario'
        });
    }
}
    // Proteger la identidad estructural de la cuenta superadmin.
    if (oldUsername === 'superadmin') {
      if (newUsername !== undefined && newUsername !== 'superadmin') {
        return res.status(403).json({
          error: 'No se puede cambiar el nombre de usuario del superadministrador'
        });
      }

      if (clubCode !== undefined && clubCode !== 'SUPERADMIN') {
        return res.status(403).json({
          error: 'El superadministrador debe permanecer en el club SUPERADMIN'
        });
      }

      if (role !== undefined && role !== 'lider') {
        return res.status(403).json({
          error: 'El superadministrador debe mantener el rol de líder'
        });
      }
    }

    // Validar contraseña únicamente si se proporciona
if (password !== undefined && !isValidNewPassword(password)) {
    return res.status(400).json({
        error: 'La contraseña debe tener al menos 8 caracteres y un máximo de 72 bytes'
    });
}

// Validar datos personales
if (
    !isValidOptionalText(fullName, 200) ||
    !isValidOptionalEmail(email) ||
    !isValidOptionalText(dni, 30) ||
    !isValidOptionalText(address, 500) ||
    !isValidOptionalText(phone, 40)
) {
    return res.status(400).json({
        error: 'Los datos personales no son válidos'
    });
}

// Validar kilómetros únicamente si se proporcionan
let normalizedKm;

if (km !== undefined) {
    try {
        normalizedKm = normalizeUserKm(km);
    } catch {
        return res.status(400).json({
            error: 'Los kilómetros deben ser un número entero no negativo'
        });
    }
}
   // Cambio seguro de username mediante RPC.
if (newUsername !== undefined && newUsername !== oldUsername) {

    if (
        !isLeader ||
        requesterIsSuperadmin ||
        isSelf ||
        targetUser.club_code !== requester.clubCode ||
        !['administrador', 'voluntario'].includes(targetUser.role)
    ) {
        return res.status(403).json({
            error: 'No tienes permisos para cambiar este nombre de usuario'
        });
    }

    // Evitar actualizaciones parciales.
    if (
        [
            password,
            clubCode,
            role,
            fullName,
            email,
            dni,
            address,
            phone,
            km,
            city,
            postalCode
        ].some(value => value !== undefined)
    ) {
        return res.status(409).json({
            error: 'El cambio de nombre de usuario debe realizarse por separado'
        });
    }

    const { data: renameResult, error: renameError } =
        await supabase.rpc(
            'cambiar_username_usuario_seguro',
            {
                p_actor: requester.username,
                p_username_actual: oldUsername,
                p_username_nuevo: newUsername
            }
        );

    if (renameError) {

    if (renameError.code === '23505') {
        return res.status(409).json({
            error: 'El nombre de usuario ya está en uso o está reservado'
        });
    }

    if (renameError.code === '23514') {
        return res.status(409).json({
            error: 'No se puede cambiar el nombre de usuario mientras existan justificantes pendientes de procesar'
        });
    }

    return respondUserRpcError(
        res,
        renameError,
        'Error en cambiar_username_usuario_seguro',
        'error'
    );
}

    if (
        renameResult?.success !== true ||
        renameResult.username !== newUsername ||
        renameResult.username_anterior !== oldUsername ||
        renameResult.club_code !== targetUser.club_code
    ) {
        logSafeError(
            'Respuesta no válida de cambiar_username_usuario_seguro',
            { code: 'RPC_RESPONSE_INVALID' }
        );

        return res.status(500).json({
            error: 'No se pudo confirmar el cambio de nombre de usuario'
        });
    }

    return res.json({
        message: 'Nombre de usuario actualizado correctamente',
        user: mapUserForClient({
            ...targetUser,
            username: newUsername
        }, true)
    });
}

    // Si no se cambia el username, solo actualizar los campos proporcionados
    const updateData = {};
    if (password !== undefined) updateData.password = await hashPassword(password);

    // Proteger los cambios de club.
if (clubCode !== undefined) {
    if (
        typeof clubCode !== 'string' ||
        clubCode.trim().length === 0 ||
        clubCode !== clubCode.trim()
    ) {
        return res.status(400).json({
            error: 'El código del club no es válido'
        });
    }

    if (clubCode !== targetUser.club_code) {
        if (!requesterIsSuperadmin) {
            return res.status(403).json({
                error: 'No tienes permisos para cambiar el club del usuario'
            });
        }

        return res.status(409).json({
            error: 'El traslado de usuarios entre clubes requiere un procedimiento seguro'
        });
    }
}

    // Validar los cambios de rol; la escritura se delega a la RPC segura.
const roleChanged = role !== undefined && role !== targetUser.role;

if (role !== undefined) {
    const allowedRoles = ['lider', 'administrador', 'voluntario'];

    if (!allowedRoles.includes(role)) {
        return res.status(400).json({
            error: 'Rol no válido'
        });
    }

    if (roleChanged) {
        if (!isLeader) {
            return res.status(403).json({
                error: 'No tienes permisos para cambiar el rol'
            });
        }

        if (isSelf) {
            return res.status(403).json({
                error: 'No puedes modificar tu propio rol'
            });
        }

        if (role === 'lider' && !requesterIsSuperadmin) {
            return res.status(403).json({
                error: 'Solo el superadministrador puede asignar el rol de líder'
            });
        }
        if (
            [password, fullName, email, dni, address, phone, km, city, postalCode]
                .some(value => value !== undefined)
        ) {
            return res.status(409).json({
                error: 'No se puede combinar un cambio de rol con cambios de perfil'
            });
        }
    }
}
    if (fullName !== undefined) updateData.full_name = fullName;
    if (email !== undefined) updateData.email = email;
    if (dni !== undefined) updateData.dni = dni;
    if (address !== undefined) updateData.address = address;
    if (phone !== undefined) updateData.phone = phone;
    if (city !== undefined) updateData.city = city;
    if (postalCode !== undefined) updateData.postal_code = postalCode;
    if (km !== undefined) updateData.km = normalizedKm;

    if (roleChanged) {
      const { data: roleResult, error: roleError } = await supabase.rpc(
        'cambiar_rol_usuario_seguro',
        {
          p_solicitante: requester.username,
          p_username: oldUsername,
          p_nuevo_rol: role
        }
      );
      if (roleError) {
        return respondUserRpcError(
          res,
          roleError,
          'Error en cambiar_rol_usuario_seguro',
          'error'
        );
      }
      if (
        roleResult?.success !== true ||
        roleResult.username !== oldUsername ||
        roleResult.role !== role
      ) {
        logSafeError('Respuesta no válida de cambiar_rol_usuario_seguro', {
          code: 'RPC_RESPONSE_INVALID'
        });
        return res.status(500).json({
          error: 'No se pudo confirmar la actualización del usuario'
        });
      }

      return res.json({
        message: 'Usuario actualizado exitosamente',
        user: mapUserForClient({ ...targetUser, role }, true)
      });
    }

    if (Object.keys(updateData).length === 0) {
      const { data: unchangedUser, error: unchangedError } = await supabase
        .from('users')
        .select('*')
        .eq('username', oldUsername)
        .single();

      if (unchangedError) throw unchangedError;

      return res.json({ message: 'Sin cambios para actualizar', user: mapUserForClient(unchangedUser, true) });
    }

    const { data, error } = await supabase
      .from('users')
      .update(updateData)
      .eq('username', oldUsername)
      .select()
      .single();

    if (error) throw error;

    res.json({ message: 'Usuario actualizado exitosamente', user: mapUserForClient(data, true) });
  } catch (error) {
    logSafeError('Error al actualizar usuario:', error);

    if (error?.code === '23505') {
        return res.status(409).json({
            error: 'Los datos coinciden con otro registro existente'
        });
    }

    return res.status(500).json({
        error: 'No se pudo actualizar el usuario'
    });
}
});

app.delete('/api/users/:username', requireAuthenticated, (_req, res) => {
  return res.status(410).json({
    message: 'La eliminación directa de usuarios está deshabilitada'
  });
});

// Eliminar permanentemente un ex-miembro junto con todos sus formularios
app.delete('/api/users/:username/permanent', requireRole(['lider', 'administrador']), async (req, res) => {
  try {
    const { username } = req.params;
    const requester = req.requester || getRequesterIdentity(req);
    if (!requester.username) {
      return res.status(401).json({ message: 'Autenticación requerida' });
    }

    const { data, error } = await supabase.rpc('eliminar_usuario_seguro', {
      p_solicitante: requester.username,
      p_username: username
    });
    if (error) {
      return respondUserRpcError(
        res,
        error,
        'Error en eliminar_usuario_seguro'
      );
    }
    if (data?.success !== true || data.codigo !== 'ELIMINADO') {
      logSafeError('Respuesta no válida de eliminar_usuario_seguro', {
        code: 'RPC_RESPONSE_INVALID'
      });
      return res.status(500).json({
        message: 'No se pudo confirmar la eliminación del usuario'
      });
    }

    return res.json({
      message: `Usuario ${username} y sus formularios eliminados. Los justificantes se procesarán posteriormente mediante la cola segura.`
    });
  } catch (error) {
    return respondUserRpcError(
      res,
      error,
      'Error al eliminar usuario permanentemente'
    );
  }
});

// Endpoint para cambiar el estado activo del usuario
app.patch('/api/users/:username/toggle-access', requireRole(['lider', 'administrador']), async (req, res) => {
  try {
    const { username } = req.params;
    const data = await callUserStateRpc(
      req,
      res,
      username,
      'toggle_access'
    );
    if (!data) return;
    if (typeof data.active !== 'boolean') {
      logSafeError('Respuesta no válida de cambio de acceso', {
        code: 'RPC_RESPONSE_INVALID'
      });
      return res.status(500).json({
        message: 'No se pudo confirmar el cambio de acceso'
      });
    }

    return res.json({
      message: `Acceso ${data.active ? 'permitido' : 'denegado'} exitosamente`,
      active: data.active
    });
  } catch (error) {
    return respondUserRpcError(
      res,
      error,
      'Error al cambiar estado de acceso'
    );
  }
});
// Dar de baja a un usuario del club (sin borrar)
app.patch('/api/users/:username/leave', requireRole(['lider', 'administrador']), async (req, res) => {
  try {
    const { username } = req.params;
    const data = await callUserStateRpc(req, res, username, 'leave');
    if (!data) return;

    if (!data.left_at || Number.isNaN(new Date(data.left_at).getTime())) {
      logSafeError('Respuesta no válida de baja de usuario', {
        code: 'RPC_RESPONSE_INVALID'
      });
      return res.status(500).json({
        message: 'No se pudo confirmar la baja del usuario'
      });
    }

    const parts = new Intl.DateTimeFormat('en-GB', {
      timeZone: 'Europe/Madrid',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit'
    }).formatToParts(new Date(data.left_at));
    const dateParts = Object.fromEntries(
      parts.map(({ type, value }) => [type, value])
    );
    const leftAt = `${dateParts.year}-${dateParts.month}-${dateParts.day}`;

    return res.json({
      message: 'Usuario dado de baja del club',
      leftAt
    });
  } catch (error) {
    return respondUserRpcError(res, error, 'Error al dar de baja');
  }
});

// Readmitir a un usuario al club
app.patch('/api/users/:username/readmit', requireRole(['lider', 'administrador']), async (req, res) => {
  try {
    const { username } = req.params;
    const data = await callUserStateRpc(req, res, username, 'readmit');
    if (!data) return;

    return res.json({ message: 'Usuario readmitido en el club' });
  } catch (error) {
    return respondUserRpcError(res, error, 'Error al readmitir');
  }
});
// ========== CONFIGURACIÓN ECONÓMICA ==========
// Validar los parámetros comunes de configuración económica masiva.
function validateConfiguracionEconomicaMasiva(body) {
  const {
    usernames,
    year_inicio,
    month_inicio,
    year_fin,
    month_fin,
    importe_semanal,
    actualizar_pendientes,
    actualizar_completados,
    actualizar_configuracion
  } = body || {};

  // Validar selección de voluntarios.
  if (
    !Array.isArray(usernames) ||
    usernames.length === 0 ||
    usernames.some(
      username =>
        typeof username !== 'string' ||
        !username.trim()
    ) ||
    new Set(usernames).size !== usernames.length
  ) {
    return 'La selección de voluntarios no es válida';
  }

  // Validar periodo inicial.
  if (
    !Number.isInteger(year_inicio) ||
    year_inicio < 2000 ||
    year_inicio > 2100 ||
    !Number.isInteger(month_inicio) ||
    month_inicio < 0 ||
    month_inicio > 11
  ) {
    return 'El periodo inicial no es válido';
  }

  // Validar que el periodo final esté completo.
  if ((year_fin === null) !== (month_fin === null)) {
    return 'El periodo final está incompleto';
  }

  // Validar periodo final, si existe.
  if (year_fin !== null) {
    if (
      !Number.isInteger(year_fin) ||
      year_fin < 2000 ||
      year_fin > 2100 ||
      !Number.isInteger(month_fin) ||
      month_fin < 0 ||
      month_fin > 11
    ) {
      return 'El periodo final no es válido';
    }

    if (
      year_fin * 12 + month_fin <
      year_inicio * 12 + month_inicio
    ) {
      return 'El periodo final es anterior al inicial';
    }

    if (year_fin === 2100 && month_fin === 11) {
      return 'El periodo final no permite restaurar la configuración posterior';
    }
  }

  // Validar importe semanal.
  if (
    typeof importe_semanal !== 'number' ||
    !Number.isFinite(importe_semanal) ||
    importe_semanal < 0 ||
    importe_semanal > 99999999.99 ||
    !/^\d+(?:\.\d{1,2})?$/.test(
      String(importe_semanal)
    )
  ) {
    return 'El importe semanal no es válido';
  }

  // Validar opciones de actualización.
  if (
    typeof actualizar_pendientes !== 'boolean' ||
    typeof actualizar_completados !== 'boolean' ||
    typeof actualizar_configuracion !== 'boolean'
  ) {
    return 'Las opciones de actualización no son válidas';
  }

  if (
    !actualizar_pendientes &&
    !actualizar_completados &&
    !actualizar_configuracion
  ) {
    return 'Debes seleccionar al menos una opción de actualización';
  }

  return null;
}
// Consultar la configuración económica masiva del club.
app.get(
  '/api/configuracion-economica/masiva',
  requireRole(['lider']),
  async (req, res) => {
    try {
      const requester = req.requester;

      if (!requester?.username) {
        return res.status(401).json({
          message: 'Autenticación requerida'
        });
      }

      if (
        isSuperadmin(requester) ||
        isReservedClubCode(requester.clubCode)
      ) {
        return res.status(403).json({
          message: 'Acceso denegado'
        });
      }

      const { year, month } = req.query;

      if (
        typeof year !== 'string' ||
        typeof month !== 'string' ||
        !/^\d{4}$/.test(year) ||
        !/^\d{1,2}$/.test(month) ||
        Number(year) < 2000 ||
        Number(year) > 2100 ||
        Number(month) < 0 ||
        Number(month) > 11
      ) {
        return res.status(400).json({
          message: 'El periodo seleccionado no es válido'
        });
      }

      const { data, error } = await supabase.rpc(
        'consultar_configuracion_economica_masiva_seguro',
        {
          p_actor: requester.username,
          p_year: Number(year),
          p_month: Number(month)
        }
      );

      if (error) {
        return respondUserRpcError(
          res,
          error,
          'Error consultando configuración económica masiva'
        );
      }

      if (
  data?.success !== true ||
  data.club_code !== requester.clubCode ||
  data.year !== Number(year) ||
  data.month !== Number(month) ||
  !Array.isArray(data.voluntarios) ||
  data.voluntarios.some(voluntario =>
    !voluntario ||
    typeof voluntario.username !== 'string' ||
    !voluntario.username.trim() ||
    voluntario.year !== Number(year) ||
    voluntario.month !== Number(month) ||
    typeof voluntario.importe_semanal !== 'number' ||
    !Number.isFinite(voluntario.importe_semanal) ||
    voluntario.importe_semanal < 0 ||
    voluntario.importe_semanal > 99999999.99 ||
    !['sin_realizar', 'pendiente', 'completado'].includes(
      voluntario.estado
    )
  ) ||
  new Set(
    data.voluntarios.map(voluntario => voluntario.username)
  ).size !== data.voluntarios.length
) {
        logSafeError(
          'Respuesta no válida de configuración económica masiva',
          { code: 'RPC_RESPONSE_INVALID' }
        );

        return res.status(500).json({
          message: 'No se pudo consultar la configuración económica masiva'
        });
      }

      return res.json(data);

    } catch (error) {
      return respondUserRpcError(
        res,
        error,
        'Error al consultar configuración económica masiva'
      );
    }
  }
);
// Generar una vista previa de la configuración económica masiva.
app.post(
  '/api/configuracion-economica/masiva/preview',
  requireRole(['lider']),
  async (req, res) => {
    try {
      const requester = req.requester;

      if (!requester?.username) {
        return res.status(401).json({
          message: 'Autenticación requerida'
        });
      }

      if (
        isSuperadmin(requester) ||
        isReservedClubCode(requester.clubCode)
      ) {
        return res.status(403).json({
          message: 'Acceso denegado'
        });
      }

      const validationError =
        validateConfiguracionEconomicaMasiva(req.body);

      if (validationError) {
        return res.status(400).json({
          message: validationError
        });
      }

      const {
        usernames,
        year_inicio,
        month_inicio,
        year_fin,
        month_fin,
        importe_semanal,
        actualizar_pendientes,
        actualizar_completados,
        actualizar_configuracion
      } = req.body;

      const { data, error } = await supabase.rpc(
        'configurar_importes_masivos_seguro',
        {
          p_actor: requester.username,
          p_usernames: usernames,
          p_year_inicio: year_inicio,
          p_month_inicio: month_inicio,
          p_year_fin: year_fin,
          p_month_fin: month_fin,
          p_importe: importe_semanal,
          p_actualizar_pendientes: actualizar_pendientes,
          p_actualizar_completados: actualizar_completados,
          p_actualizar_configuracion: actualizar_configuracion,
          p_confirmar_completados: false,
          p_huella_esperada: null,
          p_solo_vista_previa: true
        }
      );

      if (error) {
        return respondUserRpcError(
          res,
          error,
          'Error generando vista previa económica masiva'
        );
      }

      if (
        data?.success !== true ||
        data.vista_previa !== true ||
        typeof data.huella !== 'string' ||
        !/^[0-9a-f]{64}$/.test(data.huella) ||
        data.periodo_indefinido !== (year_fin === null) ||
        data.actualizar_configuracion !== actualizar_configuracion ||
        data.club_code !== requester.clubCode ||
        data.year_inicio !== year_inicio ||
        data.month_inicio !== month_inicio ||
        data.year_fin !== year_fin ||
        data.month_fin !== month_fin ||
        data.importe_semanal !== importe_semanal ||
        !Array.isArray(data.resultados) ||
        data.voluntarios_seleccionados !== usernames.length ||
        data.resultados.length !== usernames.length ||
        !Number.isInteger(data.pendientes_afectados) ||
        data.pendientes_afectados < 0 ||
        !Number.isInteger(data.completados_afectados) ||
        data.completados_afectados < 0 ||
        !Number.isInteger(data.formularios_afectados) ||
        data.formularios_afectados < 0 ||
        data.formularios_afectados !== data.pendientes_afectados + data.completados_afectados ||
        (!actualizar_pendientes && data.pendientes_afectados !== 0) ||
        (!actualizar_completados && data.completados_afectados !== 0) ||
        !Number.isInteger(data.configuraciones_posteriores_sustituidas) ||
        data.configuraciones_posteriores_sustituidas < 0 ||
        (data.sin_realizar !== null && (!Number.isInteger(data.sin_realizar) || data.sin_realizar < 0)) ||
        data.resultados.some(resultado =>
          !resultado ||
          !usernames.includes(resultado.username) ||
          resultado.importe_nuevo !== importe_semanal ||
          !Number.isInteger(resultado.pendientes_afectados) ||
          resultado.pendientes_afectados < 0 ||
          !Number.isInteger(resultado.completados_afectados) ||
          resultado.completados_afectados < 0 ||
          !Array.isArray(resultado.configuraciones_posteriores_sustituidas)
        ) ||
        new Set(data.resultados.map(resultado => resultado.username)).size !== usernames.length ||
        data.resultados.reduce((total, resultado) => total + resultado.pendientes_afectados, 0) !== data.pendientes_afectados ||
        data.resultados.reduce((total, resultado) => total + resultado.completados_afectados, 0) !== data.completados_afectados ||
        data.resultados.reduce((total, resultado) => total + resultado.configuraciones_posteriores_sustituidas.length, 0) !== data.configuraciones_posteriores_sustituidas
      ) {
        logSafeError(
          'Respuesta no válida de vista previa económica',
          { code: 'RPC_RESPONSE_INVALID' }
        );

        return res.status(500).json({
          message: 'No se pudo generar la vista previa'
        });
      }

      return res.json(data);

    } catch (error) {
      return respondUserRpcError(
        res,
        error,
        'Error al generar vista previa económica masiva'
      );
    }
  }
);
// Confirmar y aplicar la configuración económica masiva.
app.post(
  '/api/configuracion-economica/masiva/confirmar',
  requireRole(['lider']),
  async (req, res) => {
    try {
      const requester = req.requester;

      if (!requester?.username) {
        return res.status(401).json({
          message: 'Autenticación requerida'
        });
      }

      if (
        isSuperadmin(requester) ||
        isReservedClubCode(requester.clubCode)
      ) {
        return res.status(403).json({
          message: 'Acceso denegado'
        });
      }

      const validationError =
        validateConfiguracionEconomicaMasiva(req.body);

      if (validationError) {
        return res.status(400).json({
          message: validationError
        });
      }

      const {
        usernames,
        year_inicio,
        month_inicio,
        year_fin,
        month_fin,
        importe_semanal,
        actualizar_pendientes,
        actualizar_completados,
        actualizar_configuracion,
        confirmar_completados,
        huella
      } = req.body;

      // Validar la huella obtenida en la vista previa.
      if (
        typeof huella !== 'string' ||
        !/^[0-9a-f]{64}$/.test(huella)
      ) {
        return res.status(400).json({
          message: 'Debes generar una vista previa antes de confirmar'
        });
      }

      // Validar la confirmación de formularios completados.
      if (typeof confirmar_completados !== 'boolean') {
        return res.status(400).json({
          message: 'La confirmación de completados no es válida'
        });
      }

      if (
        actualizar_completados &&
        !confirmar_completados
      ) {
        return res.status(400).json({
          message: 'Debes confirmar la modificación de formularios completados'
        });
      }

      const { data, error } = await supabase.rpc(
        'configurar_importes_masivos_seguro',
        {
          p_actor: requester.username,
          p_usernames: usernames,
          p_year_inicio: year_inicio,
          p_month_inicio: month_inicio,
          p_year_fin: year_fin,
          p_month_fin: month_fin,
          p_importe: importe_semanal,
          p_actualizar_pendientes: actualizar_pendientes,
          p_actualizar_completados: actualizar_completados,
          p_actualizar_configuracion: actualizar_configuracion,
          p_confirmar_completados: confirmar_completados,
          p_huella_esperada: huella,
          p_solo_vista_previa: false
        }
      );

      if (error) {
        return respondUserRpcError(
          res,
          error,
          'Error confirmando configuración económica masiva'
        );
      }

      if (
        data?.success !== true ||
        typeof data.operacion_id !== 'string' ||
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(data.operacion_id) ||
        data.club_code !== requester.clubCode ||
        data.year_inicio !== year_inicio ||
        data.month_inicio !== month_inicio ||
        data.year_fin !== year_fin ||
        data.month_fin !== month_fin ||
        data.importe_semanal !== importe_semanal ||
        !Array.isArray(data.resultados) ||
        data.voluntarios_seleccionados !== usernames.length ||
        data.resultados.length !== usernames.length ||
        !Number.isInteger(data.pendientes_actualizados) ||
        data.pendientes_actualizados < 0 ||
        !Number.isInteger(data.completados_actualizados) ||
        data.completados_actualizados < 0 ||
        !Number.isInteger(data.formularios_actualizados) ||
        data.formularios_actualizados < 0 ||
        data.formularios_actualizados !== data.pendientes_actualizados + data.completados_actualizados ||
        (!actualizar_pendientes && data.pendientes_actualizados !== 0) ||
        (!actualizar_completados && data.completados_actualizados !== 0) ||
        data.resultados.some(resultado =>
          !resultado ||
          !usernames.includes(resultado.username) ||
          resultado.importe_nuevo !== importe_semanal ||
          !Number.isInteger(resultado.pendientes_actualizados) ||
          resultado.pendientes_actualizados < 0 ||
          !Number.isInteger(resultado.completados_actualizados) ||
          resultado.completados_actualizados < 0 ||
          typeof resultado.configuracion_modificada !== 'boolean' ||
          (!actualizar_configuracion && resultado.configuracion_modificada) ||
          !Number.isInteger(resultado.formularios_actualizados) ||
          resultado.formularios_actualizados !== resultado.pendientes_actualizados + resultado.completados_actualizados
        ) ||
        new Set(data.resultados.map(resultado => resultado.username)).size !== usernames.length ||
        data.resultados.reduce((total, resultado) => total + resultado.pendientes_actualizados, 0) !== data.pendientes_actualizados ||
        data.resultados.reduce((total, resultado) => total + resultado.completados_actualizados, 0) !== data.completados_actualizados
      ) {
        logSafeError(
          'Respuesta no válida de confirmación económica masiva',
          { code: 'RPC_RESPONSE_INVALID' }
        );

        return res.status(500).json({
          message: 'No se pudo verificar el resultado de la operación. Recarga los datos antes de volver a intentarlo'
        });
      }

      return res.json({
        ...data,
        message: 'Configuración económica actualizada correctamente'
      });

    } catch (error) {
      return respondUserRpcError(
        res,
        error,
        'Error al confirmar configuración económica masiva'
      );
    }
  }
);
// ========== CLUBES ==========
app.get('/api/clubs/me', requireAuthenticated, async (req, res) => {
  try {
    const requester = req.requester || getRequesterIdentity(req);

    if (!requester.clubCode) {
      return res.status(403).json({
        message: 'No se ha podido identificar el club del usuario'
      });
    }

    const { data, error } = await supabase
      .from('clubs')
      .select('*')
      .eq('club_code', requester.clubCode)
      .maybeSingle();

    if (error) {
      throw error;
    }

    if (!data) {
      return res.status(404).json({ message: 'Club no encontrado' });
    }

    res.json(data);
  } catch (error) {
    logSafeError('Error al obtener el club del usuario:', error);
    res.status(500).json({
      message: 'Error al obtener el club',
      error: 'Error interno del servidor'
    });
  }
});
app.get('/api/clubs', requireSuperadmin, async (req, res) => {
  try {
    const { data, error } = await supabase
      .from('clubs')
      .select('*')
      .order('club_code');

    if (error) throw error;

    res.json(data);
  } catch (error) {
    logSafeError('Error al obtener clubes:', error);
    res.status(500).json({ message: 'Error al obtener clubes', error: 'Error interno del servidor' });
  }
});
// Subir o sustituir el escudo de un club
app.post(
  '/api/clubs/:club_code/shield',
  requireSuperadmin,
  protectReservedClub,
  clubShieldUpload.single('shield'),
  async (req, res) => {
    try {
      const { club_code } = req.params;

      if (!req.file) {
        return res.status(400).json({
          message: 'Debes seleccionar una imagen para el escudo'
        });
      }

      if (!isValidClubShield(req.file)) {
        return res.status(400).json({
          message: 'El archivo no contiene una imagen válida'
        });
      }

      const { data: club, error: clubError } = await supabase
        .from('clubs')
        .select('club_code, shield_url')
        .eq('club_code', club_code)
        .maybeSingle();

      if (clubError) throw clubError;

      if (!club) {
        return res.status(404).json({
          message: 'Club no encontrado'
        });
      }

      const oldFilePath = club.shield_url
        ? getClubShieldStoragePath(club.shield_url, club_code)
        : null;

      if (club.shield_url && !oldFilePath) {
        return res.status(409).json({
          message: 'El escudo existente tiene una referencia no válida'
        });
      }

      const extensionByMime = {
        'image/jpeg': 'jpg',
        'image/png': 'png',
        'image/webp': 'webp'
      };

      if (!/^[a-zA-Z0-9_-]+$/.test(club_code)) {
        return res.status(400).json({
          message: 'El código del club no es válido para almacenar escudos'
        });
      }

      const extension = extensionByMime[req.file.mimetype];
      const filePath = `shields/${club_code}-${crypto.randomUUID()}.${extension}`;
            const { data: shieldOperation, error: operationError } =
        await supabase
          .from('operaciones_escudos')
          .insert({
            club_code: club_code,
            storage_path: filePath,
            estado: 'pendiente'
          })
          .select('id')
          .single();

      if (operationError) {
        throw operationError;
      }

      if (!shieldOperation?.id) {
        throw new Error('OPERACION_ESCUDO_NO_REGISTRADA');
      }
      const { error: uploadError } = await supabase.storage
        .from(CLUB_ASSETS_BUCKET)
        .upload(filePath, req.file.buffer, {
          contentType: req.file.mimetype,
          cacheControl: '3600',
          upsert: false
        });

      if (uploadError) {
        throw uploadError;
      }

      const { data: publicUrlData } = supabase.storage
        .from(CLUB_ASSETS_BUCKET)
        .getPublicUrl(filePath);

      const newShieldUrl = publicUrlData.publicUrl;

            const { data: confirmation, error: confirmationError } =
        await supabase.rpc('confirmar_escudo_seguro', {
          p_operacion_id: shieldOperation.id,
          p_club_code: club_code,
          p_url_anterior: club.shield_url,
          p_url_nueva: newShieldUrl,
          p_storage_origin: new URL(process.env.SUPABASE_URL).origin
        });

      if (confirmationError) {
        throw confirmationError;
      }

      if (confirmation?.estado !== 'OK') {
        if ([
  'CONFLICTO_CONCURRENCIA',
  'OPERACION_NO_VALIDA',
  'URL_ANTERIOR_NO_VALIDA',
  'RUTA_ANTERIOR_NO_VALIDA',
  'OPERACION_ANTERIOR_NO_VALIDA'
].includes(confirmation?.estado)) {
          return res.status(409).json({
            message: 'El escudo ha cambiado durante la operacion. Recarga los datos.'
          });
        }

        if (confirmation?.estado === 'CLUB_NO_ENCONTRADO') {
          return res.status(404).json({
            message: 'Club no encontrado'
          });
        }

        throw new Error('CONFIRMACION_ESCUDO_NO_COMPLETADA');
      }

      const updatedClub = confirmation.club;

      if (!updatedClub) {
        throw new Error('CONFIRMACION_ESCUDO_SIN_CLUB');
      }

      res.json({
        message: 'Escudo actualizado correctamente',
        club: updatedClub
      });
    } catch (error) {
      logSafeError('Error al actualizar el escudo del club:', error);
      res.status(500).json({
        message: 'Error al actualizar el escudo del club',
        error: 'Error interno del servidor'
      });
    }
  }
);
// Eliminar el escudo de un club
app.delete('/api/clubs/:club_code/shield', requireSuperadmin, protectReservedClub, async (req, res) => {
  try {
    const { club_code } = req.params;

    const { data: club, error: clubError } = await supabase
      .from('clubs')
      .select('club_code, shield_url')
      .eq('club_code', club_code)
      .maybeSingle();

    if (clubError) throw clubError;

    if (!club) {
      return res.status(404).json({
        message: 'Club no encontrado'
      });
    }

    if (!club.shield_url) {
      return res.status(400).json({
        message: 'El club no tiene ningún escudo'
      });
    }

    const oldFilePath = getClubShieldStoragePath(
      club.shield_url,
      club_code
    );

    if (!oldFilePath) {
      return res.status(409).json({
        message: 'El escudo existente tiene una referencia no válida'
      });
    }

        const { data: result, error: unlinkError } =
      await supabase.rpc('desvincular_escudo_seguro', {
        p_club_code: club_code,
        p_url_anterior: club.shield_url,
        p_storage_path: oldFilePath,
        p_storage_origin: new URL(process.env.SUPABASE_URL).origin
      });

    if (unlinkError) {
      throw unlinkError;
    }

    if (result?.estado === 'CLUB_NO_ENCONTRADO') {
      return res.status(404).json({
        message: 'Club no encontrado'
      });
    }

    if ([
      'CONFLICTO_CONCURRENCIA',
      'OPERACION_NO_VALIDA',
      'RUTA_NO_VALIDA',
      'URL_NO_VALIDA'
    ].includes(result?.estado)) {
      return res.status(409).json({
        message: 'No se puede desvincular el escudo. Recarga los datos.'
      });
    }

    if (result?.estado !== 'OK' || !result.club) {
      throw new Error('DESVINCULACION_ESCUDO_NO_COMPLETADA');
    }

    const updatedClub = result.club;

        res.json({
      message: 'Escudo desvinculado correctamente',
      cleanupPending: true,
      club: updatedClub
    });
  } catch (error) {
    logSafeError('Error al eliminar el escudo del club:', error);
    res.status(500).json({
      message: 'Error al eliminar el escudo del club',
      error: 'Error interno del servidor'
    });
  }
});

app.post('/api/clubs', requireSuperadmin, async (req, res) => {
  try {
        if (
      !req.body ||
      typeof req.body !== 'object' ||
      Array.isArray(req.body)
    ) {
      return res.status(400).json({
        message: 'Datos del club no válidos'
      });
    }
    const {
      club_code,
      club_name,
      nom_presidente,
      dni_presidente,
      legal_name,
      registered_address,
      registry_name,
      registry_section,
      registry_number,
      registry_date,
      signature_city,
      color_primary,
      color_secondary,
      text_color,
      accent_color
    } = req.body;

    if (isReservedClubCode(club_code)) {
      return res.status(403).json({
        message: 'No se puede crear un club con el código reservado SUPERADMIN'
      });
    }
    if (!isValidClubCode(club_code)) {
  return res.status(400).json({
    message: 'Código del club no válido'
  });
}

if (!isValidClubName(club_name)) {
  return res.status(400).json({
    message: 'Nombre del club no válido'
  });
}

const validationError = validateClubFields(req.body);

if (validationError) {
  return res.status(400).json({
    message: validationError
  });
}

    const { data, error } = await supabase
      .from('clubs')
      .insert([{
  club_code,
  club_name,
  nom_presidente:  nom_presidente  || '',
  dni_presidente:  dni_presidente  || '',
  legal_name: legal_name || null,
  registered_address: registered_address || null,
  registry_name: registry_name || null,
  registry_section: registry_section || null,
  registry_number: registry_number || null,
  registry_date: registry_date || null,
  signature_city: signature_city || null,
  color_primary:   color_primary   || '#004d40',
  color_secondary: color_secondary || '#1b5e20',
  text_color:      text_color      || '#f5f5f5',
  accent_color:    accent_color    || '#26a69a'
}])
         .select()
      .single();

    if (error?.code === '23505') {
      return res.status(409).json({
        message: 'El código del club ya existe, es equivalente a otro o ha sido retirado permanentemente'
      });
    }

    if (error) throw error;

    res.status(201).json(data);
  } catch (error) {
    logSafeError('Error al crear club:', error);
    res.status(500).json({ message: 'Error al crear club', error: 'Error interno del servidor' });
  }
});

app.patch('/api/clubs/:club_code', requireAuthenticated, protectReservedClub, async (req, res) => {
  try {
        const requester = req.requester || getRequesterIdentity(req);
        const requesterIsSuperadmin = isSuperadmin(requester);

        if (
          !requesterIsSuperadmin &&
          (requester.role !== 'lider' || !requester.clubCode)
        ) {
          return res.status(403).json({
            message: 'Solo el líder de su club puede editar estos datos'
          });
        }

        if (
          !requesterIsSuperadmin &&
          requester.clubCode !== req.params.club_code
        ) {
          return res.status(403).json({
            message: 'No autorizado para editar otro club'
          });
        }

        if (
      !req.body ||
      typeof req.body !== 'object' ||
      Array.isArray(req.body)
    ) {
      return res.status(400).json({
        message: 'Datos del club no válidos'
      });
    }
        if (!isValidClubCode(req.params.club_code)) {
      return res.status(400).json({
        message: 'Código del club no válido'
      });
    }

    if (
      Object.prototype.hasOwnProperty.call(
        req.body || {},
        'club_code'
      )
    ) {
      return res.status(403).json({
        message: 'No se permite modificar el código del club'
      });
    }

    const validationError = validateClubFields(req.body || {});

    if (validationError) {
      return res.status(400).json({
        message: validationError
      });
    }
    const {
      club_name,
      nom_presidente,
      dni_presidente,
      legal_name,
      registered_address,
      registry_name,
      registry_section,
      registry_number,
      registry_date,
      signature_city,
      color_primary,
      color_secondary,
      text_color,
      accent_color
    } = req.body;

    if (!requesterIsSuperadmin) {
      const leaderAllowedFields = new Set([
        'club_name',
        'nom_presidente',
        'dni_presidente',
        'legal_name',
        'registered_address',
        'registry_name',
        'registry_section',
        'registry_number',
        'registry_date',
        'signature_city'
      ]);

      const hasProtectedField = Object.keys(req.body).some(
        field => !leaderAllowedFields.has(field)
      );

      if (hasProtectedField) {
        return res.status(403).json({
          message: 'El líder no puede modificar campos protegidos del club'
        });
      }
    }

    const updateData = {};
    if (club_name       !== undefined) updateData.club_name       = club_name;
    if (nom_presidente  !== undefined) updateData.nom_presidente  = nom_presidente;
    if (dni_presidente  !== undefined) updateData.dni_presidente  = dni_presidente;
    if (legal_name !== undefined) updateData.legal_name = legal_name;
    if (registered_address !== undefined) updateData.registered_address = registered_address;
    if (registry_name !== undefined) updateData.registry_name = registry_name;
    if (registry_section !== undefined) updateData.registry_section = registry_section;
    if (registry_number !== undefined) updateData.registry_number = registry_number;
    if (registry_date !== undefined) {
      updateData.registry_date = registry_date === '' ? null : registry_date;
    }
    if (signature_city !== undefined) updateData.signature_city = signature_city;
    if (color_primary   !== undefined) updateData.color_primary   = color_primary;
    if (color_secondary !== undefined) updateData.color_secondary = color_secondary;
    if (text_color      !== undefined) updateData.text_color      = text_color;
    if (accent_color    !== undefined) updateData.accent_color    = accent_color;

    if (Object.keys(updateData).length === 0) {
      return res.status(400).json({
        message: 'No se proporcionaron campos válidos para actualizar'
      });
    }
    const { data, error } = await supabase
      .from('clubs')
      .update(updateData)
      .eq('club_code', req.params.club_code)
      .select();

    if (error) throw error;

    if (!data || data.length === 0) {
      return res.status(404).json({
        message: 'Club no encontrado'
      });
    }

    res.json(data[0]);
  } catch (error) {
    logSafeError('Error al actualizar club:', error);
    res.status(500).json({ message: 'Error al actualizar club', error: 'Error interno del servidor' });
  }
});

app.delete('/api/clubs/:club_code', requireSuperadmin, protectReservedClub, async (req, res) => {
  try {
    const { club_code } = req.params;

    if (!isValidClubCode(club_code)) {
      return res.status(400).json({
        message: 'Código del club no válido'
      });
    }

    const { data: result, error } = await supabase.rpc(
      'eliminar_club_seguro',
      {
        p_club_code: club_code,
        p_storage_origin: new URL(process.env.SUPABASE_URL).origin
      }
    );

    if (error) throw error;

    switch (result?.estado) {
      case 'CLUB_NO_VALIDO':
        return res.status(400).json({
          message: 'Código del club no válido'
        });

      case 'CLUB_RESERVADO':
        return res.status(403).json({
          message: 'No se puede eliminar el club reservado del sistema'
        });

      case 'CLUB_NO_ENCONTRADO':
        return res.status(404).json({
          message: 'Club no encontrado'
        });

      case 'USUARIOS_ASOCIADOS':
        return res.status(409).json({
          message: 'No se puede eliminar el club porque todavía tiene usuarios asociados'
        });

      case 'REFERENCIAS_ASOCIADAS':
        return res.status(409).json({
          message: 'El club todavía tiene referencias asociadas'
        });

      case 'ESCUDO_NO_VALIDO':
        return res.status(409).json({
          message: 'No se puede eliminar el club porque su escudo requiere revisión'
        });

      case 'OK':
        if (
          result.club_code !== club_code ||
          typeof result.cleanup_pending !== 'boolean'
        ) {
          throw new Error('RESPUESTA_ELIMINACION_NO_VALIDA');
        }

        return res.json({
          message: 'Club eliminado exitosamente',
          cleanupPending: result.cleanup_pending
        });

      default:
        throw new Error('ELIMINACION_CLUB_NO_COMPLETADA');
    }

  } catch (error) {
    logSafeError('Error al eliminar club:', error);

    return res.status(500).json({
      message: 'Error al eliminar club',
      error: 'Error interno del servidor'
    });
  }
});

// ========== FORMULARIOS ==========
app.post(
  '/api/formularios/:username/archivo',
  requireAuthenticated,
  ticketUpload.single('file'),
  async (req, res) => {
    try {
      const requester = req.requester || getRequesterIdentity(req);
      const targetUsername = req.params.username;

      const year = Number.parseInt(req.body?.year, 10);
      const month = Number.parseInt(req.body?.month, 10);
      const category = req.body?.category;
      const baseName = normalizeStoragePart(req.body?.baseName);

      if (!req.file) {
        return res.status(400).json({ message: 'Archivo obligatorio' });
      }
      if (!isValidTicketFile(req.file)) {
        return res.status(400).json({
          message: 'El contenido del archivo no coincide con un formato permitido'
        });
      }

      if (!Number.isInteger(year) || year < 2000 || year > 2100) {
        return res.status(400).json({ message: 'Año no válido' });
      }

      if (!Number.isInteger(month) || month < 0 || month > 11) {
        return res.status(400).json({ message: 'Mes no válido' });
      }

      const allowedCategories = {
        transporte: 'transporte',
        dietas: 'dietas'
      };

      const storageCategory = allowedCategories[category];

      if (!storageCategory) {
        return res.status(400).json({ message: 'Categoría no válida' });
      }

      const { data: targetUser, error: targetUserError } = await supabase
        .from('users')
        .select('username, club_code, storage_key')
        .eq('username', targetUsername)
        .maybeSingle();

      if (targetUserError) {
        throw targetUserError;
      }

      if (!targetUser) {
        return res.status(404).json({ message: 'Usuario no encontrado' });
      }

      const isSelf = requester.username === targetUser.username;
      const isManager = isManagerRole(requester.role);

      if (!isSelf && !isManager) {
        return res.status(403).json({
          message: 'No autorizado para subir archivos de otros usuarios'
        });
      }

      if (isManager && !isSuperadmin(requester)) {
        if (
          !requester.clubCode ||
          !targetUser.club_code ||
          requester.clubCode !== targetUser.club_code
        ) {
          return res.status(403).json({
            message: 'No autorizado para subir archivos de otro club'
          });
        }
      }

      if (!targetUser.club_code) {
        return res.status(400).json({
          message: 'El usuario no tiene un club asociado'
        });
      }

      const extension = getTicketExtension(req.file);

      if (!extension) {
        return res.status(400).json({
          message: 'Tipo de archivo no permitido'
        });
      }

      const clubPart = normalizeStoragePart(targetUser.club_code);
      const userPart = targetUser.storage_key;

if (typeof userPart !== 'string' || !/^[a-z0-9_]+$/.test(userPart)) {
  return res.status(500).json({
    message: 'Identidad de almacenamiento no válida'
  });
}
      const monthPart = String(month + 1).padStart(2, '0');

      const storageFolder = [
        'clubs',
        clubPart,
        'usuarios',
        userPart,
        String(year),
        monthPart,
        storageCategory
      ].join('/');

      const uniquePart = `${Date.now()}_${Math.random().toString(36).slice(2, 8)}`;
      const fileStem = baseName || 'archivo';
      const fileName = `${fileStem}_${uniquePart}.${extension}`;
      const filePath = `${storageFolder}/${fileName}`;

      const { data: registered, error: registerError } =
        await supabase.rpc('registrar_justificante_pendiente', {
          p_actor: requester.username,
          p_propietario: targetUser.username,
          p_storage_path: filePath,
          p_categoria: storageCategory,
          p_year: year,
          p_month: month
        });

      if (
        registerError ||
        registered?.estado !== 'REGISTRADO'
      ) {
        if (registerError) {
          logSafeError(
            'Error registrando justificante pendiente:',
            registerError
          );
        }
        return res.status(403).json({
          message: 'No se pudo autorizar la subida del justificante'
        });
      }

      let uploadError = null;

      try {
        const uploadResult = await supabase.storage
          .from(TICKET_BUCKET)
          .upload(filePath, req.file.buffer, {
            contentType: req.file.mimetype,
            cacheControl: '3600',
            upsert: false
          });

        uploadError = uploadResult.error;
      } catch (error) {
        uploadError = error;
      }

      if (uploadError) {
        await supabase.rpc('marcar_justificante_subida_incierta', {
          p_storage_path: filePath
        });

        logSafeError('Error subiendo justificante a Storage:', uploadError);
        return res.status(500).json({
          message: 'Error al subir el archivo'
        });
      }

      const { data: uploaded, error: uploadedError } =
        await supabase.rpc('marcar_justificante_subido', {
          p_storage_path: filePath
        });

      if (uploadedError || uploaded?.estado !== 'SUBIDO') {
        if (uploadedError) {
          logSafeError(
            'Error confirmando justificante subido:',
            uploadedError
          );
        }
        await supabase.rpc('marcar_justificante_subida_incierta', {
          p_storage_path: filePath
        });
        return res.status(500).json({
          message: 'No se pudo confirmar la subida del archivo'
        });
      }

      const { data: publicUrlData } = supabase.storage
        .from(TICKET_BUCKET)
        .getPublicUrl(filePath);

      return res.status(201).json({
        url: publicUrlData.publicUrl,
        path: filePath,
        name: req.file.originalname,
        size: req.file.size,
        type: req.file.mimetype
      });
    } catch (error) {
      logSafeError('Error procesando subida de justificante:', error);
      return res.status(500).json({
        message: 'Error al procesar el archivo'
      });
    }
  }
);

/**
 * Genera una URL temporal para un justificante autorizado.
 * El cliente indica el gasto, no una ruta arbitraria de Storage.
 */
app.get(
  '/api/formularios/tickets/:categoria/:gastoId/acceso',
  requireAuthenticated,
  async (req, res) => {
    try {
      const requester = req.requester;
      const { categoria, gastoId } = req.params;

      const tablas = {
        transporte: 'gastos_transporte',
        dietas: 'gastos_dietas'
      };

      const tabla = tablas[categoria];

      if (!tabla || !/^\d+$/.test(gastoId)) {
        return res.status(400).json({
          message: 'Justificante no válido'
        });
      }

      const { data: gasto, error: gastoError } = await supabase
        .from(tabla)
        .select('id, archivo, formulario_id')
        .eq('id', gastoId)
        .maybeSingle();

      if (gastoError) throw gastoError;

      if (!gasto || !gasto.archivo) {
        return res.status(404).json({
          message: 'Justificante no encontrado'
        });
      }

      const { data: formulario, error: formularioError } =
        await supabase
          .from('formularios')
          .select('id, username')
          .eq('id', gasto.formulario_id)
          .maybeSingle();

      if (formularioError) throw formularioError;

      if (!formulario) {
        return res.status(404).json({
          message: 'Formulario no encontrado'
        });
      }

      const { data: propietario, error: usuarioError } =
        await supabase
          .from('users')
          .select('username, club_code, storage_key')
.eq('username', formulario.username)
          .maybeSingle();

      if (usuarioError) throw usuarioError;

      if (!propietario) {
        return res.status(404).json({
          message: 'Usuario no encontrado'
        });
      }

      const esPropietario =
        requester.username === propietario.username;

      const esResponsable =
        isManagerRole(requester.role);

      const mismoClub =
        requester.clubCode &&
        propietario.club_code &&
        requester.clubCode === propietario.club_code;

      const autorizado =
        esPropietario ||
        (esResponsable &&
          (isSuperadmin(requester) || mismoClub));

      if (!autorizado) {
        return res.status(403).json({
          message: 'No autorizado para consultar este justificante'
        });
      }

      const storagePath = getTicketStoragePath(gasto.archivo);

      if (!storagePath) {
        return res.status(404).json({
          message: 'Ruta del justificante no válida'
        });
      }

      if (
  typeof propietario.storage_key !== 'string' ||
  !/^[a-z0-9_]+$/.test(propietario.storage_key)
) {
  return res.status(500).json({
    message: 'Identidad de almacenamiento no válida'
  });
}

const prefijo =
  `clubs/${normalizeStoragePart(propietario.club_code)}` +
  `/usuarios/${propietario.storage_key}/`;

      if (
        !storagePath.startsWith(prefijo) ||
        storagePath.split('/').some(
          segmento => segmento === '.' || segmento === '..'
        )
      ) {
        return res.status(403).json({
          message: 'Ruta del justificante no autorizada'
        });
      }

      const { data, error } = await supabase.storage
        .from(TICKET_BUCKET)
        .createSignedUrl(storagePath, 60);

      if (error || !data?.signedUrl) {
        logSafeError('Error generando URL temporal:', error);
        return res.status(500).json({
          message: 'No se pudo acceder al justificante'
        });
      }

      return res.json({
        url: data.signedUrl,
        expiresIn: 60
      });
    } catch (error) {
      logSafeError('Error accediendo al justificante:', error);
      return res.status(500).json({
        message: 'Error al consultar el justificante'
      });
    }
  }
);

// =====================================================
// DESCARGA MASIVA DE JUSTIFICANTES EN ZIP
// Solo líderes y administradores de su propio club
// =====================================================
app.get(
  '/api/formularios/tickets/zip',
  requireRole(['lider', 'administrador']),
  async (req, res) => {
    try {
      const requester = req.requester;

      if (!requester?.clubCode) {
        return res.status(403).json({
          message: 'No se pudo determinar el club del usuario'
        });
      }

      const { year, month = 'all', username = 'all' } = req.query;

// Validar el año
const yearNumber = Number(year);

if (
  !/^\d{4}$/.test(String(year ?? '')) ||
  yearNumber < 2000 ||
  yearNumber > 2100
) {
  return res.status(400).json({
    message: 'Año no válido'
  });
}

// Validar el mes (0-11 o "all")
if (
  month !== 'all' &&
  (!/^(0|[1-9]|10|11)$/.test(String(month)))
) {
  return res.status(400).json({
    message: 'Mes no válido'
  });
}

// Validar el voluntario
if (
  typeof username !== 'string' ||
  username.length > 100 ||
  (username !== 'all' && !username.trim())
) {
  return res.status(400).json({
    message: 'Voluntario no válido'
  });
}
// Obtener únicamente los usuarios del club autenticado
let usersQuery = supabase
  .from('users')
  .select('username, full_name, storage_key')
  .eq('club_code', requester.clubCode);

// Si se ha seleccionado un voluntario, filtrar por él
if (username !== 'all') {
  usersQuery = usersQuery.eq('username', username);
}

const { data: clubUsers, error: usersError } = await usersQuery;

if (usersError) {
  logSafeError('Error obteniendo voluntarios para ZIP:', usersError);

  return res.status(500).json({
    message: 'Error al consultar los voluntarios'
  });
}

const allowedUsernames = (clubUsers || [])
  .map(user => user.username)
  .filter(Boolean);
const storageKeysPorUsuario = new Map(
  (clubUsers || []).map(user => [
    user.username,
    user.storage_key
  ])
);
// No permitir descargar justificantes de otros clubes
if (allowedUsernames.length === 0) {
  return res.status(404).json({
    message: 'No se encontraron voluntarios autorizados'
  });
}
// Consultar los formularios de los voluntarios autorizados
let formulariosQuery = supabase
  .from('formularios')
  .select('id, username, year, month')
  .in('username', allowedUsernames)
  .eq('year', yearNumber);

// Aplicar filtro de mes si se ha seleccionado uno
if (month !== 'all') {
  formulariosQuery = formulariosQuery.eq('month', Number(month));
}

const { data: formulariosZIP, error: formulariosError } =
  await formulariosQuery;

if (formulariosError) {
  logSafeError('Error consultando formularios para ZIP:', formulariosError);

  return res.status(500).json({
    message: 'Error al consultar los formularios'
  });
}

// Si no hay formularios para los filtros seleccionados
if (!formulariosZIP || formulariosZIP.length === 0) {
  return res.status(404).json({
    message: 'No hay formularios para los filtros seleccionados'
  });
}
// Obtener los identificadores de los formularios autorizados
const formularioIds = formulariosZIP.map(formulario => formulario.id);

// Consultar justificantes de transporte
const { data: gastosTransporteZIP, error: transporteError } =
  await supabase
    .from('gastos_transporte')
    .select('formulario_id, fecha, concepto, archivo')
    .in('formulario_id', formularioIds)
    .not('archivo', 'is', null);

// Consultar justificantes de dietas
const { data: gastosDietasZIP, error: dietasError } =
  await supabase
    .from('gastos_dietas')
    .select('formulario_id, fecha, concepto, archivo')
    .in('formulario_id', formularioIds)
    .not('archivo', 'is', null);

// Comprobar errores de Supabase
if (transporteError || dietasError) {
  if (transporteError) {
  logSafeError(
    'Error consultando justificantes de transporte ZIP:',
    transporteError
  );
}

if (dietasError) {
  logSafeError(
    'Error consultando justificantes de dietas ZIP:',
    dietasError
  );
}

  return res.status(500).json({
    message: 'Error al consultar los justificantes'
  });
}

// Comprobar si existen justificantes
const totalJustificantes =
  (gastosTransporteZIP || []).length +
  (gastosDietasZIP || []).length;

if (totalJustificantes === 0) {
  return res.status(404).json({
    message: 'No hay justificantes para los filtros seleccionados'
  });
}
// Relacionar cada formulario con su voluntario
const formulariosPorId = new Map(
  formulariosZIP.map(formulario => [
    String(formulario.id),
    formulario
  ])
);

// Preparar los justificantes de transporte y dietas
const justificantesZIP = [
  ...(gastosTransporteZIP || []).map(gasto => ({
    ...gasto,
    categoria: 'Transporte'
  })),
  ...(gastosDietasZIP || []).map(gasto => ({
    ...gasto,
    categoria: 'Dietas'
  }))
]
  .map(gasto => ({
    ...gasto,
    formulario: formulariosPorId.get(String(gasto.formulario_id))
  }))
  .filter(gasto => gasto.formulario && gasto.archivo);
  // Comprobar que cada archivo pertenece al club y voluntario autorizados
const justificantesSegurosZIP = justificantesZIP
  .map(gasto => {
    const storagePath = getTicketStoragePath(gasto.archivo);

    if (!storagePath) return null;

    const club = normalizeStoragePart(requester.clubCode);
    const voluntario = storageKeysPorUsuario.get(
  gasto.formulario.username
);

if (
  typeof voluntario !== 'string' ||
  !/^[a-z0-9_]+$/.test(voluntario)
) {
  return null;
}

    const prefijoAutorizado =
      `clubs/${club}/usuarios/${voluntario}/`;

    // Evitar archivos de otros clubes o voluntarios
    if (!storagePath.startsWith(prefijoAutorizado)) {
      console.warn('Justificante ZIP rechazado por ruta no autorizada');
      return null;
    }

    // Evitar rutas con segmentos de navegación
    if (storagePath.split('/').some(parte =>
      parte === '.' || parte === '..'
    )) {
      return null;
    }

    return {
      ...gasto,
      storagePath
    };
  })
  .filter(Boolean);

if (justificantesSegurosZIP.length === 0) {
  return res.status(404).json({
    message: 'No hay justificantes válidos para descargar'
  });
}
// Descargar los justificantes autorizados desde Supabase Storage
const archivosZIP = [];

for (const gasto of justificantesSegurosZIP) {
  const { data: archivo, error: descargaError } =
    await supabase.storage
      .from(TICKET_BUCKET)
      .download(gasto.storagePath);

  if (descargaError || !archivo) {
    logSafeError(
  'No se pudo descargar un justificante ZIP:',
  descargaError
);
    continue;
  }

  const buffer = Buffer.from(await archivo.arrayBuffer());

  archivosZIP.push({
    buffer,
    username: gasto.formulario.username,
    categoria: gasto.categoria,
    nombreOriginal: path.posix.basename(gasto.storagePath)
  });
}

if (archivosZIP.length === 0) {
  return res.status(404).json({
    message: 'No se pudieron descargar los justificantes'
  });
}
// Preparar la respuesta ZIP
const nombreZIP = `Justificantes_${yearNumber}_${month === 'all' ? 'Todos' : Number(month) + 1}.zip`;

res.setHeader('Content-Type', 'application/zip');
res.setHeader(
  'Content-Disposition',
  `attachment; filename="${nombreZIP}"`
);

// Crear el archivo comprimido
const zip = new ZipArchive({
  zlib: { level: 6 }
});

zip.on('error', error => {
  logSafeError('Error creando ZIP:', error);
  res.destroy(error);
});

// Enviar el ZIP al navegador
zip.pipe(res);

// Incorporar los justificantes
archivosZIP.forEach((archivo, index) => {
  const voluntario = normalizeStoragePart(archivo.username);

  const nombreArchivo =
    `${String(index + 1).padStart(3, '0')}_${archivo.nombreOriginal}`;

  const rutaZIP =
    `${voluntario}/${archivo.categoria}/${nombreArchivo}`;

  zip.append(archivo.buffer, {
    name: rutaZIP
  });
});

// Finalizar el ZIP
await zip.finalize();

    } catch (error) {
      logSafeError('Error descargando tickets ZIP:', error);

      if (res.headersSent) {
        return res.destroy(error);
      }

      return res.status(500).json({
        message: 'Error al generar el archivo ZIP'
      });
    }
  }
);
app.get('/api/formularios', requireAuthenticated, async (req, res) => {
  try {
    const requester = req.requester || getRequesterIdentity(req);

    if (!requester.username) {
      return res.status(401).json({ message: 'Autenticación requerida' });
    }

    if (isManagerRole(requester.role) && !requester.clubCode) {
      return res.status(403).json({ message: 'No se pudo determinar el club del usuario' });
    }

    if (requester.role !== 'voluntario' && !isManagerRole(requester.role)) {
      return res.status(403).json({ message: 'Rol no autorizado para consultar formularios' });
    }
    const { year, month, username } = req.query;

const filterYear = year && year !== 'all' ? Number(year) : null;
const filterMonth = month && month !== 'all' ? Number(month) : null;
const filterUsername = username && username !== 'all' ? String(username) : null;

if (
  (filterYear !== null && (!Number.isInteger(filterYear) || filterYear < 2000 || filterYear > 2100)) ||
  (filterMonth !== null && (!Number.isInteger(filterMonth) || filterMonth < 0 || filterMonth > 11))
) {
  return res.status(400).json({ message: 'Filtros de año o mes no válidos' });
}
    console.log('📋 Obteniendo todos los formularios...');
    // Obtener solo los usuarios que el solicitante puede consultar
    let usersQuery = supabase
      .from('users')
      .select('username, full_name, club_code');
    if (isManagerRole(requester.role) && !isSuperadmin(requester)) {
      usersQuery = usersQuery.eq('club_code', requester.clubCode);
    } else if (requester.role === 'voluntario') {
      usersQuery = usersQuery.eq('username', requester.username);
    }

    const { data: users, error: userError } = await usersQuery;

    if (userError) {
      logSafeError('❌ Error al obtener usuarios:', userError);
      return res.status(500).json({ message: 'Error al obtener usuarios', error: 'Error interno del servidor' });
    }
    
    console.log(`✓ ${users?.length || 0} usuarios encontrados`);
        const allowedUsernames = (users || [])
      .map((user) => user.username)
      .filter(Boolean);

    if (allowedUsernames.length === 0) {
      return res.json([]);
    }

    // Obtener solo los formularios de los usuarios autorizados
    let formulariosQuery = supabase
  .from('formularios')
  .select('*')
  .in('username', allowedUsernames);

if (filterYear !== null) {
  formulariosQuery = formulariosQuery.eq('year', filterYear);
}

if (filterMonth !== null) {
  formulariosQuery = formulariosQuery.eq('month', filterMonth);
}

if (filterUsername !== null) {
  formulariosQuery = formulariosQuery.eq('username', filterUsername);
}

const { data: formularios, error: formError } = await formulariosQuery
  .order('year', { ascending: false })
  .order('month', { ascending: false });

    if (formError) {
      logSafeError('❌ Error al obtener formularios:', formError);
      return res.status(500).json({
        message: 'Error al obtener formularios',
        error: 'Error interno del servidor'
      });
    }

    console.log(`✓ ${formularios?.length || 0} formularios autorizados encontrados`);

    // Crear un mapa de username -> club_code
    const userClubMap = {};
    const userFullNameMap = {};

    if (users && Array.isArray(users)) {
      users.forEach(user => {
        if (user && user.username) {
          userClubMap[user.username] = user.club_code;
          userFullNameMap[user.username] = user.full_name || user.username;
        }
      });
    }

    // Mapear los campos y agregar clubCode
    const formulariosConClub = await Promise.all((formularios || []).map(async (form) => {
      let matches = [];
      let transportExpenses = [];
      let dietExpenses = [];

      if (form.id) {
        const { data: desplazamientosData, error: desplazamientosError } = await supabase
          .from('desplazamientos')
          .select('fecha, localidad, lugar, km')
          .eq('formulario_id', form.id)
          .order('fecha', { ascending: true });

        if (desplazamientosError) {
          logSafeError(`❌ Error al obtener desplazamientos para formulario ${form.id}:`, desplazamientosError);
          throw desplazamientosError;
        } else {
          matches = (desplazamientosData || []).map((desp) => ({
            date: desp.fecha,
            locality: desp.localidad,
            place: desp.lugar,
            km: desp.km?.toString() || '0'
          }));
        }

        const { data: gastosTransporteData, error: gastosTransporteError } = await supabase
          .from('gastos_transporte')
          .select('id, fecha, concepto, importe, archivo, justificante_caducado_at')
          .eq('formulario_id', form.id)
          .order('fecha', { ascending: true });

        if (gastosTransporteError) {
          logSafeError(`❌ Error al obtener gastos de transporte para formulario ${form.id}:`, gastosTransporteError);
          throw gastosTransporteError;
        } else {
          transportExpenses = (gastosTransporteData || []).map((gasto) => ({
  id: gasto.id, // AÑADIR ESTA LÍNEA
  date: gasto.fecha,
  concept: gasto.concepto,
  amount: gasto.importe?.toString() || '0',
  fileUrl: gasto.archivo || null,
  url: gasto.archivo || null,
justificanteCaducadoAt: gasto.justificante_caducado_at || null
}));
        }

        const { data: gastosDietasData, error: gastosDietasError } = await supabase
          .from('gastos_dietas')
          .select('id, fecha, concepto, importe, archivo, justificante_caducado_at')
          .eq('formulario_id', form.id)
          .order('fecha', { ascending: true });

        if (gastosDietasError) {
          logSafeError(`❌ Error al obtener gastos de dietas para formulario ${form.id}:`, gastosDietasError);
          throw gastosDietasError;
        } else {
          dietExpenses = (gastosDietasData || []).map((gasto) => ({
            id: gasto.id, // AÑADIR ESTA LÍNEA
            date: gasto.fecha,
            concept: gasto.concepto,
            amount: gasto.importe?.toString() || '0',
            fileUrl: gasto.archivo || null,
            url: gasto.archivo || null,
justificanteCaducadoAt: gasto.justificante_caducado_at || null
          }));
        }
      }

      return {
        ...form,
        clubCode: userClubMap[form.username] || null,
        fullName: userFullNameMap[form.username] || form.username,
        completed: form.completado === true,
        completedAt: form.completado_at || null,
        completedBy: form.completado_by || null,
        matches,
        trainingAttendance: form.asistencia || 0,
        transportExpenses,
        dietExpenses,
        weeksInMonth: form.semanas ?? 0,
importeSemanalAplicado: parseImporteSemanalAplicado(
  form.importe_semanal_aplicado
),
        residenceAddress: form.residence_address || null,
        residenceKm: form.residence_km ?? null,
        direccionResidencia: form.residence_address || null,
        kmResidencia: form.residence_km ?? null
      };
    }));
    
    console.log(`✓ Formularios procesados con clubCode: ${formulariosConClub.length}`);
  let formulariosFiltrados = formulariosConClub;
  if (isSuperadmin(requester)) {
    // El superadmin puede consultar los formularios de todos los clubes
  } else if (isManagerRole(requester.role)) {
    formulariosFiltrados = formulariosConClub.filter(
      (form) => form.clubCode === requester.clubCode
    );
  } else if (requester.role === 'voluntario') {
    formulariosFiltrados = formulariosConClub.filter(
      (form) => form.username === requester.username
  );
  } else {
    return res.status(403).json({
      message: 'Rol no autorizado para consultar formularios'
    });
  }

    res.json(formulariosFiltrados);
  } catch (error) {
    logSafeError('❌ Error en /api/formularios:', error);
    res.status(500).json({ message: 'Error al obtener formularios', error: 'Error interno del servidor' });
  }
});

app.get('/api/formularios/estado-mensual', requireRole(['lider', 'administrador']), async (req, res) => {
  try {
    const requester = req.requester || getRequesterIdentity(req);

    if (!requester.clubCode) {
      return res.status(400).json({ message: 'No se pudo determinar el club del solicitante' });
    }

    const now = new Date();
    const queryYear = Number.parseInt(req.query?.year, 10);
    const queryMonth = Number.parseInt(req.query?.month, 10);
    const year = Number.isInteger(queryYear) ? queryYear : now.getFullYear();
    const month = Number.isInteger(queryMonth) ? queryMonth : now.getMonth();

    if (!Number.isInteger(year) || !Number.isInteger(month) || month < 0 || month > 11) {
      return res.status(400).json({ message: 'Parámetros year/month inválidos' });
    }

    const { data: usersData, error: usersError } = await supabase
      .from('users')
      .select('username, full_name, role, active, left_at, club_code')
      .eq('club_code', requester.clubCode);

    if (usersError) {
      throw usersError;
    }

    const volunteerUsers = (usersData || []).filter((user) => {
      const normalizedRole = (user.role || '').toLowerCase().trim();
      const isVolunteer = normalizedRole === 'voluntario';
      const isActive = user.active !== false;
      const isCurrentMember = !user.left_at;
      return isVolunteer && isActive && isCurrentMember;
    });

    if (volunteerUsers.length === 0) {
      return res.json({
        year,
        month,
        totalVoluntariosActivos: 0,
        completadosCount: 0,
        pendientesCount: 0,
        completados: [],
        pendientes: []
      });
    }

    const usernames = volunteerUsers.map((user) => user.username);
    const { data: formsData, error: formsError } = await supabase
      .from('formularios')
      .select('username, completado, completado_at')
      .eq('year', year)
      .eq('month', month)
      .in('username', usernames);

    if (formsError) {
      throw formsError;
    }

    const completadosMap = new Map();
    (formsData || []).forEach((form) => {
      if (form.completado === true && form.username) {
        completadosMap.set(form.username, form.completado_at || null);
      }
    });

    const completados = [];
    const pendientes = [];

    volunteerUsers.forEach((user) => {
      const userSummary = {
        username: user.username,
        fullName: user.full_name || user.username
      };

      if (completadosMap.has(user.username)) {
        completados.push({
          ...userSummary,
          completedAt: completadosMap.get(user.username)
        });
      } else {
        pendientes.push(userSummary);
      }
    });

    completados.sort((a, b) => a.fullName.localeCompare(b.fullName, 'es'));
    pendientes.sort((a, b) => a.fullName.localeCompare(b.fullName, 'es'));

    res.json({
      year,
      month,
      totalVoluntariosActivos: volunteerUsers.length,
      completadosCount: completados.length,
      pendientesCount: pendientes.length,
      completados,
      pendientes
    });
  } catch (error) {
    logSafeError('❌ Error en /api/formularios/estado-mensual:', error);
    res.status(500).json({ message: 'Error al obtener estado mensual de formularios', error: 'Error interno del servidor' });
  }
});

app.get('/api/formularios/historial', requireAuthenticated, async (req, res) => {
  try {
    const requester = req.requester;

    if (!isManagerRole(requester.role)) {
      return res.status(403).json({
        message: 'Acceso exclusivo para responsables'
      });
    }

    if (!isSuperadmin(requester) && !requester.clubCode) {
      return res.status(403).json({
        message: 'No se pudo determinar el club'
      });
    }

    const estado = req.query.estado;

    if (estado && !['pendiente', 'revisada'].includes(estado)) {
      return res.status(400).json({
        message: 'Estado de correcci?n no v?lido'
      });
    }

    let usersQuery = supabase
      .from('users')
      .select('username, full_name, club_code');

    if (!isSuperadmin(requester)) {
      usersQuery = usersQuery.eq('club_code', requester.clubCode);
    }

    const { data: users, error: usersError } = await usersQuery;

    if (usersError) throw usersError;

    const usernames = (users || [])
      .map(user => user.username)
      .filter(Boolean);

    if (usernames.length === 0) {
      return res.json([]);
    }

    let historialQuery = supabase
      .from('historial_correcciones')
      .select('*')
      .in('username', usernames)
      .order('fecha', { ascending: false });

    if (estado) {
      historialQuery = historialQuery.eq('estado', estado);
    }

    const { data: historial, error: historialError } =
      await historialQuery;

    if (historialError) throw historialError;

    const usuariosPorNombre = new Map(
      (users || []).map(user => [user.username, user])
    );

    const resultado = (historial || []).map(correccion => ({
      ...correccion,
      full_name:
        usuariosPorNombre.get(correccion.username)?.full_name ||
        correccion.username,
      club_code:
        usuariosPorNombre.get(correccion.username)?.club_code || null
    }));

    return res.json(resultado);
  } catch (error) {
    logSafeError('Error consultando historial:', error);
    return res.status(500).json({
      message: 'Error al consultar historial de correcciones'
    });
  }
});

app.patch('/api/formularios/historial/:id/revisar', requireAuthenticated, async (req, res) => {
  try {
    const requester = req.requester;
    const id = Number(req.params.id);

    if (!isManagerRole(requester.role)) {
      return res.status(403).json({ message: 'Acceso exclusivo para responsables' });
    }

    if (!Number.isSafeInteger(id) || id <= 0) {
      return res.status(400).json({ message: 'Identificador de correcci?n no v?lido' });
    }

    if (!isSuperadmin(requester) && !requester.clubCode) {
      return res.status(403).json({ message: 'No se pudo determinar el club' });
    }

    const { data: correccion, error: consultaError } = await supabase
      .from('historial_correcciones')
      .select('id, username, estado')
      .eq('id', id)
      .maybeSingle();

    if (consultaError) throw consultaError;

    if (!correccion) {
      return res.status(404).json({ message: 'Correcci?n no encontrada' });
    }

    const clubUsuario = await fetchUserClubCode(correccion.username);

    if (!clubUsuario) {
      return res.status(403).json({ message: 'No se pudo verificar el club de la correcci?n' });
    }

    if (!isSuperadmin(requester) && clubUsuario !== requester.clubCode) {
      return res.status(403).json({ message: 'No autorizado para revisar correcciones de otro club' });
    }

    if (correccion.estado !== 'pendiente') {
      return res.status(409).json({ message: 'La correcci?n ya no est? pendiente' });
    }

    const { data: actualizada, error: actualizacionError } = await supabase
      .from('historial_correcciones')
      .update({
        estado: 'revisada',
        revisado_por: requester.username,
        revisado_at: new Date().toISOString()
      })
      .eq('id', id)
      .eq('estado', 'pendiente')
      .select('id, username, estado, revisado_por, revisado_at')
      .maybeSingle();

    if (actualizacionError) throw actualizacionError;

    if (!actualizada) {
      return res.status(409).json({ message: 'La correcci?n ya ha sido revisada' });
    }

    return res.json({
      message: 'Correcci?n marcada como revisada',
      correccion: actualizada
    });
  } catch (error) {
    logSafeError('Error revisando correcci?n:', error);
    return res.status(500).json({ message: 'Error al revisar la correcci?n' });
  }
});
// Consultar el importe semanal aplicado o vigente
app.get(
  '/api/formularios/:username/importe-semanal',
  requireAuthenticated,
  requireSelfOrRole('username', ['lider', 'administrador']),
  async (req, res) => {
    try {
      const requester = req.requester;
      const targetUsername = req.params.username;

      const year = parseFormInteger(req.query.year, 'year', {
        min: 1,
        max: 9999
      });

      const month = parseFormInteger(req.query.month, 'month', {
        min: 0,
        max: 11
      });

      const { data, error } = await supabase.rpc(
        'consultar_importe_formulario_seguro',
        {
          p_actor: requester.username,
          p_username: targetUsername,
          p_year: year,
          p_month: month
        }
      );

      if (error) throw error;

      if (
        data?.success !== true ||
        data.username !== targetUsername ||
        data.year !== year ||
        data.month !== month ||
        typeof data.formulario_existente !== 'boolean'
      ) {
        throw new Error('Respuesta económica no válida');
      }

      const importe = parseImporteSemanalAplicado(
        data.importe_semanal_aplicado
      );

      res.set('Cache-Control', 'no-store');

      return res.json({
        ...data,
        importe_semanal_aplicado: importe,
        importeSemanalAplicado: importe
      });

    } catch (error) {
      if (
        error?.code === 'FORM_VALIDATION' ||
        error?.code === '22023'
      ) {
        return res.status(400).json({
          message: 'Periodo no válido'
        });
      }

      if (error?.code === '42501') {
        return res.status(403).json({
          message: 'Acceso denegado'
        });
      }

      logSafeError('Error consultando importe semanal:', error);

      return res.status(500).json({
        message: 'Error al consultar el importe semanal'
      });
    }
  }
);
app.get('/api/formularios/:username', requireAuthenticated, requireSelfOrRole('username', ['lider', 'administrador']), async (req, res) => {
  try {
    const requester = req.requester || getRequesterIdentity(req);
    const targetUsername = req.params.username;

    if (isManagerRole(requester.role) && !isSuperadmin(requester)) {
      const targetClubCode = await fetchUserClubCode(targetUsername);
      if (!requester.clubCode || !targetClubCode || requester.clubCode !== targetClubCode) {
        return res.status(403).json({ message: 'No autorizado para consultar formularios de otro club' });
      }
    }

    const { data, error } = await supabase
      .from('formularios')
      .select('*')
      .eq('username', targetUsername)
      .order('year', { ascending: false })
      .order('month', { ascending: false });

    if (error) throw error;

    // Mapear los campos de snake_case a camelCase para el frontend
    const formularios = await Promise.all(data.map(async (form) => {
      let matches = [];
      let transportExpenses = [];
      let dietExpenses = [];

      if (form.id) {
        const { data: desplazamientosData, error: desplazamientosError } = await supabase
          .from('desplazamientos')
          .select('fecha, localidad, lugar, km')
          .eq('formulario_id', form.id)
          .order('fecha', { ascending: true });

        if (desplazamientosError) {
          logSafeError(`❌ Error al obtener desplazamientos para formulario ${form.id}:`, desplazamientosError);
          throw desplazamientosError;
        } else {
          matches = (desplazamientosData || []).map((desp) => ({
            date: desp.fecha,
            locality: desp.localidad,
            place: desp.lugar,
            km: desp.km?.toString() || '0'
          }));
        }

        const { data: gastosTransporteData, error: gastosTransporteError } = await supabase
          .from('gastos_transporte')
          .select('id, fecha, concepto, importe, archivo, justificante_caducado_at')
          .eq('formulario_id', form.id)
          .order('fecha', { ascending: true });

        if (gastosTransporteError) {
          logSafeError(`❌ Error al obtener gastos de transporte para formulario ${form.id}:`, gastosTransporteError);
          throw gastosTransporteError;
        } else {
          transportExpenses = (gastosTransporteData || []).map((gasto) => ({
            id: gasto.id,
            date: gasto.fecha,
            concept: gasto.concepto,
            amount: gasto.importe?.toString() || '0',
            fileUrl: gasto.archivo || null,
            url: gasto.archivo || null,
justificanteCaducadoAt: gasto.justificante_caducado_at || null
          }));
        }

        const { data: gastosDietasData, error: gastosDietasError } = await supabase
          .from('gastos_dietas')
          .select('id, fecha, concepto, importe, archivo, justificante_caducado_at')
          .eq('formulario_id', form.id)
          .order('fecha', { ascending: true });

        if (gastosDietasError) {
          logSafeError(`❌ Error al obtener gastos de dietas para formulario ${form.id}:`, gastosDietasError);
          throw gastosDietasError;
        } else {
          dietExpenses = (gastosDietasData || []).map((gasto) => ({
            id: gasto.id,
            date: gasto.fecha,
            concept: gasto.concepto,
            amount: gasto.importe?.toString() || '0',
            fileUrl: gasto.archivo || null,
            url: gasto.archivo || null,
justificanteCaducadoAt: gasto.justificante_caducado_at || null
          }));
        }
      }

      return {
        ...form,
        completed: form.completado === true,
        completedAt: form.completado_at || null,
        completedBy: form.completado_by || null,
        matches,
        trainingAttendance: form.asistencia || 0,
        transportExpenses,
        dietExpenses,
        weeksInMonth: form.semanas ?? 4,
importeSemanalAplicado: parseImporteSemanalAplicado(
  form.importe_semanal_aplicado
),
        residenceAddress: form.residence_address || null,
        residenceKm: form.residence_km ?? null,
        direccionResidencia: form.residence_address || null,
        kmResidencia: form.residence_km ?? null,
        // Mantener compatibilidad con nombres anteriores
        gastosTransporte: transportExpenses,
        gastosDietas: dietExpenses
      };
    }));

    res.json(formularios);
  } catch (error) {
    logSafeError('Error al obtener formularios:', error);
    res.status(500).json({ message: 'Error al obtener formularios', error: 'Error interno del servidor' });
  }
});

app.post('/api/formularios', requireAuthenticated, async (req, res) => {
  const requester = req.requester || getRequesterIdentity(req);

  try {
    if (!req.body || typeof req.body !== 'object' || Array.isArray(req.body)) {
      return res.status(400).json({ message: 'Los datos del formulario no son válidos' });
    }

    const {
      username,
      year,
      month,
      asistencia,
      desplazamientos,
      gastosTransporte,
      gastosDietas,
      semanas,
      completado,
      residenceAddress,
      residenceKm,
      expectedUpdatedAt
    } = req.body;

    if (typeof username !== 'string' || username.trim() === '') {
      return res.status(400).json({ message: 'username es obligatorio' });
    }

    const isSelf = requester.username === username;
    const isManager = isManagerRole(requester.role);

    if (!isSelf && !isManager) {
      return res.status(403).json({ message: 'No autorizado para guardar formularios de otros usuarios' });
    }

    if (isManager && !isSuperadmin(requester)) {
      const targetClubCode = await fetchUserClubCode(username);
      if (!requester.clubCode || !targetClubCode || requester.clubCode !== targetClubCode) {
        return res.status(403).json({ message: 'No autorizado para guardar formularios de otro club' });
      }
    }

    const parsedYear = parseFormInteger(year, 'Año', { min: 1, max: 9999 });
    const parsedMonth = parseFormInteger(month, 'Mes', { max: 11 });
    if (!isManager) {
      // La interfaz de responsables permite corregir periodos históricos.
      validateFormPeriod(parsedYear, parsedMonth);
    }

    const parsedAttendance = parseFormInteger(asistencia, 'Asistencia');
    const parsedWeeks = parseFormInteger(semanas, 'Semanas', { min: 1, max: 5 });
    const parsedResidenceKm =
      residenceKm === undefined ||
      residenceKm === null ||
      (typeof residenceKm === 'string' && residenceKm.trim() === '')
        ? null
        : parseFormInteger(residenceKm, 'Kilómetros de residencia');
    if (
      residenceAddress !== undefined &&
      residenceAddress !== null &&
      typeof residenceAddress !== 'string'
    ) {
      throw formValidationError('La dirección de residencia no es válida');
    }
    if (
      Object.prototype.hasOwnProperty.call(req.body, 'completado') &&
      typeof completado !== 'boolean'
    ) {
      throw formValidationError('El estado del formulario no es válido');
    }

    let expectedVersion = null;
    if (expectedUpdatedAt !== undefined && expectedUpdatedAt !== null) {
      if (
        typeof expectedUpdatedAt !== 'string' ||
        !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(expectedUpdatedAt) ||
        Number.isNaN(Date.parse(expectedUpdatedAt))
      ) {
        throw formValidationError('La versión del formulario no es válida');
      }
      expectedVersion = expectedUpdatedAt;
    }

    const normalizedDisplacements = normalizeFormDetails(
      desplazamientos, 'Desplazamientos', parsedYear, parsedMonth, 'displacement'
    );
    const normalizedTransportExpenses = normalizeFormDetails(
      gastosTransporte, 'Gastos de transporte', parsedYear, parsedMonth, 'expense'
    );
    const normalizedDietExpenses = normalizeFormDetails(
      gastosDietas, 'Gastos de dietas', parsedYear, parsedMonth, 'expense'
    );

    const { data: existingForm, error: existingFormError } = await supabase
      .from('formularios')
      .select('id, asistencia, semanas, residence_address, residence_km, completado, completado_at, completado_by, updated_at')
      .eq('username', username)
      .eq('year', parsedYear)
      .eq('month', parsedMonth)
      .maybeSingle();

    if (existingFormError) {
      throw existingFormError;
    }
    // Historial de correcciones: recuperar desplazamientos anteriores
let desplazamientosAnteriores = [];

if (existingForm?.id) {
  const { data, error } = await supabase
    .from('desplazamientos')
    .select('fecha, localidad, lugar, km')
    .eq('formulario_id', existingForm.id);

  if (error) {
    throw error;
  }

  desplazamientosAnteriores = data || [];
}
// Historial de correcciones: recuperar gastos de transporte anteriores
let gastosTransporteAnteriores = [];

if (existingForm?.id) {
  const { data, error } = await supabase
    .from('gastos_transporte')
    .select('fecha, concepto, importe, archivo')
    .eq('formulario_id', existingForm.id);

  if (error) {
    throw error;
  }

  gastosTransporteAnteriores = data || [];
}
// Historial de correcciones: recuperar gastos de dietas anteriores
let gastosDietasAnteriores = [];

if (existingForm?.id) {
  const { data, error } = await supabase
    .from('gastos_dietas')
    .select('fecha, concepto, importe, archivo')
    .eq('formulario_id', existingForm.id);

  if (error) {
    throw error;
  }

  gastosDietasAnteriores = data || [];
}

    const completionRequested =
      Object.prototype.hasOwnProperty.call(req.body, 'completado');
    // Historial de correcciones: conservar el estado anterior
const datosAnteriores = existingForm
  ? {
      asistencia: existingForm.asistencia,
      semanas: existingForm.semanas,
      residence_address: existingForm.residence_address,
      residence_km: existingForm.residence_km,
      completado: existingForm.completado,
      desplazamientos: desplazamientosAnteriores,
      gastos_transporte: gastosTransporteAnteriores,
      gastos_dietas: gastosDietasAnteriores
    }
  : null;
    const completedValue = completionRequested ? completado : false;
    let completedAtValue = null;
    let completedByValue = null;

    let finalResidenceAddress =
      typeof residenceAddress === 'string' && residenceAddress.trim() !== ''
        ? residenceAddress.trim()
        : null;
    let finalResidenceKm = parsedResidenceKm;

    if (!finalResidenceAddress || finalResidenceKm === null || Number.isNaN(finalResidenceKm)) {
      const { data: userProfile, error: userProfileError } = await supabase
        .from('users')
        .select('address, km')
        .eq('username', username)
        .maybeSingle();

      if (userProfileError) {
        logSafeError('⚠️ No se pudo obtener perfil para fallback de residencia:', userProfileError);
      }

      if (!finalResidenceAddress) {
        finalResidenceAddress = userProfile?.address || null;
      }
      if (finalResidenceKm === null || Number.isNaN(finalResidenceKm)) {
        finalResidenceKm = userProfile?.km ?? null;
      }
    }

    if (completionRequested && completedValue) {
      completedAtValue = existingForm?.completado_at || new Date().toISOString();
      completedByValue = existingForm?.completado_by || requester.username || username;
    }

    const formularioData = {
      username,
      year: parsedYear,
      month: parsedMonth,
      asistencia: parsedAttendance,
      // La tabla formularios ya no es la fuente de verdad para desplazamientos.
      // Se gestionan en la tabla desplazamientos usando formulario_id.
      desplazamientos: [],
      // Los gastos de transporte se gestionan en la tabla gastos_transporte.
      gastos_transporte: [],
      // Los gastos de dietas se gestionan en la tabla gastos_dietas.
      gastos_dietas: [],
      semanas: parsedWeeks,
      residence_address: finalResidenceAddress,
      residence_km: finalResidenceKm,
      completado: completedValue,
      completado_at: completedAtValue,
      completado_by: completedByValue,
      completion_requested: completionRequested,
      expected_updated_at: expectedVersion,
      updated_at: new Date().toISOString()
    };

    // Guardado transaccional del formulario y su historial.
    const parametrosRPC = prepararDatosFormularioRPC({
      formularioData,
      desplazamientos: normalizedDisplacements,
      gastosTransporte: normalizedTransportExpenses,
      gastosDietas: normalizedDietExpenses,
      modificadoPor: requester.username
    });

    // La RPC guarda todos los datos en una sola transaccion.
    const { data: resultadoRPC, error: errorRPC } = await supabase
      .rpc('guardar_formulario_con_historial', parametrosRPC);

    if (errorRPC) throw errorRPC;

    const formularioId = resultadoRPC?.id;
    const data = resultadoRPC?.formulario;
    if (
      !formularioId ||
      !data ||
      typeof data !== 'object' ||
      Array.isArray(data) ||
      Number(data.id) !== Number(formularioId) ||
      data.username !== username ||
      Number(data.year) !== parsedYear ||
      Number(data.month) !== parsedMonth
    ) {
      logSafeError('Respuesta no válida de guardar_formulario_con_historial', {
        code: 'RPC_RESPONSE_INVALID'
      });
      return res.status(500).json({
        message: 'Error al guardar formulario',
        error: 'Error interno del servidor'
      });
    }

    res.json({
  message: 'Formulario guardado exitosamente',
  formulario: {
    ...data,
    importeSemanalAplicado: parseImporteSemanalAplicado(
      data.importe_semanal_aplicado
    )
  }
});
  } catch (error) {
    if (error?.code === 'FORM_VALIDATION') {
      return res.status(400).json({ message: error.message });
    }
    if (error?.code === 'PT409' || error?.code === '40001') {
      logSafeError('Conflicto de versión al guardar formulario:', error);
      return res.status(409).json({
        message: 'El formulario cambió desde que lo abriste. Tus cambios no se han guardado; permanecen en pantalla para que puedas copiarlos antes de actualizar.',
        error: 'Conflicto al guardar'
      });
    }
    if (error?.code === 'P0002') {
      return respondUserRpcError(
        res,
        error,
        'Error al guardar formulario'
      );
    }
    if (error?.code === '23505') {
      logSafeError('Error al guardar formulario:', error);
      return res.status(409).json({
        message: 'El formulario contiene datos en conflicto',
        error: 'Conflicto al guardar'
      });
    }
    if (error?.code === 'P0001') {
      const knownFormErrors = {
        'Identificador de transporte no válido': {
          status: 400,
          message: 'Los datos de transporte no son válidos'
        },
        'Identificador de transporte duplicado': {
          status: 400,
          message: 'Los datos de transporte no son válidos'
        },
        'Identificador de dieta no válido': {
          status: 400,
          message: 'Los datos de dietas no son válidos'
        },
        'Identificador de dieta duplicado': {
          status: 400,
          message: 'Los datos de dietas no son válidos'
        },
        'Un justificante ha caducado. Actualiza el formulario antes de guardarlo.': {
          status: 409,
          message: 'Un justificante ha caducado; actualiza el formulario'
        },
        'Uno de los justificantes no existe en Storage.': {
          status: 409,
          message: 'Un justificante ya no está disponible'
        },
        'El justificante no pertenece al formulario o categoría correspondiente.': {
          status: 400,
          message: 'Los justificantes no son válidos para este formulario'
        },
        'No se puede utilizar el mismo justificante en varios gastos.': {
          status: 400,
          message: 'No se puede reutilizar un justificante'
        }
      };
      const hasKnownError = Object.prototype.hasOwnProperty.call(
        knownFormErrors,
        error?.message
      );
      if (hasKnownError) {
        const publicError = knownFormErrors[error.message];
        logSafeError('Error de validación al guardar formulario:', error);
        return res.status(publicError.status).json({
          message: publicError.message,
          error: publicError.status === 409
            ? 'Conflicto al guardar'
            : 'Solicitud no válida'
        });
      }
    }
    if (
      [
        '22023', '22P02', '22001', '22003', '22007', '22008', '23502',
        '40001', '40P01', '42501', '23503', '23514', '55000'
      ].includes(error?.code)
    ) {
      return respondUserRpcError(
        res,
        error,
        'Error al guardar formulario'
      );
    }
    if (
      !error?.code &&
      typeof req.body?.username === 'string' &&
      typeof req.body?.expectedUpdatedAt === 'string'
    ) {
      try {
        const { data: matchingVersion, error: versionCheckError } = await supabase
          .from('formularios')
          .select('id')
          .eq('username', req.body.username)
          .eq('year', Number(req.body.year))
          .eq('month', Number(req.body.month))
          .eq('updated_at', req.body.expectedUpdatedAt)
          .maybeSingle();

        if (!versionCheckError && !matchingVersion) {
          logSafeError('Conflicto de versión confirmado tras un error sin SQLSTATE:', {
            code: '40001'
          });
          return res.status(409).json({
            message: 'El formulario cambió desde que lo abriste. No se pudo confirmar el guardado; tus cambios permanecen en pantalla para que puedas copiarlos antes de actualizar.',
            error: 'Conflicto al guardar'
          });
        }
      } catch (versionCheckFailure) {
        logSafeError('No se pudo confirmar la versión tras un error de guardado:', versionCheckFailure);
      }
    }
    logSafeError('❌ Error al guardar formulario:', error);
    res.status(500).json({ message: 'Error al guardar formulario', error: 'Error interno del servidor' });
  }
});

app.patch('/api/formularios/:username/:year/:month/completar', requireAuthenticated, requireSelfOrRole('username', ['lider', 'administrador']), async (req, res) => {
  const { username, year, month } = req.params;
  const requester = req.requester || getRequesterIdentity(req);
  const completed = req.body?.completed !== false;

  try {
    // Mantener la autorización por club.
    if (isManagerRole(requester.role) && !isSuperadmin(requester)) {
      const targetClubCode = await fetchUserClubCode(username);

      if (!requester.clubCode || !targetClubCode || requester.clubCode !== targetClubCode) {
        return res.status(403).json({
          message: 'No autorizado para actualizar formularios de otro club'
        });
      }
    }

    // Localizar el formulario.
    const { data: existingForm, error: existingFormError } = await supabase
      .from('formularios')
      .select('id')
      .eq('username', username)
      .eq('year', parseInt(year))
      .eq('month', parseInt(month))
      .maybeSingle();

    if (existingFormError) throw existingFormError;

    if (!existingForm) {
      return res.status(404).json({
        message: 'No se encontró el formulario para ese periodo'
      });
    }

    // Validar y actualizar dentro de una misma transacción.
    const { data: resultadoRPC, error: errorRPC } = await supabase
      .rpc('completar_formulario_seguro', {
        p_formulario_id: existingForm.id,
        p_completado: completed,
        p_modificado_por: requester.username || username
      });

    if (errorRPC) throw errorRPC;

    if (resultadoRPC?.codigo === 'FORMULARIO_NO_ENCONTRADO') {
      return res.status(404).json({
        message: 'No se encontró el formulario para ese periodo'
      });
    }

    if (resultadoRPC?.codigo === 'JUSTIFICANTES_PENDIENTES') {
      const pendientes = [];

      const missingTransport = Number(
        resultadoRPC.transporte_pendiente || 0
      );

      const missingDiets = Number(
        resultadoRPC.dietas_pendientes || 0
      );

      if (missingTransport > 0) {
        pendientes.push(
          `${missingTransport} ${missingTransport === 1 ? 'gasto' : 'gastos'} de transporte`
        );
      }

      if (missingDiets > 0) {
        pendientes.push(
          `${missingDiets} ${missingDiets === 1 ? 'gasto' : 'gastos'} de dietas`
        );
      }

      return res.status(400).json({
        message: `No puedes completar el formulario. Faltan justificantes en: ${pendientes.join(' y ')}.`
      });
    }

    if (resultadoRPC?.success !== true || !resultadoRPC.formulario) {
      throw new Error('Respuesta inesperada del RPC de completado');
    }

    const data = resultadoRPC.formulario;

    res.json({
      message: completed
        ? 'Formulario marcado como completado'
        : 'Formulario marcado como pendiente',
      formulario: {
        username: data.username,
        year: data.year,
        month: data.month,
        completed: data.completado === true,
        completedAt: data.completado_at || null,
        completedBy: data.completado_by || null
      }
    });

  } catch (error) {
    logSafeError('❌ Error al actualizar estado de completado:', error);

    res.status(500).json({
      message: 'Error al actualizar estado del formulario',
      error: 'Error interno del servidor'
    });
  }
});

app.delete('/api/formularios/:username/:year/:month', requireAuthenticated, requireSelfOrRole('username', ['lider', 'administrador']), async (req, res) => {
  const { username, year, month } = req.params;
  const requester = req.requester || getRequesterIdentity(req);

  try {
    if (isManagerRole(requester.role) && !isSuperadmin(requester)) {
      const targetClubCode = await fetchUserClubCode(username);
      if (!requester.clubCode || !targetClubCode || requester.clubCode !== targetClubCode) {
        return res.status(403).json({ message: 'No autorizado para borrar formularios de otro club' });
      }
    }

    const { data: formulario, error: formularioError } = await supabase
      .from('formularios')
      .select('id')
      .eq('username', username)
      .eq('year', parseInt(year))
      .eq('month', parseInt(month))
      .maybeSingle();

    if (formularioError) throw formularioError;

    if (!formulario) {
      return res.status(404).json({
        message: 'Formulario no encontrado'
      });
    }
const { data: eliminado, error: deleteError } = await supabase
  .rpc('eliminar_formulario_seguro', {
    p_formulario_id: formulario.id
  });

if (deleteError) throw deleteError;

if (eliminado !== true) {
  return res.status(404).json({
    message: 'Formulario no encontrado'
  });
}

    res.json({ message: 'Formulario eliminado exitosamente' });
  } catch (error) {
    logSafeError('Error al eliminar formulario:', error);
    res.status(500).json({ message: 'Error al eliminar formulario', error: 'Error interno del servidor' });
  }
});

// Manejo de errores controlados sin exponer información interna.
app.use((err, req, res, next) => {
  if (err?.status === 403 && err?.message === 'Origen no permitido por CORS') {
    return res.status(403).json({
      message: 'Origen no permitido'
    });
  }

  if (err instanceof multer.MulterError) {
    if (err.code === 'LIMIT_FILE_SIZE') {
      return res.status(400).json({
        message: err.field === 'shield'
          ? 'El escudo excede el tamaño máximo de 2 MB'
          : 'El archivo excede el tamaño máximo de 10 MB'
      });
    }

    return res.status(400).json({
      message: 'Error al procesar el archivo'
    });
  }

  if (err?.message === 'El escudo debe ser una imagen JPG, PNG o WebP') {
    return res.status(400).json({
      message: 'El escudo debe ser una imagen JPG, PNG o WebP'
    });
  }

  if (err?.message === 'Tipo de archivo no permitido') {
    return res.status(400).json({
      message: 'Tipo de archivo no permitido'
    });
  }

  if (res.headersSent) {
    return next(err);
  }

  if (err?.type === 'entity.too.large') {
    return res.status(413).json({
      message: 'La petición supera el tamaño máximo permitido'
    });
  }

  if (err?.type === 'entity.parse.failed') {
    return res.status(400).json({
      message: 'El contenido JSON de la petición no es válido'
    });
  }

  logSafeError('Error no controlado del servidor:', err);

  return res.status(500).json({
    message: 'Error interno del servidor'
  });
});
// ==========================================
// RECORDATORIOS AUTOMÁTICOS DE LIQUIDACIONES
// ==========================================

async function obtenerVoluntariosPendientes(year, month) {
  return listarVoluntariosPushPendientes(supabase, year, month);
}
function crearMensajeRecordatorio(dia) {
  if (dia === 25) {
    return JSON.stringify({
      title: 'GestDeVol - Liquidación pendiente',
      body: 'Recuerda completar tu liquidación mensual.',
      url: '/interfaz_personalizada.html'
    });
  }

  if (dia === 28) {
    return JSON.stringify({
      title: 'GestDeVol - Último recordatorio',
      body: 'Tu liquidación mensual sigue pendiente. Recuerda completarla.',
      url: '/interfaz_personalizada.html'
    });
  }

  throw new Error('Día de recordatorio no válido');
}
async function enviarPushRecordatorio(voluntario, dia) {
  const { username, club_code: clubCode } = voluntario;

  const { data: dispositivos, error } = await supabase
    .from('push_subscriptions')
    .select('endpoint, p256dh, auth')
    .eq('username', username)
    .eq('club_code', clubCode);

  if (error) throw error;

  const resultado = {
  enviados: 0,
  fallidos: 0,
  dispositivos: (dispositivos || []).length
};

  const mensaje = crearMensajeRecordatorio(dia);

  for (const dispositivo of dispositivos || []) {
    try {
      await enviarPushSeguro(webpush, {
        endpoint: dispositivo.endpoint,
        keys: {
          p256dh: dispositivo.p256dh,
          auth: dispositivo.auth
        }
      }, mensaje);

      resultado.enviados++;

    } catch (errorPush) {
      resultado.fallidos++;

      if ([404, 410].includes(errorPush.statusCode)) {
        const { error: deleteError } = await supabase
          .from('push_subscriptions')
          .delete()
          .eq('username', username)
          .eq('club_code', clubCode)
          .eq('endpoint', dispositivo.endpoint);

        if (deleteError) {
          logSafeError('Error eliminando suscripción caducada:', deleteError);
        }
      }

      logSafeError('Error enviando recordatorio Push:', errorPush);
    }
  }

  return resultado;
}
async function liquidacionSiguePendiente(username, clubCode, year, month) {
  const { data: user, error: userError } = await supabase
    .from('users')
    .select('username')
    .eq('username', username)
    .eq('club_code', clubCode)
    .eq('role', 'voluntario')
    .eq('active', true)
    .is('left_at', null)
    .maybeSingle();
  if (userError) throw userError;
  if (!user || String(clubCode).toUpperCase() === 'SUPERADMIN') return false;

  const { data, error } = await supabase
    .from('formularios')
    .select('completado')
    .eq('username', username)
    .eq('year', year)
    .eq('month', month);

  if (error) throw error;

  return !(data || []).some(form => form.completado === true);
}
async function reservarRecordatorio(voluntario, year, month, dia) {
  const { data, error } = await supabase.rpc('claim_push_reminder', {
    p_username: voluntario.username,
    p_club_code: voluntario.club_code,
    p_year: year,
    p_month: month,
    p_reminder_day: dia
  });

  if (error) throw error;

  return data === true;
}
async function registrarResultadoRecordatorio(
  voluntario, year, month, dia, estado
) {
  if (!['sent', 'failed', 'skipped'].includes(estado)) {
    throw new Error('Estado de recordatorio no válido');
  }

  const { error } = await supabase
    .from('push_reminder_log')
    .update({
      status: estado,
      sent_at: estado === 'sent'
        ? new Date().toISOString()
        : null
    })
    .eq('username', voluntario.username)
    .eq('club_code', voluntario.club_code)
    .eq('year', year)
    .eq('month', month)
    .eq('reminder_day', dia)
    .eq('status', 'pending');

  if (error) throw error;
}async function procesarRecordatorios(year, month, dia) {
  if (![25, 28].includes(dia)) {
    throw new Error('Día de recordatorio no válido');
  }

  if (!VAPID_PUBLIC_KEY || !VAPID_PRIVATE_KEY) {
    throw new Error('Web Push no está configurado');
  }

  const pendientes = await obtenerVoluntariosPendientes(year, month);

  console.log(
    `[Recordatorios] ${year}/${month + 1}, día ${dia}: ` +
    `${pendientes.length} voluntarios pendientes`
  );

  const resumen = {
    pendientes: pendientes.length,
    enviados: 0,
    fallidos: 0,
    omitidos: 0
  };

  for (const voluntario of pendientes) {
    try {
      // Comprobar que sigue pendiente.
      if (!await liquidacionSiguePendiente(
        voluntario.username, voluntario.club_code, year, month
      )) {
        resumen.omitidos++;
        continue;
      }

      // No reservar si no tiene dispositivos.
      const { count, error: countError } = await supabase
        .from('push_subscriptions')
        .select('id', { count: 'exact', head: true })
        .eq('username', voluntario.username)
        .eq('club_code', voluntario.club_code);

      if (countError) throw countError;

      if (!count) {
        resumen.omitidos++;
        continue;
      }

      const reservado = await reservarRecordatorio(
        voluntario, year, month, dia
      );

      if (!reservado) {
        resumen.omitidos++;
        continue;
      }
            // Comprobar nuevamente antes de enviar.
      if (!await liquidacionSiguePendiente(
        voluntario.username, voluntario.club_code, year, month
      )) {
        await registrarResultadoRecordatorio(
          voluntario, year, month, dia, 'skipped'
        );

        resumen.omitidos++;
        continue;
      }

      const resultado = await enviarPushRecordatorio(
        voluntario, dia
      );

      const enviado = resultado.enviados > 0;

      await registrarResultadoRecordatorio(
        voluntario,
        year,
        month,
        dia,
        enviado ? 'sent' : 'failed'
      );

      if (enviado) {
        resumen.enviados++;
      } else {
        resumen.fallidos++;
      }

    } catch (error) {
      resumen.fallidos++;
      logSafeError('[Recordatorios] Error procesando voluntario:', error);
    }
  }

  console.log('[Recordatorios] Resultado:', resumen);
  return resumen;
}
async function marcarRecordatoriosInterrumpidos() {
  const limite = new Date(
    Date.now() - 30 * 60 * 1000
  ).toISOString();

  const { data, error } = await supabase
    .from('push_reminder_log')
    .update({
      status: 'interrupted'
    })
    .eq('status', 'pending')
    .lt('claimed_at', limite)
    .select('id');

  if (error) throw error;

  if (data?.length) {
    console.warn(
      `[Recordatorios] ${data.length} reservas interrumpidas detectadas`
    );
  }

  return data?.length || 0;
}
// Rutas de firmas autorizadas: gestion exclusiva del lider del club.
registerFirmaRoutes(app, { supabase, requireAuthenticated, logSafeError });

// Limpieza de firmas revocadas y subidas huerfanas mediante Storage API.
if (process.env.ENABLE_SIGNATURE_CLEANUP === 'true') {
  cron.schedule('30 * * * *', async () => {
    try {
      await runFirmaCleanup(supabase);
    } catch (error) {
      logSafeError('[Firmas] Error en limpieza programada:', error);
    }
  }, { timezone: 'Europe/Madrid', noOverlap: true });
  console.log('[Firmas] Programador de limpieza activado');
}

// Recordatorios automáticos: días 25 y 28 a las 10:00 (España).
// Desactivados hasta completar las pruebas.
if (process.env.ENABLE_PUSH_REMINDERS === 'true') {
  cron.schedule('0 10 25,28 * *', async () => {
    try {
      const partes = new Intl.DateTimeFormat('en-GB', {
        timeZone: 'Europe/Madrid',
        year: 'numeric',
        month: 'numeric',
        day: 'numeric'
      }).formatToParts(new Date());

      const obtener = tipo =>
        Number(partes.find(p => p.type === tipo).value);

      const year = obtener('year');
      const month = obtener('month') - 1;
      const dia = obtener('day');

      await marcarRecordatoriosInterrumpidos();
      await procesarRecordatorios(year, month, dia);

    } catch (error) {
      logSafeError(
        '[Recordatorios] Error en ejecución automática:',
        error
      );
    }
  }, {
    timezone: 'Europe/Madrid',
    noOverlap: true
  });

  console.log('[Recordatorios] Programador activado');
}
async function recuperarRecordatoriosDelDia() {
  const ahora = new Date();

  const partes = new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Madrid',
    year: 'numeric',
    month: 'numeric',
    day: 'numeric',
    hour: 'numeric',
    hourCycle: 'h23'
  }).formatToParts(ahora);

  const obtener = tipo =>
    Number(partes.find(p => p.type === tipo).value);

  const year = obtener('year');
  const month = obtener('month') - 1;
  const dia = obtener('day');
  const hora = obtener('hour');

  if (![25, 28].includes(dia) || hora < 10) {
    return;
  }

  console.log('[Recordatorios] Comprobando envíos pendientes del día');

  await marcarRecordatoriosInterrumpidos();
  await procesarRecordatorios(year, month, dia);
}
// Limpieza diaria de justificantes a las 03:00.
if (process.env.ENABLE_TICKET_CLEANUP !== 'false') {
  cron.schedule('0 3 * * *', async () => {
    await runTicketCleanup();
  }, {
    timezone: 'Europe/Madrid',
    noOverlap: true
  });

  console.log('[Caducidad] Programador diario activado');
} else {
  console.log('[Caducidad] Limpieza automática desactivada');
}
// Limpieza programada de escudos.
if (process.env.ENABLE_SHIELD_CLEANUP === 'true') {
  cron.schedule('15 * * * *', async () => {
    await runShieldCleanup();
  }, {
    timezone: 'Europe/Madrid',
    noOverlap: true
  });

  console.log('[Escudos] Programador de limpieza activado');
}
const PORT = process.env.PORT || 8080;
app.listen(PORT, '0.0.0.0', async () => {
  console.log(`✓ Servidor corriendo en http://localhost:${PORT}`);
  console.log(`✓ También accesible desde: http://192.168.0.24:${PORT}`);
  console.log('✓ Conectado a Supabase');
  if (process.env.ENABLE_PUSH_REMINDERS === 'true') {
  try {
    await recuperarRecordatoriosDelDia();
  } catch (error) {
    logSafeError(
      '[Recordatorios] Error recuperando recordatorios:',
      error
    );
  }
}
  if (process.env.ENABLE_TICKET_CLEANUP !== 'false') {
  await runTicketCleanup();
}
});
