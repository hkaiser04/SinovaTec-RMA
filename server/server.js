'use strict';
// Signaling- und Vermittlungsserver für die Fernwartung.
// Aufgaben: IDs vergeben, Verbindungsanfragen weiterleiten, WebRTC-Signaling,
// zeitlich begrenzte TURN-Zugangsdaten ausgeben (Relay-Fallback über coturn).
// Der Server sieht keine Bildschirm-, Datei- oder Chatdaten: die laufen P2P/TURN (DTLS-verschlüsselt).

const http = require('node:http');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { accept, reject } = require('./ws');

const list = (s) => String(s || '').split(',').map((x) => x.trim()).filter(Boolean);

function loadConfig(overrides = {}) {
  return {
    port: Number(process.env.PORT || 8080),
    host: process.env.HOST || '0.0.0.0',
    stun: list(process.env.STUN_URLS ?? 'stun:stun.l.google.com:19302'),
    turn: list(process.env.TURN_URLS ?? ''),
    turnSecret: process.env.TURN_SECRET || '',
    turnTtl: Number(process.env.TURN_TTL || 3600),
    trustProxy: process.env.TRUST_PROXY === '1',
    allowedOrigins: list(process.env.ALLOWED_ORIGINS ?? ''),
    maxConnsPerIp: Number(process.env.MAX_CONNS_PER_IP || 20),
    maxMessage: 64 * 1024,
    requestsPerMinute: 10,
    // Dauerhafte Geräte-IDs (für Dauerzugriff). Leer = nur im Arbeitsspeicher.
    deviceDb: process.env.DEVICE_DB ?? './data/devices.json',
    newIdsPerHour: Number(process.env.NEW_IDS_PER_HOUR || 20),
    ...overrides,
  };
}

const ID_RE = /^\d{9}$/;
const SECRET_RE = /^[A-Za-z0-9_-]{32,128}$/;
const FORWARD_TYPES = new Set(['connect.accept', 'connect.deny', 'signal', 'bye', 'auth.challenge', 'auth.response']);
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');
const safeEq = (a, b) => {
  const x = Buffer.from(a, 'hex');
  const y = Buffer.from(b, 'hex');
  return x.length === y.length && crypto.timingSafeEqual(x, y);
};

const cleanStr = (v, max) =>
  typeof v === 'string' ? v.replace(/[\u0000-\u001f\u007f]/g, '').slice(0, max) : '';

