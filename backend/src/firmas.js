import crypto from 'node:crypto';
import multer from 'multer';
import sharp from 'sharp';
import { PDFDocument, StandardFonts, rgb } from 'pdf-lib';

const BUCKET = 'firmas-presidentes';
const MAX_IMAGE_BYTES = 2 * 1024 * 1024;
const MONEY_RE = /^\d{1,8}(?:\.\d{1,2})?$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: MAX_IMAGE_BYTES, files: 1, fields: 8 },
  fileFilter(_req, file, cb) {
    if (!['image/png', 'image/jpeg'].includes(file.mimetype)) {
      return cb(new Error('La firma debe ser una imagen PNG o JPEG'));
    }
    cb(null, true);
  }
});

function httpError(status, message, code = 'FIRMA_ERROR') {
  const error = new Error(message);
  error.status = status;
  error.code = code;
  return error;
}

function rpcError(error) {
  const code = error?.code;
  if (code === '42501') return httpError(403, 'No tienes permisos para gestionar esta firma', 'FIRMA_NO_AUTORIZADA');
  if (code === 'PT409' || code === '23505') return httpError(409, 'La operación ha cambiado o ya no está disponible. Actualiza la información e inténtalo de nuevo.', 'FIRMA_CONFLICTO');
  if (code === '22023' || code === '23514') return httpError(400, 'Los datos de la operación no son válidos', 'FIRMA_DATOS_INVALIDOS');
  return error;
}

function assertLeader(req) {
  const actor = req.requester;
  if (!actor?.username) throw httpError(401, 'Autenticación requerida', 'AUTH_REQUIRED');
  if (actor.role !== 'lider' || !actor.clubCode || actor.clubCode.toUpperCase() === 'SUPERADMIN') {
    throw httpError(403, 'La gestión de firmas está reservada al líder activo de cada club', 'FIRMA_SOLO_LIDER');
  }
  return actor;
}

async function callRpc(supabase, name, args) {
  const { data, error } = await supabase.rpc(name, args);
  if (error) throw rpcError(error);
  return data;
}

export async function imageForStorage(file) {
  if (!file?.buffer?.length || file.buffer.length > MAX_IMAGE_BYTES) {
    throw httpError(400, 'La imagen está vacía o supera los 2 MB', 'FIRMA_IMAGEN_INVALIDA');
  }
  let pipeline;
  let metadata;
  try {
    pipeline = sharp(file.buffer, { failOn: 'error', limitInputPixels: 40_000_000 });
    metadata = await pipeline.metadata();
  } catch {
    throw httpError(400, 'El contenido del archivo no es una imagen válida', 'FIRMA_IMAGEN_INVALIDA');
  }
  if (!['png', 'jpeg'].includes(metadata.format) || !metadata.width || !metadata.height || metadata.width > 8000 || metadata.height > 8000 || metadata.pages > 1) {
    throw httpError(400, 'Solo se admiten imágenes PNG o JPEG estáticas de hasta 8000 × 8000 píxeles', 'FIRMA_IMAGEN_INVALIDA');
  }
  const extension = metadata.format === 'jpeg' ? 'jpg' : 'png';
  let buffer;
  try {
    const normalized = sharp(file.buffer, { failOn: 'error', limitInputPixels: 40_000_000 })
      .rotate()
      .resize({ width: 1800, height: 1200, fit: 'inside', withoutEnlargement: true });
    buffer = extension === 'png'
      ? await normalized.png({ compressionLevel: 9, adaptiveFiltering: true }).toBuffer()
      : await normalized.jpeg({ quality: 88, mozjpeg: true }).toBuffer();
  } catch {
    throw httpError(400, 'No se pudo procesar la imagen de la firma', 'FIRMA_IMAGEN_INVALIDA');
  }
  if (!buffer.length || buffer.length > MAX_IMAGE_BYTES) {
    throw httpError(400, 'La imagen optimizada supera el límite de 2 MB', 'FIRMA_IMAGEN_GRANDE');
  }
  return { buffer, extension, contentType: extension === 'png' ? 'image/png' : 'image/jpeg' };
}

function money(value, label) {
  const raw = String(value ?? '0');
  if (!MONEY_RE.test(raw)) throw httpError(409, `El importe de ${label} no es válido`, 'FORMULARIO_DATOS_INVALIDOS');
  const number = Number(raw);
  if (!Number.isFinite(number) || number < 0 || number > 99_999_999.99) {
    throw httpError(409, `El importe de ${label} está fuera de rango`, 'FORMULARIO_DATOS_INVALIDOS');
  }
  return number;
}

