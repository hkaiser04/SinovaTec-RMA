'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const crypto = require('node:crypto');
const net = require('node:net');
const { createServer } = require('./server');

async function start(overrides = {}) {
  const s = createServer({
    port: 0, host: '127.0.0.1', deviceDb: '',
    turn: ['turn:turn.example.org:3478'], turnSecret: 'geheim', turnTtl: 600,
    ...overrides,
  });
  await new Promise((r) => s.server.listen(0, '127.0.0.1', r));
  s.port = s.server.address().port;
  return s;
}

function client(port) {
  const ws = new WebSocket(`ws://127.0.0.1:${port}/ws`);
  const queue = [];
  const waiters = [];
  const c = { ws, closed: null };
  ws.addEventListener('message', (e) => {
    const m = JSON.parse(e.data);
    const i = waiters.findIndex((w) => w.pred(m));
    if (i >= 0) waiters.splice(i, 1)[0].resolve(m); else queue.push(m);
  });
  ws.addEventListener('close', (e) => { c.closed = e.code; });
  c.open = () => new Promise((res, rej) => {
    if (ws.readyState === 1) return res();
    ws.addEventListener('open', res);
    ws.addEventListener('error', () => rej(new Error('ws error')));
  });
  c.send = (o) => ws.send(JSON.stringify(o));
  c.wait = (pred, ms = 2000) => {
    const i = queue.findIndex(pred);
    if (i >= 0) return Promise.resolve(queue.splice(i, 1)[0]);
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => reject(new Error('Timeout')), ms);
      waiters.push({ pred, resolve: (m) => { clearTimeout(t); resolve(m); } });
    });
  };
  c.type = (t) => c.wait((m) => m.t === t);
  c.register = async () => { await c.open(); c.send({ t: 'register' }); return c.type('registered'); };
  return c;
}

test('Registrierung liefert 9-stellige ID und gültige TURN-Zugangsdaten', async () => {
  const s = await start();
  const a = client(s.port);
  const reg = await a.register();
  assert.match(reg.id, /^\d{9}$/);
  const turn = reg.iceServers.find((x) => x.username);
  assert.ok(turn);
  const [exp, id] = turn.username.split(':');
  assert.equal(id, reg.id);
  assert.ok(Number(exp) > Date.now() / 1000);
  const expected = crypto.createHmac('sha1', 'geheim').update(turn.username).digest('base64');
  assert.equal(turn.credential, expected);
  a.ws.close(); s.stop();
});

test('Verbindungsablauf: request -> accept -> signal -> bye', async () => {
  const s = await start();
  const host = client(s.port); const viewer = client(s.port);
  const h = await host.register(); const v = await viewer.register();

  // Fälschungsversuch: "from" im Request wird ignoriert, Steuerzeichen werden entfernt
  viewer.send({ t: 'connect.request', to: h.id, name: 'Tech\u0000nik', pin: '123456', from: '999999999' });
  const req = await host.type('connect.request');
  assert.equal(req.from, v.id);
  assert.equal(req.name, 'Technik');
  assert.equal(req.pin, '123456');

  host.send({ t: 'connect.accept', to: v.id, caps: { control: true, files: false, chat: true, evil: 1 } });
  const acc = await viewer.type('connect.accept');
  assert.deepEqual(acc.caps, { view: true, control: true, files: false, chat: true });
  assert.equal(acc.from, h.id);

  host.send({ t: 'signal', to: v.id, data: { sdp: 'x', type: 'offer' } });
  const sig = await viewer.type('signal');
  assert.deepEqual(sig.data, { sdp: 'x', type: 'offer' });

  viewer.send({ t: 'bye', to: h.id, reason: 'fertig' });
  const bye = await host.type('bye');
  assert.equal(bye.reason, 'fertig');

  // Nach bye ist die Verbindung nicht mehr erlaubt
  host.send({ t: 'signal', to: v.id, data: { a: 1 } });
  const err = await host.type('error');
  assert.equal(err.code, 'not-allowed');
  host.ws.close(); viewer.ws.close(); s.stop();
});

test('Signal ohne vorherige Anfrage wird abgelehnt', async () => {
  const s = await start();
  const a = client(s.port); const b = client(s.port);
  await a.register(); const rb = await b.register();
  a.send({ t: 'signal', to: rb.id, data: { x: 1 } });
  assert.equal((await a.type('error')).code, 'not-allowed');
  a.ws.close(); b.ws.close(); s.stop();
});