function createServer(overrides = {}) {
  const cfg = loadConfig(overrides);
  /** @type {Map<string, any>} */
  const peers = new Map();
  const ipCounts = new Map();
  const targetWindow = new Map(); // Ziel-ID -> Zeitstempel eingehender Anfragen

  // ---- Dauerhafte Geräte-IDs: id -> { h: sha256(Geheimnis), c: erstellt, l: zuletzt gesehen } ----
  // Das Geheimnis selbst wird nie gespeichert, nur sein Hash.
  const registry = new Map();
  const newIdLog = new Map(); // IP -> Zeitstempel neu angelegter Identitäten
  let saveTimer = null;

  (function loadRegistry() {
    if (!cfg.deviceDb) return;
    try {
      const raw = JSON.parse(fs.readFileSync(cfg.deviceDb, 'utf8'));
      const cutoff = Date.now() - 400 * 86400000;
      for (const [id, e] of Object.entries(raw)) {
        if (ID_RE.test(id) && e && typeof e.h === 'string' && (e.l || 0) > cutoff) registry.set(id, e);
      }
    } catch (e) {
      if (e.code === 'ENOENT') return;
      console.warn('[warn] Geräte-Datenbank nicht lesbar, sichere Kopie als .corrupt:', e.message);
      try { fs.renameSync(cfg.deviceDb, cfg.deviceDb + '.corrupt'); } catch { /* ignorieren */ }
    }
  })();

  function writeRegistry() {
    if (!cfg.deviceDb) return;
    try {
      fs.mkdirSync(path.dirname(cfg.deviceDb), { recursive: true });
      const tmp = cfg.deviceDb + '.tmp';
      fs.writeFileSync(tmp, JSON.stringify(Object.fromEntries(registry)), { mode: 0o600 });
      fs.renameSync(tmp, cfg.deviceDb);
    } catch (e) {
      console.warn('[warn] Geräte-Datenbank konnte nicht gespeichert werden:', e.message);
    }
  }

  function saveRegistry() {
    if (!cfg.deviceDb || saveTimer) return;
    saveTimer = setTimeout(() => { saveTimer = null; writeRegistry(); }, 500);
    saveTimer.unref();
  }

  function flushRegistry() {
    if (saveTimer) { clearTimeout(saveTimer); saveTimer = null; writeRegistry(); }
  }

  if (cfg.turn.length && !cfg.turnSecret) {
    console.warn('[warn] TURN_URLS gesetzt, aber TURN_SECRET fehlt: TURN wird nicht ausgegeben.');
  }
  if (!cfg.turn.length) {
    console.warn('[warn] Kein TURN konfiguriert: hinter strengen NATs/Firewalls schlägt P2P evtl. fehl.');
  }

  function iceServers(peerId) {
    const out = [];
    if (cfg.stun.length) out.push({ urls: cfg.stun });
    if (cfg.turn.length && cfg.turnSecret) {
      const username = `${Math.floor(Date.now() / 1000) + cfg.turnTtl}:${peerId}`;
      const credential = crypto.createHmac('sha1', cfg.turnSecret).update(username).digest('base64');
      out.push({ urls: cfg.turn, username, credential });
    }
    return out;
  }

  function newId() {
    for (let i = 0; i < 100; i++) {
      const id = String(crypto.randomInt(100000000, 1000000000));
      if (!peers.has(id) && !registry.has(id)) return id;
    }
    throw new Error('keine freie ID');
  }

  function clientIp(req) {
    if (cfg.trustProxy) {
      const xff = String(req.headers['x-forwarded-for'] || '').split(',')[0].trim();
      if (xff) return xff;
    }
    return req.socket.remoteAddress || 'unknown';
  }

  const windowCount = (arr, now, ms) => {
    while (arr.length && now - arr[0] > ms) arr.shift();
    return arr.length;
  };

  const sendJson = (peer, obj) => peer.conn.send(JSON.stringify(obj));
  const sendErr = (peer, code, to) => sendJson(peer, { t: 'error', code, ...(to ? { to } : {}) });

  function unlink(a, bId) {
    a.allowed.delete(bId);
    const b = peers.get(bId);
    if (b) b.allowed.delete(a.id);
  }

  function finishRegister(peer, id, persistent) {
    peer.id = id;
    peers.set(id, peer);
    clearTimeout(peer.registerTimer);
    sendJson(peer, { t: 'registered', id, persistent, iceServers: iceServers(id), ttl: cfg.turnTtl });
  }

  // register: anonym (zufällige ID pro Verbindung) oder dauerhaft (id + secret des Geräts).
  function handleRegister(peer, m, now) {
    if (m.persistent !== true) return finishRegister(peer, newId(), false);

    const secret = typeof m.secret === 'string' ? m.secret : '';
    if (!SECRET_RE.test(secret)) return sendErr(peer, 'bad-message');
    const hash = sha256(secret);

    if (m.id !== undefined && m.id !== null) {
      if (typeof m.id !== 'string' || !ID_RE.test(m.id)) return sendErr(peer, 'bad-message');
      const entry = registry.get(m.id);
      if (!entry) return sendErr(peer, 'unknown-id');
      if (!safeEq(entry.h, hash)) return sendErr(peer, 'bad-credentials');
      // Gültige Zugangsdaten: eine noch offene alte Verbindung (z. B. nach Netzwechsel) ablösen.
      const old = peers.get(m.id);
      if (old) old.conn.terminate();
      entry.l = now;
      saveRegistry();
      return finishRegister(peer, m.id, true);
    }

    const log = newIdLog.get(peer.ip) || [];
    newIdLog.set(peer.ip, log);
    if (windowCount(log, now, 3600000) >= cfg.newIdsPerHour) return sendErr(peer, 'rate-limited');
    log.push(now);
    const id = newId();
    registry.set(id, { h: hash, c: now, l: now });
    saveRegistry();
    return finishRegister(peer, id, true);
  }

  function onMessage(peer, text) {
    // Token-Bucket: 100 Nachrichten Burst, 50/s Nachfüllung
    const now = Date.now();
    peer.tokens = Math.min(100, peer.tokens + ((now - peer.lastRefill) / 1000) * 50);
    peer.lastRefill = now;
    if (peer.tokens < 1) return peer.conn.close(1008, 'rate limit');
    peer.tokens -= 1;

    let m;
    try { m = JSON.parse(text); } catch { return sendErr(peer, 'bad-message'); }
    if (!m || typeof m !== 'object' || typeof m.t !== 'string') return sendErr(peer, 'bad-message');

    if (!peer.id) {
      if (m.t !== 'register') return peer.conn.close(1008, 'register first');
      return handleRegister(peer, m, now);
    }

    if (m.t === 'ice') return sendJson(peer, { t: 'ice', iceServers: iceServers(peer.id), ttl: cfg.turnTtl });

    const isRequest = m.t === 'connect.request';
    if (!isRequest && !FORWARD_TYPES.has(m.t)) return sendErr(peer, 'bad-message');
    if (typeof m.to !== 'string' || !ID_RE.test(m.to) || m.to === peer.id) return sendErr(peer, 'bad-message');

    const target = peers.get(m.to);
    if (!target) {
      if (!isRequest) unlink(peer, m.to);
      return sendErr(peer, 'peer-not-found', m.to);
    }

    if (isRequest) {
      const own = peer.requests;
      const tw = targetWindow.get(target.id) || [];
      targetWindow.set(target.id, tw);
      if (windowCount(own, now, 60000) >= cfg.requestsPerMinute || windowCount(tw, now, 60000) >= cfg.requestsPerMinute) {
        return sendErr(peer, 'rate-limited', m.to);
      }
      own.push(now);
      tw.push(now);
      peer.allowed.add(target.id);
      target.allowed.add(peer.id);
      return sendJson(target, {
        t: 'connect.request',
        from: peer.id,
        name: cleanStr(m.name, 64),
        pin: cleanStr(m.pin, 16),
        mode: m.mode === 'unattended' ? 'unattended' : 'attended',
        pub: cleanStr(m.pub, 64),
      });
    }

    if (!peer.allowed.has(target.id)) return sendErr(peer, 'not-allowed', m.to);

    const out = { t: m.t, from: peer.id };
    if (m.t === 'connect.accept') {
      const c = m.caps && typeof m.caps === 'object' ? m.caps : {};
      out.caps = { view: true, control: c.control === true, files: c.files === true, chat: c.chat === true };
    } else if (m.t === 'connect.deny' || m.t === 'bye') {
      out.reason = cleanStr(m.reason, 100);
    } else if (m.t === 'signal') {
      if (!m.data || typeof m.data !== 'object') return sendErr(peer, 'bad-message');
      out.data = m.data;
    } else if (m.t === 'auth.challenge' || m.t === 'auth.response') {
      if (!m.data || typeof m.data !== 'object' || Array.isArray(m.data) || JSON.stringify(m.data).length > 4096) {
        return sendErr(peer, 'bad-message');
      }
      out.data = m.data;
    }
    sendJson(target, out);
    if (m.t === 'connect.deny' || m.t === 'bye') unlink(peer, target.id);
  }

  const server = http.createServer((req, res) => {
    if (req.url === '/healthz') {
      res.writeHead(200, { 'Content-Type': 'text/plain' });
      return res.end('ok');
    }
    res.writeHead(404);
    res.end();
  });

  server.on('upgrade', (req, socket, head) => {
    if (req.url !== '/ws') return reject(socket, 404, 'Not Found');
    // Browser senden einen Origin-Header; native Apps nicht. Fremde Webseiten sperren wir aus.
    const origin = req.headers.origin;
    if (origin && !cfg.allowedOrigins.includes(origin)) return reject(socket, 403, 'Forbidden');

    const ip = clientIp(req);
    const count = ipCounts.get(ip) || 0;
    if (count >= cfg.maxConnsPerIp) return reject(socket, 429, 'Too Many Requests');

    const conn = accept(req, socket, head, { maxPayload: cfg.maxMessage });
    if (!conn) return;
    ipCounts.set(ip, count + 1);

    const peer = {
      conn, ip, id: null, allowed: new Set(), requests: [],
      tokens: 100, lastRefill: Date.now(),
      registerTimer: setTimeout(() => conn.close(1008, 'register timeout'), 10000),
    };
    conn.on('message', (text) => onMessage(peer, text));
    conn.on('close', () => {
      clearTimeout(peer.registerTimer);
      ipCounts.set(ip, Math.max(0, (ipCounts.get(ip) || 1) - 1));
      if (peer.id) {
        for (const otherId of peer.allowed) {
          const other = peers.get(otherId);
          if (other) {
            other.allowed.delete(peer.id);
            sendJson(other, { t: 'peer.gone', from: peer.id });
          }
        }
        peers.delete(peer.id);
        targetWindow.delete(peer.id);
      }
    });
  });

  // Keepalive: tote Verbindungen nach zwei verpassten Pings beenden
  const keepalive = setInterval(() => {
    for (const peer of peers.values()) {
      if (!peer.conn.alive) { peer.conn.terminate(); continue; }
      peer.conn.alive = false;
      peer.conn.ping();
    }
  }, 25000);
  keepalive.unref();

  return {
    server, peers, registry, cfg,
    stop: () => {
      clearInterval(keepalive);
      flushRegistry();
      server.close();
      for (const p of peers.values()) p.conn.terminate();
    },
  };
}

module.exports = { createServer, loadConfig };

if (require.main === module) {
  const { server, cfg } = createServer();
  server.listen(cfg.port, cfg.host, () => {
    console.log(`Fernwartung-Server läuft auf ${cfg.host}:${cfg.port} (WebSocket-Pfad /ws, TLS bitte per Reverse-Proxy)`);
  });
}