function safeFilename(value) {
  return String(value || 'voluntario').replace(/[^A-Za-z0-9_-]/g, '_').slice(0, 80) || 'voluntario';
}

function wrapText(text, font, size, maxWidth) {
  const words = String(text ?? '').split(/\s+/).filter(Boolean);
  if (!words.length) return [''];
  const lines = [];
  let line = '';
  for (const word of words) {
    const candidate = line ? `${line} ${word}` : word;
    if (font.widthOfTextAtSize(candidate, size) <= maxWidth) { line = candidate; continue; }
    if (line) { lines.push(line); line = ''; }
    for (const ch of word) {
      if (line && font.widthOfTextAtSize(line + ch, size) > maxWidth) { lines.push(line); line = ''; }
      line += ch;
    }
  }
  if (line) lines.push(line);
  return lines;
}

// Mismos redondeos y conceptos que la hoja individual de frontend/js/hojas.js.
export function expensePdfAmounts(form, volunteer) {
  const matches = Array.isArray(form.matches) ? form.matches : [];
  const transport = Array.isArray(form.transport) ? form.transport : [];
  const diets = Array.isArray(form.diets) ? form.diets : [];
  const attendance = Number(form.asistencia || 0);
  const residenceKm = Number(form.residence_km ?? volunteer.km ?? 0);
  const weeks = Number(form.semanas || 0);
  if (![attendance, residenceKm, weeks].every(Number.isFinite) || attendance < 0 || residenceKm < 0 || weeks < 0 ||
      !Number.isInteger(attendance) || !Number.isInteger(weeks) || !Number.isInteger(form.month) || form.month < 0 || form.month > 11 || !Number.isInteger(form.year)) {
    throw httpError(409, 'Los datos de asistencia, kilómetros, semanas o periodo no son válidos', 'FORMULARIO_DATOS_INVALIDOS');
  }
  if (form.importe_semanal_aplicado == null) {
    throw httpError(409, 'Falta el importe semanal aplicado', 'FORMULARIO_DATOS_INVALIDOS');
  }
  const weeklyRate = money(form.importe_semanal_aplicado, 'semanal aplicado');
  const totalMatchKm = matches.reduce((sum, item) => sum + money(item.km, 'kilómetros') * 2, 0);
  const matchAmount = (totalMatchKm * 0.26).toFixed(2);
  const trainingKm = residenceKm * 2 * attendance;
  const trainingAmount = (trainingKm * 0.26).toFixed(2);
  const transportAmount = transport.reduce((sum, item) => sum + money(item.importe, 'transporte'), 0);
  const dietAmount = diets.reduce((sum, item) => sum + money(item.importe, 'dietas'), 0);
  const weeklyDietAmount = (weeks * weeklyRate).toFixed(2);
  const total = (Number(matchAmount) + Number(trainingAmount) + transportAmount + Number(weeklyDietAmount) + dietAmount).toFixed(2);
  return { matches, transport, diets, attendance, residenceKm, weeks, weeklyRate, totalMatchKm, matchAmount, trainingKm, trainingAmount, transportAmount, dietAmount, weeklyDietAmount, total };
}

// La dirección histórica puede contener un correo concatenado; misma separación que en hojas.js.
function splitAddressAndEmail(addressValue, emailValue) {
  const cleanAddress = String(addressValue || '').replace(/\s+/g, ' ').trim();
  const cleanEmail = String(emailValue || '').trim();
  const mergedMatch = cleanAddress.match(/^(.*?)(?:\s*)correo\s*electr[oó]nico\s*:\s*(.+)$/i);
  const markerMatch = cleanAddress.match(/^(.*?)(?:\s*)correo\b\s*:?(.*)$/i);
  if (mergedMatch) return { address: mergedMatch[1].trim(), email: cleanEmail || mergedMatch[2].trim() };
  if (markerMatch) return { address: markerMatch[1].trim(), email: cleanEmail || markerMatch[2].replace(/^\s*electr[oó]nico\s*:?\s*/i, '').trim() };
  return { address: cleanAddress, email: cleanEmail };
}

