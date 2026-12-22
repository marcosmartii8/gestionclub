import assert from 'node:assert/strict';
import test from 'node:test';
import fs from 'node:fs';
import vm from 'node:vm';
import { ACUERDO_VERSION, puedeValidarAcuerdo, obtenerValidacionAcuerdo, registerAcuerdoValidacionRoutes } from './acuerdo-validacion.js';

const lider = { username: 'lider_A', role: 'lider', clubCode: 'CLUB_A', source: 'jwt' };
const otroLider = { username: 'lider_B', role: 'lider', clubCode: 'CLUB_B', source: 'jwt' };
const fecha = '2026-12-22T12:00:00Z';
const usuario = { username: 'voluntario_A', club_code: 'CLUB_A', role: 'voluntario', full_name: 'Persona ficticia', dni: 'TEST', address: 'Calle ficticia', city: 'Ciudad', postal_code: '00000' };
const club = { club_code: 'CLUB_A', club_name: 'Club de prueba', legal_name: 'Club de prueba', registered_address: 'Calle ficticia', registry_name: 'Registro', registry_section: '1', registry_number: '001', registry_date: '2020-01-01', nom_presidente: 'Presidente ficticio', dni_presidente: 'TEST', signature_city: 'Ciudad' };
const makeDb = () => {
  const values = new Map(), calls = [];
  return {
    calls, values,
    rpc: async (name, args) => {
      calls.push({ name, args });
      assert.equal(name, 'gestionar_validacion_acuerdo_voluntariado');
      if (args.p_validado !== null) values.set(args.p_club_code, args.p_validado);
      const validado = values.get(args.p_club_code) ?? false;
      return { data: { version: ACUERDO_VERSION, validado, registradoAt: values.has(args.p_club_code) ? fecha : null }, error: null };
    },
    from: table => ({ select: () => ({ eq: () => ({ maybeSingle: async () => ({ data: table === 'users' ? usuario : club }) }) }) })
  };
};
function routes(db) {
  const routes = new Map();
  const app = {
    get(path, role, handler) { assert.deepEqual(role, ['lider']); routes.set('GET '+path, handler); },
    patch(path, role, handler) { assert.deepEqual(role, ['lider']); routes.set('PATCH '+path, handler); }
  };
  const requireRole = x => [...x];
  const logSafeError = () => {};
  registerAcuerdoValidacionRoutes({ app, supabase: db, requireRole, logSafeError });
  const server = fs.readFileSync(new URL('./server.js', import.meta.url), 'utf8');
  const i = server.indexOf("app.get('/api/users/:username/acuerdo'");
  const j = server.indexOf("app.post('/api/users',", i);
  assert.ok(i >= 0 && j > i);
  vm.runInNewContext(server.slice(i,j), {
    app, requireRole, supabase: db, logSafeError, ACUERDO_VERSION,
    puedeValidarAcuerdo, obtenerValidacionAcuerdo, getRequesterIdentity: () => ({})
  });
  return routes;
}
async function call(handler, requester, data = {}) {
  const response = { code: 200, headers: {}, status(c) { this.code = c; return this; }, set(k,v) { this.headers[k] = v; return this; }, json(v) { this.body = v; return this; } };
  await handler({ requester, params: { username: usuario.username }, query: { version: ACUERDO_VERSION }, ...data }, response);
  return response;
}
const p = '/api/acuerdo-voluntariado/validacion';
const d = '/api/users/:username/acuerdo';

