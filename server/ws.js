'use strict';
// Minimaler WebSocket-Server (RFC 6455), ohne Abhängigkeiten.
// Unterstützt: Text-Frames, Fragmentierung, Ping/Pong, Close. Binär wird abgelehnt.

const crypto = require('node:crypto');
const { EventEmitter } = require('node:events');

const GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

class WsConnection extends EventEmitter {
  constructor(socket, { maxPayload = 64 * 1024 } = {}) {
    super();
    this.socket = socket;
    this.maxPayload = maxPayload;
    this.buf = Buffer.alloc(0);
    this.fragments = [];
    this.fragOpcode = 0;
    this.fragSize = 0;
    this.closing = false;
    this.closed = false;
    this.alive = true;
    socket.setNoDelay(true);
    socket.on('data', (d) => this._onData(d));
    socket.on('close', () => this._finish());
    socket.on('error', () => this._finish());
  }

  _onData(chunk) {
    if (this.closing || this.closed) return;
    this.buf = this.buf.length ? Buffer.concat([this.buf, chunk]) : chunk;
    while (this.buf.length >= 2 && !this.closing) {
      const b0 = this.buf[0];
      const b1 = this.buf[1];
      const fin = (b0 & 0x80) !== 0;
      const rsv = b0 & 0x70;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;
      let off = 2;
      if (rsv !== 0 || !masked) return this.close(1002, 'protocol error');
      if (len === 126) {
        if (this.buf.length < 4) return;
        len = this.buf.readUInt16BE(2);
        off = 4;
      } else if (len === 127) {
        if (this.buf.length < 10) return;
        const hi = this.buf.readUInt32BE(2);
        const lo = this.buf.readUInt32BE(6);
        if (hi !== 0) return this.close(1009, 'message too big');
        len = lo;
        off = 10;
      }
      if (len > this.maxPayload) return this.close(1009, 'message too big');
      if (this.buf.length < off + 4 + len) return;
      const mask = this.buf.subarray(off, off + 4);
      const payload = Buffer.from(this.buf.subarray(off + 4, off + 4 + len));
      for (let i = 0; i < len; i++) payload[i] ^= mask[i & 3];
      this.buf = this.buf.subarray(off + 4 + len);
      this._frame(fin, opcode, payload);
    }
  }

  _frame(fin, opcode, payload) {
    if (opcode >= 0x8) {
      if (!fin || payload.length > 125) return this.close(1002, 'bad control frame');
      if (opcode === 0x9) return this._write(0xa, payload);
      if (opcode === 0xa) { this.alive = true; return; }
      if (opcode === 0x8) {
        const code = payload.length >= 2 ? payload.readUInt16BE(0) : 1000;
        this.close(code === 1005 ? 1000 : code);
        return;
      }
      return this.close(1002, 'unknown opcode');
    }
    if (opcode === 0x1 || opcode === 0x2) {
      if (this.fragments.length) return this.close(1002, 'protocol error');
      this.fragOpcode = opcode;
    } else if (opcode === 0x0) {
      if (!this.fragments.length) return this.close(1002, 'protocol error');
    } else {
      return this.close(1002, 'unknown opcode');
    }
    this.fragments.push(payload);
    this.fragSize += payload.length;
    if (this.fragSize > this.maxPayload) return this.close(1009, 'message too big');
    if (!fin) return;
    const data = Buffer.concat(this.fragments);
    const op = this.fragOpcode;
    this.fragments = [];
    this.fragSize = 0;
    if (op === 0x2) return this.close(1003, 'binary not supported');
    this.emit('message', data.toString('utf8'));
  }

  _write(opcode, payload) {
    if (this.closed || this.socket.destroyed) return;
    const len = payload.length;
    let header;
    if (len < 126) {
      header = Buffer.from([0x80 | opcode, len]);
    } else if (len < 65536) {
      header = Buffer.alloc(4);
      header[0] = 0x80 | opcode;
      header[1] = 126;
      header.writeUInt16BE(len, 2);
    } else {
      header = Buffer.alloc(10);
      header[0] = 0x80 | opcode;
      header[1] = 127;
      header.writeBigUInt64BE(BigInt(len), 2);
    }
    this.socket.write(Buffer.concat([header, payload]));
  }

  send(text) {
    this._write(0x1, Buffer.from(String(text), 'utf8'));
  }

  ping() {
    this._write(0x9, Buffer.alloc(0));
  }

  close(code = 1000, reason = '') {
    if (this.closing || this.closed) return;
    this.closing = true;
    const r = Buffer.from(String(reason).slice(0, 100), 'utf8');
    const p = Buffer.alloc(2 + r.length);
    p.writeUInt16BE(code, 0);
    r.copy(p, 2);
    this._write(0x8, p);
    this.socket.end();
    setTimeout(() => this.socket.destroy(), 1000).unref();
  }

  terminate() {
    this.closing = true;
    this.socket.destroy();
    this._finish();
  }

  _finish() {
    if (this.closed) return;
    this.closed = true;
    this.emit('close');
  }
}

function reject(socket, status, text) {
  socket.write(`HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
  socket.destroy();
}

// Führt den WebSocket-Handshake durch. Gibt WsConnection oder null zurück.
function accept(req, socket, head, opts = {}) {
  const key = req.headers['sec-websocket-key'];
  const upgrade = String(req.headers.upgrade || '').toLowerCase();
  if (upgrade !== 'websocket' || !key || req.headers['sec-websocket-version'] !== '13') {
    reject(socket, 400, 'Bad Request');
    return null;
  }
  const acceptKey = crypto.createHash('sha1').update(key + GUID).digest('base64');
  socket.write(
    'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      `Sec-WebSocket-Accept: ${acceptKey}\r\n\r\n`
  );
  const conn = new WsConnection(socket, opts);
  if (head && head.length) conn._onData(head);
  return conn;
}

module.exports = { accept, reject, WsConnection };