export async function buildSignedExpensePdf({ form, volunteer, club, signatureBytes, signatureType, signatureName, signatureDni }) {
  const amounts = expensePdfAmounts(form, volunteer);
  const { matches, transport, diets, attendance, residenceKm, weeks, weeklyRate, totalMatchKm, matchAmount, trainingKm, trainingAmount, transportAmount, dietAmount, weeklyDietAmount, total } = amounts;
  const pdf = await PDFDocument.create();
  const font = await pdf.embedFont(StandardFonts.Helvetica);
  const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  const signature = signatureType === 'png' ? await pdf.embedPng(signatureBytes) : await pdf.embedJpg(signatureBytes);
  const mm = n => n * 72 / 25.4;
  const H = 297, W = 210, bottom = 282;
  const color = (r,g,b) => rgb(r/255,g/255,b/255);
  const green = color(0,77,64), cyan = color(224,247,250), alternate = color(249,249,249), totalFill = color(178,223,219), dark = color(44,62,80), clubGreen = color(56,142,60);
  const title = 'LIQUIDACIÓN DE GASTOS DE CARACTER INDIVIDUAL POR DESPLAZAMIENTOS';
  const months = ['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'];
  const contact = splitAddressAndEmail(form.residence_address ?? volunteer.address, volunteer.email);
  const period = `${months[form.month]}`;
  const name = volunteer.full_name || volunteer.username || '';
  const dni = volunteer.dni || '';
  const weeklyText = `Gasto por dietas (sin justificación): ${weeks} semanas x ${weeklyRate.toFixed(2)}€ = ${weeklyDietAmount} €`;
  const date = new Intl.DateTimeFormat('es-ES', { timeZone: 'Europe/Madrid' }).format(new Date());
  const dateLabel = value => String(value || '').slice(0,10);
  const matchRows = matches.map(item => [dateLabel(item.fecha), item.localidad || '', (money(item.km, 'kilómetros') * 2).toFixed(2)]);
  const matchTotals = [['TOTAL','',totalMatchKm.toFixed(2)],['','Importe por km','0,26'],['','Importe total (€)',matchAmount]];
  const expenseRows = items => items.map(item => [dateLabel(item.fecha), item.concepto || '', money(item.importe, 'gastos').toFixed(2)]);
  const transportRows = expenseRows(transport), dietRows = expenseRows(diets);
  const matchCols = [{x:10,w:55},{x:70,w:75},{x:150,w:40}];
  const expenseCols = [{x:10,w:40},{x:55,w:60},{x:120,w:40}];
  let page, y = 15;
  const linesFor = (value, f, size, width) => wrapText(value,f,size,mm(width));
  const rowLines = (values, cols) => values.map((value,i) => linesFor(value,bold,10,cols[i].w-5));
  const rowHeight = (values,cols) => 7 + (Math.max(...rowLines(values,cols).map(x=>x.length))-1)*4.5;
  const tableHeight = (rows, cols, hasTotal) => 7+7+rows.reduce((n,r)=>n+rowHeight(r,cols),0)+(hasTotal?10:3);
  const identityLines = (n,d,width) => [...(n ? linesFor(n,font,10,width) : []), ...(d ? linesFor(d,font,10,width) : [])];
  const leftIdentity = identityLines(signatureName,signatureDni,89);
  const rightIdentity = identityLines(name,dni,43);
  // Mantener los dos bloques y la fecha juntos; se amplía solo si hay nombres largos.
  const signatureHeight = 10+20+8+Math.max(1,leftIdentity.length,rightIdentity.length)*6+8;
  function headerMetrics(size) {
    const scale=size/11, infoSize=Math.max(size-3,7), lineH=6*scale;
    const names=linesFor(`Nombre: ${name}`,font,infoSize,83);
    const dnis=linesFor(`DNI: ${dni}`,font,infoSize,97);
    const address=linesFor(`Dirección: ${contact.address}`,font,infoSize,176);
    const email=linesFor(`Correo electrónico: ${contact.email}`,font,infoSize,176);
    const a=11*scale+(Math.max(names.length,dnis.length)-1)*lineH;
    const e=a+address.length*lineH+scale;
    const k=e+email.length*lineH, m=k+7*scale;
    const boxHeight=m+6*scale;
    return {scale,infoSize,lineH,names,dnis,address,email,a,e,k,m,boxHeight};
  }
  function estimate(size) {
    const h=headerMetrics(size);
    return 15+8*size/14+7*size/13+10*size/11+h.boxHeight+2*h.scale+25+
      tableHeight([...matchRows,...matchTotals],matchCols,false)+
      (transportRows.length ? tableHeight(transportRows,expenseCols,true) : 5)+
      (dietRows.length ? tableHeight(dietRows,expenseCols,true) : 5)+13+signatureHeight;
  }
  let fs=14;
  while (fs>7 && estimate(fs)>bottom) fs--;
  // En documentos largos, reducir la cabecera no evita las páginas adicionales.
  if (estimate(fs)>bottom) fs=14;
  if (13+signatureHeight>bottom-15) {
    throw httpError(409, 'Los datos de firma son demasiado extensos para la hoja', 'FORMULARIO_DATOS_INVALIDOS');
  }
  // Header and tables use the original millimetre positions on A4.
  function newPage() { page=pdf.addPage([mm(W),mm(H)]); y=15; }
  function text(value,x,baseline,{size=10,f=font,c=dark,width,align='left'}={}) {
    const s=String(value??'');
    if (!s) return;
    let pt=size;
    if(width) pt=Math.min(pt,mm(width)*pt/Math.max(1,f.widthOfTextAtSize(s,pt)));
    const tw=f.widthOfTextAtSize(s,pt);
    const px=mm(x)-(align==='center'?tw/2:align==='right'?tw:0);
    page.drawText(s,{x:px,y:mm(H-baseline),size:pt,font:f,color:c});
  }
  function textLines(lines,x,baseline,opts,lineH) { lines.forEach((s,i)=>text(s,x,baseline+i*lineH,opts)); }
  function rect(x,top,w,h,c) { page.drawRectangle({x:mm(x),y:mm(H-top-h),width:mm(w),height:mm(h),color:c}); }
  function roundRect(x,top,w,h,r,c) {
    // Overlapping shapes of the same fill produce a rounded rectangular box.
    rect(x+r,top,w-2*r,h,c); rect(x,top+r,w,h-2*r,c);
    for (const cx of [x+r,x+w-r]) for (const cy of [top+r,top+h-r])
      page.drawCircle({x:mm(cx),y:mm(H-cy),size:mm(r),color:c});
  }
  function ensure(height) { if(y+height>bottom) newPage(); }
  const h=headerMetrics(fs);
  newPage();
  text(title,105,y,{size:fs,f:bold,c:green,width:194,align:'center'}); y+=8*fs/14;
  text(club.club_name||club.club_code,105,y,{size:fs-1,f:bold,c:clubGreen,width:194,align:'center'}); y+=7*fs/13;
  text(`CIF: ${club.club_code||''}`,105,y,{size:h.infoSize,c:color(60,60,60),width:194,align:'center'}); y+=10*fs/11;
  // Si la información de contacto es excepcionalmente extensa, se divide en páginas.
  if (y+h.boxHeight+2*h.scale>bottom) {
    const entries=[...h.names,...h.dnis,...h.address,...h.email,`Kilómetros hasta el club: ${residenceKm}`,`Año: ${form.year}`,`Mes: ${period}`];
    let i=0;
    while(i<entries.length){
      if(bottom-y<10+h.lineH) newPage();
      const count=Math.max(1,Math.floor((bottom-y-8)/h.lineH));
      const fragment=entries.slice(i,i+count);
      roundRect(8,y-2,194,fragment.length*h.lineH+5,3,color(227,242,253));
      textLines(fragment,12,y+4,{size:h.infoSize,width:185},h.lineH);
      y+=fragment.length*h.lineH+8;
      i+=fragment.length;
    }
  } else {
    roundRect(8,y-2,194,h.boxHeight,3,color(227,242,253));
    textLines(h.names,12,y+4*h.scale,{size:h.infoSize},h.lineH);
    textLines(h.dnis,100,y+4*h.scale,{size:h.infoSize},h.lineH);
    textLines(h.address,12,y+h.a,{size:h.infoSize},h.lineH);
    textLines(h.email,12,y+h.e,{size:h.infoSize},h.lineH);
    text(`Kilómetros hasta el club: ${residenceKm}`,12,y+h.k,{size:h.infoSize,width:83});
    text(`Año: ${form.year}`,100,y+h.k,{size:h.infoSize});
    text(`Mes: ${period}`,12,y+h.m,{size:h.infoSize});
    y+=h.boxHeight+2*h.scale;
  }
  ensure(25);
  // La caja del resumen en la plantilla original es cian claro.
  roundRect(8,y-2,194,Math.max(14,15*h.scale),2,cyan);
  text('Resumen de Recorridos:',12,y+3*h.scale,{size:h.infoSize});
  text(`Km hasta el club: ${residenceKm}`,12,y+9,{width:55});
  text(`Asistencia a entrenamientos y partidos: ${attendance}`,70,y+9,{width:68});
  text(`Recorrido: ${trainingKm.toFixed(2)} km`,140,y+9,{width:58});
  y+=15;
  text(`Total gasto en recorrido: ${trainingAmount} €`,140,y+3,{c:color(33,150,243),width:61}); y+=10;

  function tableHeading(label,cols,headers) {
    text(label,10,y,{size:12,f:bold,c:green,width:190}); y+=7;
    cols.forEach((col,i)=>{rect(col.x-2,y-5,col.w,8,cyan);text(headers[i],col.x,y,{f:bold,c:green,width:col.w-5});});
    y+=6;
  }
  function table(label,cols,headers,rows,totals=[],expenseTotal=null) {
    ensure(24);
    tableHeading(label,cols,headers);
    function continued(){newPage();tableHeading(label,cols,headers);}
    for(const [idx,values] of [...rows,...totals].entries()) {
      const cellLines=rowLines(values,cols), count=Math.max(...cellLines.map(l=>l.length));
      const bg=idx===rows.length&&totals.length?totalFill:idx%2===0?alternate:cyan;
      let start=0;
      while(start<count) {
        if(y+7>bottom) continued();
        const n=Math.min(count-start,Math.max(1,Math.floor((bottom-y-7)/4.5)+1));
        const height=7+(n-1)*4.5;
        cols.forEach((col,i)=>{
          rect(col.x-2,y-4,col.w,height,bg);
          textLines(cellLines[i].slice(start,start+n),col.x,y,{f:bold},4.5);
        });
        y+=height;start+=n;
        if(start<count) continued();
      }
    }
    if(expenseTotal){
      if(y+10>bottom)continued();
      rect(8,y-4,150,7,totalFill);
      text(expenseTotal[0],10,y,{f:bold,width:107});text(expenseTotal[1],120,y,{f:bold,width:35});y+=10;
    }else y+=3;
  }
  table('Tabla de Desplazamientos',matchCols,['Fecha','Localidad','Km (ida y vuelta)'],matchRows,matchTotals);
  if(transportRows.length) table('Tabla de Gastos de Transporte',expenseCols,['Fecha','Concepto','Importe (€)'],transportRows,[],['TOTAL GASTO TRANSPORTE',transportAmount.toFixed(2)]); else y+=5;
  if(dietRows.length) table('Tabla de gastos: dietas y material deportivo con justificación',expenseCols,['Fecha','Concepto','Importe (€)'],dietRows,[],['TOTAL GASTO DIETAS',dietAmount.toFixed(2)]); else y+=5;
  // No separar el total de la zona de firma en un salto de página normal.
  ensure(13+signatureHeight);
  roundRect(8,y-2,194,9,2,color(232,245,233));
  text(weeklyText,12,y+5,{size:11,f:bold,c:clubGreen,width:185});y+=13;
  text(`TOTAL DE GASTOS: ${total} €`,10,y,{size:13,f:bold,c:color(233,30,99),width:190});y+=10;
  text('Firma del presidente:',10,y);text('Firma del solicitante:',150,y);
  // Imagen únicamente en el lado del presidente, sin servirse al navegador aparte del PDF.
  const availableWidth=mm(46),availableHeight=mm(16);
  const scale=Math.min(availableWidth/signature.width,availableHeight/signature.height);
  const sw=signature.width*scale, sh=signature.height*scale;
  page.drawImage(signature,{x:mm(10)+(availableWidth-sw)/2,y:mm(H-y-19),width:sw,height:sh});
  y+=20;
  text('________________________',10,y);text('________________________',150,y);
  y+=8;
  textLines(leftIdentity,10,y,{width:89},6);
  textLines(rightIdentity,150,y,{width:43},6);
  y+=Math.max(1,leftIdentity.length,rightIdentity.length)*6;
  text(`Fecha: ${date}`,190,y,{align:'right',width:43});
  return Buffer.from(await pdf.save());
}