test('Unbekannte Ziel-ID', async () => {
  const s = await start();
  const a = client(s.port); await a.register();
  a.send({ t: 'connect.request', to: '111111111', name: 'x', pin: '1' });
  assert.equal((await a.type('error')).code, 'peer-not-found');
  a.ws.close(); s.stop();
});

test('Rate-Limit für Verbindungsanfragen', async () => {
  const s = await start();
  const a = client(s.port); const b = client(s.port);
  await a.register(); const rb = await b.register();
  for (let i = 0; i < 10; i++) a.send({ t: 'connect.request', to: rb.id, name: 'x', pin: '1' });
  a.send({ t: 'connect.request', to: rb.id, name: 'x', pin: '1' });
  assert.equal((await a.type('error')).code, 'rate-limited');
  a.ws.close(); b.ws.close(); s.stop();
});

test('Zu große Nachricht beendet die Verbindung (1009)', async () => {
  const s = await start();
  const a = client(s.port); await a.register();
  a.ws.send(JSON.stringify({ t: 'signal', pad: 'x'.repeat(70000) }));
  await new Promise((r) => setTimeout(r, 300));
  assert.equal(a.closed, 1009);
  s.stop();
});

test('Erste Nachricht muss register sein', async () => {
  const s = await start();
  const a = client(s.port); await a.open();
  a.send({ t: 'ice' });
  await new Promise((r) => setTimeout(r, 300));
  assert.equal(a.closed, 1008);
  s.stop();
});

test('peer.gone beim Trennen', async () => {
  const s = await start();
  const a = client(s.port); const b = client(s.port);
  const ra = await a.register(); const rb = await b.register();
  a.send({ t: 'connect.request', to: rb.id, name: 'a', pin: '1' });
  await b.type('connect.request');
  a.ws.close();
  const gone = await b.type('peer.gone');
  assert.equal(gone.from, ra.id);
  b.ws.close(); s.stop();
});

test('Browser-Origin wird abgelehnt, healthz antwortet', async () => {
  const s = await start();
  const status = await new Promise((resolve, reject) => {
    const req = http.request({
      port: s.port, host: '127.0.0.1', path: '/ws',
      headers: { Connection: 'Upgrade', Upgrade: 'websocket', 'Sec-WebSocket-Version': '13',
        'Sec-WebSocket-Key': crypto.randomBytes(16).toString('base64'), Origin: 'https://evil.example' },
    });
    req.on('response', (r) => resolve(r.statusCode));
    req.on('upgrade', () => resolve(101));
    req.on('error', reject);
    req.end();
  });
  assert.equal(status, 403);
  const hz = await fetch(`http://127.0.0.1:${s.port}/healthz`);
  assert.equal(await hz.text(), 'ok');
  s.stop();
});

test('Ungültiger (unmaskierter) Frame wird mit 1002 beendet', async () => {
  const s = await start();
  const sock = net.connect(s.port, '127.0.0.1');
  await new Promise((r) => sock.on('connect', r));
  const key = crypto.randomBytes(16).toString('base64');
  sock.write(`GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`);
  await new Promise((r) => sock.once('data', r));
  const got = new Promise((r) => sock.once('data', r));
  sock.write(Buffer.from([0x81, 0x02, 0x68, 0x69])); // unmaskiert
  const frame = await got;
  assert.equal(frame[0], 0x88);
  assert.equal(frame.readUInt16BE(2), 1002);
  sock.destroy(); s.stop();
});

// ---------------- Dauerzugriff: dauerhafte IDs und Auth-Nachrichten ----------------

const SECRET = 'A'.repeat(43);

test('Dauerhafte ID: neu anlegen, mit denselben Zugangsdaten wieder anmelden', async () => {
  const s = await start();
  const a = client(s.port);
  await a.open();
  a.send({ t: 'register', persistent: true, secret: SECRET });
  const first = await a.type('registered');
  assert.equal(first.persistent, true);
  assert.match(first.id, /^\d{9}$/);
  a.ws.close();
  await new Promise((r) => setTimeout(r, 100));

  const b = client(s.port);
  await b.open();
  b.send({ t: 'register', persistent: true, secret: SECRET, id: first.id });
  const again = await b.type('registered');
  assert.equal(again.id, first.id);
  // Das Geheimnis selbst wird nicht gespeichert, nur sein Hash
  const entry = s.registry.get(first.id);
  assert.equal(entry.h, crypto.createHash('sha256').update(SECRET).digest('hex'));
  assert.ok(!JSON.stringify([...s.registry.values()]).includes(SECRET));
  b.ws.close(); s.stop();
});

