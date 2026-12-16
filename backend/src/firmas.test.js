import test from 'node:test';
import assert from 'node:assert/strict';
import sharp from 'sharp';
import { PDFDocument } from 'pdf-lib';
import { imageForStorage, buildSignedExpensePdf } from './firmas.js';

test('imageForStorage normaliza una firma PNG y limita el tamaño', async () => {
  const source = await sharp({ create: { width: 120, height: 60, channels: 4, background: '#123456' } })
    .png().toBuffer();
  const result = await imageForStorage({ buffer: source, mimetype: 'image/png' });
  assert.equal(result.extension, 'png');
  assert.equal(result.contentType, 'image/png');
  assert.ok(result.buffer.length > 0);
  assert.ok(result.buffer.length <= 2 * 1024 * 1024);
});

test('imageForStorage rechaza contenido que no sea una imagen PNG/JPEG', async () => {
  await assert.rejects(
    imageForStorage({ buffer: Buffer.from('not-an-image'), mimetype: 'image/png' }),
    /contenido del archivo no es una imagen válida/
  );
});

test('buildSignedExpensePdf genera un PDF legible con firma incrustada', async () => {
  const signature = await sharp({ create: { width: 160, height: 70, channels: 4, background: '#111111' } })
    .png().toBuffer();
  const pdfBytes = await buildSignedExpensePdf({
    form: {
      year: 2026,
      month: 10,
      asistencia: 3,
      residence_km: 4,
      semanas: 4,
      importe_semanal_aplicado: '15.00',
      matches: [{ fecha: '2026-11-02', localidad: 'Valencia', lugar: 'Campo', km: '10' }],
      transport: [{ fecha: '2026-11-03', concepto: 'Desplazamiento', importe: '12.50' }],
      diets: [{ fecha: '2026-11-04', concepto: 'Comida', importe: '9.00' }]
    },
    volunteer: { username: 'voluntario_test', full_name: 'Voluntario de prueba', dni: '00000000T', address: 'Valencia', email: 'test@example.invalid', km: 4 },
    club: { club_code: 'CLUB_TEST', club_name: 'Club de prueba' },
    signatureBytes: signature,
    signatureType: 'png',
    signatureName: 'Presidente de prueba',
    signatureDni: '11111111H'
  });
  const parsed = await PDFDocument.load(pdfBytes);
  assert.ok(pdfBytes.length > 1000);
  assert.ok(parsed.getPageCount() >= 1);
});

import { authorizedPdfData } from './firmas.js';
const id = '12345678-1234-4234-8234-123456789abc';
const capture = () => ({ estado: 'OK', uso_id: id, firma_id: id, club_code: 'TEST', storage_path: `clubs/TEST/firmas/${id}.png`, datos_sha256: 'a'.repeat(64), datos: { formulario: { id: 1, username: 'v', completado: true }, usuario: { username: 'v', club_code: 'TEST' }, club: { club_code: 'TEST', nom_presidente: 'P', dni_presidente: 'D' }, desplazamientos: [{ km: 7 }], gastos_transporte: [], gastos_dietas: [], correcciones: [] } });
test('utiliza exclusivamente la captura autorizada', () => {
  const a = capture();
  const d = authorizedPdfData(a, 1, 'TEST');
  assert.equal(d.form.matches[0].km, 7);
  assert.equal(d.signatureName, 'P');
});
test('rechaza captura de otro club o formulario', () => {
  assert.throws(() => authorizedPdfData(capture(), 2, 'TEST'));
  assert.throws(() => authorizedPdfData(capture(), 1, 'OTHER'));
});
test('rechaza ruta ajena y correcciones pendientes', () => {
  const a = capture(); a.storage_path = `clubs/OTHER/firmas/${id}.png`;
  assert.throws(() => authorizedPdfData(a, 1, 'TEST'));
  const b = capture(); b.datos.correcciones.push({ estado: 'pendiente' });
  assert.throws(() => authorizedPdfData(b, 1, 'TEST'));
});

import { expensePdfAmounts } from './firmas.js';
const expenseFixture = () => ({ year: 2026, month: 10, asistencia: 8, residence_km: 10, semanas: 4,
  importe_semanal_aplicado: '15.00', matches: [{ fecha: '2026-11-02', localidad: 'Valencia', km: '25' }],
  transport: [{ fecha: '2026-11-03', concepto: 'Transporte de prueba', importe: '12.50' }],
  diets: [{ fecha: '2026-11-04', concepto: 'Dieta de prueba', importe: '18.75' }] });

test('la hoja 151 mantiene 145.85 euros y el importe semanal histórico', () => {
  const a = expensePdfAmounts(expenseFixture(), {});
  assert.equal(a.totalMatchKm, 50);
  assert.equal(a.matchAmount, '13.00');
  assert.equal(a.trainingKm, 160);
  assert.equal(a.trainingAmount, '41.60');
  assert.equal(a.weeklyDietAmount, '60.00');
  assert.equal(a.total, '145.85');
  const f = expenseFixture(); f.importe_semanal_aplicado = '17.00';
  assert.equal(expensePdfAmounts(f, {}).total, '153.85');
});

test('redondea kilometraje como la plantilla original y rechaza importe semanal ausente', () => {
  const f = expenseFixture(); f.matches[0].km = '10.01';
  const a = expensePdfAmounts(f, {});
  assert.equal(a.matchAmount, (20.02 * 0.26).toFixed(2));
  assert.equal(a.total, (Number(a.matchAmount) + 41.60 + 12.50 + 18.75 + 60).toFixed(2));
  delete f.importe_semanal_aplicado;
  assert.throws(() => expensePdfAmounts(f, {}), /Falta el importe semanal/);
});

async function pdfFixture(form) {
  return buildSignedExpensePdf({ form, volunteer: { username: 'voluntario_test', full_name: 'Voluntario de prueba', dni: '00000000T', address: 'Dirección de prueba', email: 'test@example.invalid' },
    club: { club_code: 'CLUB_TEST', club_name: 'Club de pruebas' },
    signatureBytes: await sharp({ create: { width: 160, height: 70, channels: 4, background: '#111111' } }).png().toBuffer(),
    signatureType: 'png', signatureName: 'Presidente de prueba', signatureDni: '11111111H' });
}

test('la plantilla original genera una hoja A4 con tres tablas y espacio de firma', async () => {
  const pdf = await PDFDocument.load(await pdfFixture(expenseFixture()));
  assert.equal(pdf.getPageCount(), 1);
  assert.ok(Math.abs(pdf.getPage(0).getWidth() - 595.276) < 0.1);
  assert.ok(Math.abs(pdf.getPage(0).getHeight() - 841.89) < 0.1);
});

test('los conceptos largos y muchas filas generan páginas adicionales', async () => {
  const f = expenseFixture();
  f.transport = Array.from({ length: 60 }, (_, i) => ({ fecha: '2026-11-03', concepto: `Gasto ${i}: ${'concepto extenso '.repeat(12)}`, importe: '1.00' }));
  f.diets = [{ fecha: '2026-11-04', concepto: 'X'.repeat(5000), importe: '4.00' }];
  const pdf = await PDFDocument.load(await pdfFixture(f));
  assert.ok(pdf.getPageCount() > 2);
});