function validPath(path, id, club) {
  if (typeof path !== 'string' || typeof id !== 'string' || !UUID_RE.test(id)) return false;
  const match = /^clubs\/([A-Za-z0-9_-]{1,50})\/firmas\/([0-9a-f-]+)\.(png|jpg)$/.exec(path);
  return Boolean(match && match[2] === id && (!club || match[1] === club) && match[1].toUpperCase() !== 'SUPERADMIN');
}

export function authorizedPdfData(auth, formularioId, clubCode) {
  const d = auth?.datos;
  if (auth?.estado !== 'OK' || !UUID_RE.test(String(auth.uso_id || '')) ||
      auth.club_code !== clubCode || !validPath(auth.storage_path, auth.firma_id, clubCode) ||
      !/^[0-9a-f]{64}$/.test(auth.datos_sha256 || '') ||
      !d?.formulario || d.formulario.id !== formularioId || d.formulario.completado !== true ||
      !d.usuario || d.usuario.username !== d.formulario.username || d.usuario.club_code !== clubCode ||
      d.club?.club_code !== clubCode || !d.club.nom_presidente || !d.club.dni_presidente ||
      ![d.desplazamientos, d.gastos_transporte, d.gastos_dietas, d.correcciones].every(Array.isArray) ||
      d.correcciones.some(c => c.estado !== 'revisada')) {
    throw httpError(409, 'Captura autorizada no válida', 'FIRMA_CAPTURA_INVALIDA');
  }
  return { form: { ...d.formulario, matches: d.desplazamientos, transport: d.gastos_transporte, diets: d.gastos_dietas },
    volunteer: d.usuario, club: d.club, signatureName: d.club.nom_presidente, signatureDni: d.club.dni_presidente };
}