test('Dauerhafte ID: falsches Geheimnis und unbekannte ID werden abgelehnt', async () => {
  const s = await start();
  const a = client(s.port); await a.open();
  a.send({ t: 'register', persistent: true, secret: SECRET });
  const reg = await a.type('registered');

  const b = client(s.port); await b.open();
  b.send({ t: 'register', persistent: true, secret: 'B'.repeat(43), id: reg.id });
  assert.equal((await b.type('error')).code, 'bad-credentials');

  b.send({ t: 'register', persistent: true, secret: SECRET, id: '123456789' });
  assert.equal((await b.type('error')).code, 'unknown-id');

  b.send({ t: 'register', persistent: true, secret: 'kurz' });
  assert.equal((await b.type('error')).code, 'bad-message');
  a.ws.close(); b.ws.close(); s.stop();
});

test('Dauerhafte ID: gültige Zugangsdaten lösen alte Verbindung ab', async () => {
  const s = await start();
  const a = client(s.port); await a.open();
  a.send({ t: 'register', persistent: true, secret: SECRET });
  const reg = await a.type('registered');

  const b = client(s.port); await b.open();
  b.send({ t: 'register', persistent: true, secret: SECRET, id: reg.id });
  await b.type('registered');
  await new Promise((r) => setTimeout(r, 100));
  assert.notEqual(a.closed, null);
  assert.equal(s.peers.get(reg.id).conn.socket.destroyed, false);
  b.ws.close(); s.stop();
});

test('Dauerhafte IDs überleben einen Neustart des Servers', async () => {
  const os = require('node:os'); const fs = require('node:fs'); const path = require('node:path');
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'fw-')), 'devices.json');
  const s1 = await start({ deviceDb: file });
  const a = client(s1.port); await a.open();
  a.send({ t: 'register', persistent: true, secret: SECRET });
  const reg = await a.type('registered');
  a.ws.close(); s1.stop();
  assert.ok(fs.existsSync(file));

  const s2 = await start({ deviceDb: file });
  const b = client(s2.port); await b.open();
  b.send({ t: 'register', persistent: true, secret: SECRET, id: reg.id });
  assert.equal((await b.type('registered')).id, reg.id);
  b.ws.close(); s2.stop();
});

test('Neue dauerhafte Identitäten sind pro IP begrenzt', async () => {
  const s = await start({ newIdsPerHour: 2 });
  const a = client(s.port); await a.open();
  for (let i = 0; i < 2; i++) {
    a.send({ t: 'register', persistent: true, secret: String(i).repeat(43) });
    // Erste Registrierung belegt die Verbindung; weitere müssen über neue Verbindungen laufen
    break;
  }
  await a.type('registered');
  const b = client(s.port); await b.open();
  b.send({ t: 'register', persistent: true, secret: 'C'.repeat(43) });
  await b.type('registered');
  const c = client(s.port); await c.open();
  c.send({ t: 'register', persistent: true, secret: 'D'.repeat(43) });
  assert.equal((await c.type('error')).code, 'rate-limited');
  a.ws.close(); b.ws.close(); c.ws.close(); s.stop();
});

test('Dauerzugriff: mode/pub und auth-Nachrichten werden weitergeleitet', async () => {
  const s = await start();
  const host = client(s.port); const viewer = client(s.port);
  const h = await host.register(); const v = await viewer.register();

  viewer.send({ t: 'connect.request', to: h.id, name: 'T', mode: 'unattended', pub: 'PUBKEY' });
  const req = await host.type('connect.request');
  assert.equal(req.mode, 'unattended');
  assert.equal(req.pub, 'PUBKEY');
  assert.equal(req.pin, '');

  host.send({ t: 'auth.challenge', to: v.id, data: { nonce: 'n1', methods: ['password'] } });
  const ch = await viewer.type('auth.challenge');
  assert.equal(ch.from, h.id);
  assert.deepEqual(ch.data, { nonce: 'n1', methods: ['password'] });

  viewer.send({ t: 'auth.response', to: h.id, data: { method: 'password', proof: 'x' } });
  assert.equal((await host.type('auth.response')).data.method, 'password');

  // Zu große Auth-Nachricht wird abgelehnt
  viewer.send({ t: 'auth.response', to: h.id, data: { proof: 'x'.repeat(5000) } });
  assert.equal((await viewer.type('error')).code, 'bad-message');

  // Ohne vorherige Anfrage keine Auth-Nachrichten
  const other = client(s.port); await other.register();
  other.send({ t: 'auth.response', to: h.id, data: { a: 1 } });
  assert.equal((await other.type('error')).code, 'not-allowed');
  host.ws.close(); viewer.ws.close(); other.ws.close(); s.stop();
});
