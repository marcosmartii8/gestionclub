import test from 'node:test';
import assert from 'node:assert/strict';
import { esEndpointPushPermitido, enviarPushSeguro, listarVoluntariosPushPendientes } from './push-seguro.js';

test('admite servicios Push habituales, no direcciones arbitrarias', () => {
    for (const url of [
        'https://fcm.googleapis.com/fcm/send/test',
        'https://android.googleapis.com/gcm/send/test',
        'https://updates.push.services.mozilla.com/wpush/v2/test',
        'https://web.push.apple.com/test',
        'https://db5.notify.windows.com/test?token=x'
    ]) assert.equal(esEndpointPushPermitido(url), true);
    for (const url of [
        null, 'http://fcm.googleapis.com/test', 'https://example.invalid/test',
        'https://127.0.0.1/test', 'https://fcm.googleapis.com.example.invalid/test',
        'https://fcm.googleapis.com@other.invalid/test',
        'https://fcm.googleapis.com:444/test',
        'https://fcm.googleapis.com/test#fragmento',
        'https://fcm.googleapis.com/test\\otro',
        'https://fcm.googleapis.com/test\n'
    ]) assert.equal(esEndpointPushPermitido(url), false);
});

test('valida de nuevo antes de enviar y limita caducidad y tiempo', async () => {
    const calls = [];
    const fake = { sendNotification: async (...args) => { calls.push(args); return true; } };
    await assert.rejects(enviarPushSeguro(fake, {endpoint:'https://example.invalid/test'}, '{}'));
    assert.equal(calls.length, 0);
    await enviarPushSeguro(fake, {endpoint:'https://fcm.googleapis.com/fcm/send/test'}, '{}');
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0][2], {TTL:43200, timeout:10000});
});

test('lee todas las páginas incluso si el servidor limita la primera', async () => {
    const pages = [[{username:'a',club_code:'A'}],[{username:'b',club_code:'B'}],[]];
    const calls = [];
    const fake = {rpc:async (name,args)=>{calls.push({name,...args});return {data:pages.shift()};}};
    const users = await listarVoluntariosPushPendientes(fake,2026,11);
    assert.deepEqual(users.map(u=>u.username),['a','b']);
    assert.deepEqual(calls.map(c=>c.p_after_username),[null,'a','b']);
    assert.ok(calls.every(c=>c.name === 'listar_voluntarios_push_pendientes' && c.p_year === 2026 && c.p_month === 11));
});

test('rechaza páginas repetidas, datos incoherentes y errores de base de datos', async () => {
    await assert.rejects(listarVoluntariosPushPendientes({rpc:async()=>({data:[{username:'a',club_code:'A'}]})},2026,11));
    await assert.rejects(listarVoluntariosPushPendientes({rpc:async()=>({data:[{username:'a',club_code:'SUPERADMIN'}]})},2026,11));
    await assert.rejects(listarVoluntariosPushPendientes({rpc:async()=>({error:new Error('fallo')})},2026,11));
    await assert.rejects(listarVoluntariosPushPendientes({rpc:async()=>({data:[]})},2026,12));
});