test('solo líder del club autenticado mediante JWT', () => {
  assert.equal(puedeValidarAcuerdo(lider), true);
  for (const actor of [null, { ...lider, role: 'administrador' }, { ...lider, role: 'voluntario' }, { ...lider, username: 'superadmin' }, { ...lider, clubCode: 'SUPERADMIN' }, { ...lider, clubCode: '' }, { ...lider, source: 'none' }]) {
    assert.equal(puedeValidarAcuerdo(actor), false);
  }
});
test('estado inicial bloqueado y descarga rechazada', async () => {
  const db = makeDb(), r = routes(db);
  const estado = await call(r.get('GET '+p), lider);
  assert.equal(estado.body.validado, false);
  assert.equal(estado.headers['Cache-Control'], 'no-store');
  const desc = await call(r.get('GET '+d), lider);
  assert.equal(desc.code, 403);
  assert.match(desc.body.message, /desde su perfil/);
  assert.equal(desc.body.user, undefined);
});
test('confirmar, descargar, revocar y bloquear de nuevo', async () => {
  const db = makeDb(), r = routes(db);
  const confirmar = await call(r.get('PATCH '+p), lider, { body: { version: ACUERDO_VERSION, validado: true } });
  assert.equal(confirmar.code, 200);
  assert.equal(confirmar.body.validado, true);
  const desc = await call(r.get('GET '+d), lider);
  assert.equal(desc.code, 200);
  assert.equal(desc.body.acuerdoVersion, ACUERDO_VERSION);
  assert.equal(desc.body.user.username, usuario.username);
  assert.equal(desc.body.missing.length, 0);
  assert.equal((await call(r.get('GET '+p), otroLider)).body.validado, false);
  assert.equal((await call(r.get('GET '+d), otroLider)).code, 403);
  await call(r.get('PATCH '+p), lider, { body: { version: ACUERDO_VERSION, validado: false } });
  assert.equal((await call(r.get('GET '+d), lider)).code, 403);
});
test('cliente antiguo no puede obtener datos aunque haya validación', async () => {
  const db = makeDb(), r = routes(db);
  db.values.set(lider.clubCode, true);
  for (const query of [{}, {version:'anterior'}, {version:[ACUERDO_VERSION]}]) {
    const desc = await call(r.get('GET '+d), lider, { query });
    assert.equal(desc.code, 409);
    assert.equal(desc.body.user, undefined);
  }
});
test('mutación rechaza payload de otro club, estado no booleano y versión anterior', async () => {
  const db = makeDb(), r = routes(db);
  for (const body of [null, {version:ACUERDO_VERSION, validado:'true'}, {version:ACUERDO_VERSION, validado:true, clubCode:'CLUB_B'}]) {
    assert.equal((await call(r.get('PATCH '+p), lider, {body})).code, 400);
  }
  assert.equal((await call(r.get('PATCH '+p), lider, {body:{version:'anterior',validado:true}})).code, 409);
  assert.equal(db.calls.length, 0);
});
test('roles incorrectos no ejecutan la RPC ni descargan', async () => {
  const db = makeDb(), r = routes(db);
  for (const role of ['administrador','voluntario']) {
    assert.equal((await call(r.get('PATCH '+p), {...lider,role}, {body:{version:ACUERDO_VERSION,validado:true}})).code,403);
    assert.equal((await call(r.get('GET '+d), {...lider,role})).code,403);
  }
  assert.equal(db.calls.length, 0);
});
test('error de la base de datos bloquea la descarga y no confirma estado', async () => {
  const db = makeDb(), r = routes(db);
  db.rpc = async () => ({error:{code:'PGRST202'}});
  assert.equal((await call(r.get('GET '+d), lider)).code,500);
  assert.equal((await call(r.get('GET '+p), lider)).code,503);
  assert.equal((await call(r.get('PATCH '+p), lider, {body:{version:ACUERDO_VERSION,validado:true}})).code,503);
});
test('respuesta errónea o versión diferente no habilita la descarga', async () => {
  for (const data of [null, {validado:true,version:'anterior',registradoAt:fecha}, {validado:'true',version:ACUERDO_VERSION,registradoAt:fecha}, {validado:true,version:ACUERDO_VERSION,registradoAt:null}]) {
    await assert.rejects(obtenerValidacionAcuerdo({rpc:async()=>({data})},lider));
  }
});
test('RPC error de autorización se refleja sin información interna', async () => {
  const db = makeDb(), r = routes(db);
  db.rpc = async () => ({error:{code:'42501',message:'dato interno'}});
  const result = await call(r.get('GET '+p),lider);
  assert.equal(result.code,403);
  assert.doesNotMatch(result.body.message,/dato interno/);
});
