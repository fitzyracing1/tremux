'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const WebSocket = require('ws');
const { createRelay } = require('../server.js');
const { connectController, stripAnsi } = require('../tremux-remote.js');
const { startFakePhone, randomCode } = require('../fake-phone.js');

const TOKEN = 'test-token-0123456789abcdef';

async function withRelay(fn) {
  const relay = createRelay({ token: TOKEN });
  await new Promise((r) => relay.server.listen(0, '127.0.0.1', r));
  const { port } = relay.server.address();
  try {
    await fn({ http: `http://127.0.0.1:${port}`, ws: `ws://127.0.0.1:${port}`, relay });
  } finally {
    await relay.close();
  }
}

const opened = (ws) => new Promise((res, rej) => { ws.once('open', res); ws.once('error', rej); });
const nextMessage = (ws) => new Promise((res) => ws.once('message', (d) => res(JSON.parse(d.toString()))));
const statusOf = (url, headers) => new Promise((res) => {
  const ws = new WebSocket(url, { headers });
  ws.on('unexpected-response', (_q, r) => res(r.statusCode));
  ws.on('open', () => { ws.close(); res(101); });
  ws.on('error', () => {});
});

test('requires a token', () => {
  assert.throws(() => createRelay({ token: '' }), /RELAY_TOKEN/);
});

test('healthz reports ok', async () => {
  await withRelay(async ({ http }) => {
    const res = await fetch(`${http}/healthz`);
    assert.equal(res.status, 200);
    const body = await res.json();
    assert.equal(body.ok, true);
    assert.equal(body.service, 'tremux-relay');
  });
});

test('controller needs the right token; phone needs a valid code', async () => {
  await withRelay(async ({ ws }) => {
    const code = randomCode();
    assert.equal(await statusOf(`${ws}/controller?code=${code}`), 401);
    assert.equal(await statusOf(`${ws}/controller?code=${code}`, { authorization: 'Bearer wrong-token-xxxxxxxx' }), 401);
    assert.equal(await statusOf(`${ws}/controller?code=${code}`, { authorization: `Bearer ${TOKEN}` }), 101);
    assert.equal(await statusOf(`${ws}/phone?code=nope`), 400);
    assert.equal(await statusOf(`${ws}/elsewhere?code=${code}`), 404);
  });
});

test('pairs phone and controller and forwards both ways', async () => {
  await withRelay(async ({ ws }) => {
    const code = randomCode();
    const phone = startFakePhone({ relay: ws, code });
    await opened(phone);
    const ctl = await connectController({ relay: ws, code, token: TOKEN });
    assert.equal(ctl.hello.app, 'Tremux (fake phone)');
    const r = await ctl.exec('echo hello relay');
    assert.equal(r.type, 'result');
    assert.equal(r.output, 'hello relay\n');
    assert.equal(r.status, 0);
    const bad = await ctl.exec('nosuchcmd');
    assert.equal(bad.status, 127);
    ctl.close();
    phone.close();
  });
});

test('controller is told when no phone is connected', async () => {
  await withRelay(async ({ ws }) => {
    const code = randomCode();
    const c = new WebSocket(`${ws}/controller?code=${code}`, { headers: { authorization: `Bearer ${TOKEN}` } });
    assert.deepEqual(await nextMessage(c), { type: 'waiting', peer: 'phone' });
    c.send(JSON.stringify({ type: 'exec', id: 'x1', command: 'ls' }));
    assert.deepEqual(await nextMessage(c), { type: 'error', id: 'x1', message: 'phone not connected' });
    c.close();
  });
});

test('a second phone cannot steal a live code; peers hear peer_left', async () => {
  await withRelay(async ({ ws }) => {
    const code = randomCode();
    const p1 = new WebSocket(`${ws}/phone?code=${code}`);
    assert.equal((await nextMessage(p1)).type, 'waiting');
    const p2 = new WebSocket(`${ws}/phone?code=${code}`);
    assert.deepEqual(await nextMessage(p2), { type: 'error', message: 'code already in use' });
    const c = new WebSocket(`${ws}/controller?code=${code}`, { headers: { authorization: `Bearer ${TOKEN}` } });
    const [pm, cm] = await Promise.all([nextMessage(p1), nextMessage(c)]);
    assert.deepEqual(pm, { type: 'paired', peer: 'controller' });
    assert.deepEqual(cm, { type: 'paired', peer: 'phone' });
    p1.close();
    assert.deepEqual(await nextMessage(c), { type: 'peer_left', peer: 'phone' });
    c.close();
  });
});

test('stripAnsi removes colors', () => {
  assert.equal(stripAnsi('\x1b[1;34mdir\x1b[0m'), 'dir');
});