async function processCleanup(supabase, log = console) {
  const summary = { firmas: 0, subidas: 0, pendientes: 0, errores: 0 };
  for (const name of ['recuperar_firmas_reaparecidas', 'recuperar_subidas_firmas_huerfanas', 'recuperar_usos_firmas_caducados']) {
    const { error } = await supabase.rpc(name);
    if (error) {
      summary.errores++;
      log.error(`[Firmas] No se pudo ejecutar ${name}: ${error.code || "ERROR"}`);
    }
  }
  const pending = await callRpc(supabase, 'listar_limpieza_firmas_pendiente', { p_limite: 100 });
  for (const firmaId of pending?.firmas || []) {
    try {
      if (!UUID_RE.test(String(firmaId))) throw new Error("Identificador inválido");
      const authorized = await callRpc(supabase, 'autorizar_limpieza_firma', { p_firma_id: firmaId });
      if (authorized?.estado !== 'OK') continue;
      if (authorized.firma_id !== firmaId || !UUID_RE.test(String(authorized.intento_id || '')) || !validPath(authorized.storage_path, firmaId)) throw new Error('Autorización de limpieza inválida');
      const { error: removeError } = await supabase.storage.from(BUCKET).remove([authorized.storage_path]);
      const finalized = await callRpc(supabase, 'finalizar_limpieza_firma', {
        p_firma_id: firmaId,
        p_intento_id: authorized.intento_id
      });
      if (removeError) summary.errores++;
      if (finalized?.estado === 'OK') summary.firmas++;
      else if (finalized?.estado === 'PENDIENTE') summary.pendientes++;
      else summary.errores++;
    } catch (error) {
      summary.errores++;
      log.error('[Firmas] Error limpiando una firma revocada:', error?.code || 'ERROR');
    }
  }
  for (const operationId of pending?.subidas || []) {
    try {
      if (!UUID_RE.test(String(operationId))) throw new Error("Identificador inválido");
      const authorized = await callRpc(supabase, 'autorizar_limpieza_subida_firma', { p_operacion_id: operationId });
      if (authorized?.estado !== 'OK') continue;
      if (authorized.operacion_id !== operationId || !UUID_RE.test(String(authorized.intento_id || '')) || !validPath(authorized.storage_path, operationId)) throw new Error('Autorización de limpieza inválida');
      const { error: removeError } = await supabase.storage.from(BUCKET).remove([authorized.storage_path]);
      const finalized = await callRpc(supabase, 'finalizar_limpieza_subida_firma', {
        p_operacion_id: operationId,
        p_intento_id: authorized.intento_id
      });
      if (removeError) summary.errores++;
      if (finalized?.estado === 'OK') summary.subidas++;
      else if (finalized?.estado === 'PENDIENTE') summary.pendientes++;
      else summary.errores++;
    } catch (error) {
      summary.errores++;
      log.error('[Firmas] Error limpiando una subida huérfana:', error?.code || 'ERROR');
    }
  }
  return summary;
}

export function registerFirmaRoutes(app, { supabase, requireAuthenticated, logSafeError = console.error }) {
  const leaderOnly = (req, res, next) => {
    try {
      assertLeader(req);
      next();
    } catch (error) {
      res.status(error.status || 403).json({ message: error.message, code: error.code });
    }
  };

  const handle = (label, fn) => async (req, res) => {
    try {
      await fn(req, res);
    } catch (error) {
      logSafeError(`[Firmas] ${label}:`, error);
      res.status(error.status || 500).json({
        message: error.status ? error.message : 'No se pudo completar la operación de firma',
        code: error.code || 'FIRMA_ERROR'
      });
    }
  };

  app.post('/api/firmas/subidas', requireAuthenticated, leaderOnly, (req, res, next) => {
    upload.single('firma')(req, res, error => {
      if (error) return res.status(400).json({ message: error.message, code: 'FIRMA_ARCHIVO_INVALIDO' });
      next();
    });
  }, handle('subir firma', async (req, res) => {
    const actor = assertLeader(req);
    if (!req.file) throw httpError(400, 'Selecciona una imagen de firma', 'FIRMA_ARCHIVO_REQUERIDO');
    const image = await imageForStorage(req.file);
    const operation = await callRpc(supabase, 'registrar_subida_firma_segura', {
      p_actor: actor.username,
      p_extension: image.extension
    });
    if (operation?.estado !== 'OK' || operation.club_code !== actor.clubCode || !validPath(operation.storage_path, operation.operacion_id, actor.clubCode) || !operation.storage_path.endsWith('.' + image.extension)) {
      throw httpError(409, 'No se pudo reservar la subida de la firma', 'FIRMA_SUBIDA_NO_RESERVADA');
    }
    const { error: uploadError } = await supabase.storage.from(BUCKET).upload(operation.storage_path, image.buffer, {
      contentType: image.contentType,
      upsert: false,
      cacheControl: '3600'
    });
    if (uploadError) throw httpError(502, 'No se pudo guardar la imagen de firma en Storage', 'FIRMA_STORAGE_ERROR');
    const confirmed = await callRpc(supabase, 'confirmar_subida_firma_segura', {
      p_actor: actor.username,
      p_operacion_id: operation.operacion_id
    });
    if (confirmed?.estado !== 'OK' || confirmed.operacion_id !== operation.operacion_id || confirmed.club_code !== actor.clubCode || confirmed.storage_path !== operation.storage_path) throw httpError(409, 'La subida no pudo confirmarse. Se limpiará mediante el proceso seguro de Storage.', 'FIRMA_SUBIDA_NO_CONFIRMADA');
    res.status(201).json({
      message: 'Imagen subida y validada. Todavía no está autorizada como firma vigente.',
      operacionId: operation.operacion_id
    });
  }));

  app.post('/api/firmas/vincular', requireAuthenticated, leaderOnly, handle('vincular firma', async (req, res) => {
    const actor = assertLeader(req);
    const { operacionId, evidencia, firmaAnteriorEsperada = null } = req.body || {};
    if (!UUID_RE.test(String(operacionId || ''))) throw httpError(400, 'Identificador de operación no válido', 'FIRMA_OPERACION_INVALIDA');
    if (firmaAnteriorEsperada !== null && !UUID_RE.test(String(firmaAnteriorEsperada))) throw httpError(400, 'Identificador de firma anterior no válido', 'FIRMA_ANTERIOR_INVALIDA');
    if (typeof evidencia !== 'string' || evidencia.trim().length < 1 || evidencia.trim().length > 2000) throw httpError(400, 'La evidencia de autorización debe tener entre 1 y 2000 caracteres', 'FIRMA_EVIDENCIA_INVALIDA');
    // La autorización automática del acuerdo permanece bloqueada hasta revisión jurídica.
    const result = await callRpc(supabase, 'vincular_firma_segura', {
      p_actor: actor.username,
      p_operacion_id: operacionId,
      p_autoriza_acuerdos: false,
      p_autoriza_hojas_gastos: true,
      p_evidencia: evidencia.trim(),
      p_firma_anterior_esperada: firmaAnteriorEsperada
    });
    if (result?.estado !== 'OK' || result.firma_id !== operacionId || result.club_code !== actor.clubCode) throw httpError(409, 'No se pudo activar la firma autorizada', 'FIRMA_VINCULACION_FALLIDA');
    res.json({ message: 'Firma autorizada para hojas de gastos', firmaId: result.firma_id });
  }));

  app.get('/api/firmas/vigente', requireAuthenticated, leaderOnly, handle('consultar firma vigente', async (req, res) => {
    const actor = assertLeader(req);
    const result = await callRpc(supabase, 'consultar_firma_vigente_segura', { p_actor: actor.username });
    res.json(result);
  }));

  app.get('/api/firmas/historial', requireAuthenticated, leaderOnly, handle('consultar historial', async (req, res) => {
    const actor = assertLeader(req);
    const limit = Number(req.query.limit ?? 50);
    const offset = Number(req.query.offset ?? 0);
    if (!Number.isInteger(limit) || limit < 1 || limit > 100 || !Number.isInteger(offset) || offset < 0) {
      throw httpError(400, 'Paginación no válida', 'FIRMA_PAGINACION_INVALIDA');
    }
    const result = await callRpc(supabase, 'consultar_historial_firmas_seguro', {
      p_actor: actor.username,
      p_limite: limit,
      p_offset: offset
    });
    res.json(result);
  }));

  app.post('/api/firmas/revocar', requireAuthenticated, leaderOnly, handle('revocar firma', async (req, res) => {
    const actor = assertLeader(req);
    const { firmaId, motivo } = req.body || {};
    if (!UUID_RE.test(String(firmaId || '')) || typeof motivo !== 'string' || motivo.trim().length < 1 || motivo.trim().length > 1000) {
      throw httpError(400, 'Identificador o motivo de revocación no válido', 'FIRMA_REVOCACION_INVALIDA');
    }
    const result = await callRpc(supabase, 'revocar_firma_segura', {
      p_actor: actor.username,
      p_firma_id: firmaId,
      p_motivo: motivo.trim()
    });
    if (result?.estado !== 'OK' || result.firma_id !== firmaId) throw httpError(409, 'No se confirmó la revocación', 'FIRMA_REVOCACION_FALLIDA');
    res.json({ message: 'Firma revocada. Su imagen queda pendiente de limpieza segura.', ...result });
  }));

  app.get('/api/formularios/:formularioId/hoja-gastos-firmada', requireAuthenticated, leaderOnly, handle('generar hoja firmada', async (req, res) => {
    const actor = assertLeader(req);
    const formularioId = Number(req.params.formularioId);
    if (!Number.isSafeInteger(formularioId) || formularioId <= 0) throw httpError(400, 'Identificador de formulario no válido', 'FORMULARIO_ID_INVALIDO');

    const authorization = await callRpc(supabase, 'autorizar_uso_firma_hoja_seguro', {
      p_actor: actor.username,
      p_formulario_id: formularioId
    });
    if (authorization?.estado === 'MANUAL') {
      return res.status(409).json({
        code: 'FIRMA_MANUAL_REQUERIDA',
        message: 'Este formulario no cumple las condiciones de firma automática. Debe generarse y firmarse manualmente.'
      });
    }
    if (authorization?.estado !== 'OK' || !UUID_RE.test(String(authorization.uso_id || ''))) {
      throw httpError(409, 'No se pudo autorizar la generación de la hoja de gastos', 'FIRMA_USO_NO_AUTORIZADO');
    }

    let pdfBytes;
    try {
      const captured = authorizedPdfData(authorization, formularioId, actor.clubCode);
      const signatureResult = await supabase.storage.from(BUCKET).download(authorization.storage_path);
      if (signatureResult.error || !signatureResult.data) throw httpError(502, 'No se pudo recuperar la firma privada', 'FIRMA_STORAGE_ERROR');
      const signatureBytes = Buffer.from(await signatureResult.data.arrayBuffer());
      if (!signatureBytes.length || signatureBytes.length > MAX_IMAGE_BYTES) throw httpError(409, 'Imagen de firma inválida');
      const extension = authorization.storage_path.endsWith('.png') ? 'png' : 'jpg';
      pdfBytes = await buildSignedExpensePdf({ ...captured, signatureBytes, signatureType: extension });
      const hash = crypto.createHash('sha256').update(pdfBytes).digest('hex');
      const finalized = await callRpc(supabase, 'finalizar_uso_firma_hoja_seguro', {
        p_actor: actor.username,
        p_uso_id: authorization.uso_id,
        p_pdf_sha256: hash
      });
      if (finalized?.estado !== 'OK') throw httpError(409, 'Los datos o la autorización cambiaron durante la generación. No se entregó el PDF.', 'FIRMA_PDF_INVALIDADO');
    } catch (error) {
      try {
        const failure = await supabase.rpc('finalizar_uso_firma_hoja_seguro', {
          p_actor: actor.username,
          p_uso_id: authorization.uso_id,
          p_pdf_sha256: null
        });
        if (failure.error) logSafeError('[Firmas] No se confirmó cierre fallido:', failure.error);
      } catch (closeError) { logSafeError('[Firmas] No se confirmó cierre fallido:', closeError); }
      throw error;
    }

    res.setHeader('Content-Type', 'application/pdf');
    res.setHeader('Content-Length', String(pdfBytes.length));
    res.setHeader('Content-Disposition', `attachment; filename="hoja_gastos_${safeFilename(req.params.formularioId)}.pdf"`);
    res.setHeader('Cache-Control', 'private, no-store');
    res.send(pdfBytes);
  }));
}

export async function runFirmaCleanup(supabase, log = console) {
  try {
    const result = await processCleanup(supabase, log);
    log.log('[Firmas] Limpieza completada:', result);
    return result;
  } catch (error) {
    log.error('[Firmas] Error general de limpieza:', error?.code || 'ERROR');
    throw error;
  }
}
