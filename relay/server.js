#!/usr/bin/env node
// Tremux relay: pairs one phone and one controller by session code and
// forwards WebSocket text frames between them.
//
//   phone:       wss://HOST/phone?code=ABCD-EFGH            (no secret; the code is random)
//   controller:  wss://HOST/controller?code=ABCD-EFGH        Authorization: Bearer <RELAY_TOKEN>
//   health:      GET /healthz  ->  {"ok":true,...}
//
// The relay never runs commands and never inspects payloads beyond size; it
// only adds its own {"type":"paired"|"peer_left"|"error"} system messages.
'use strict';

const http = require('node:http');
const crypto = require('node:crypto');
const { WebSocketServer } = require('ws');

const CODE_RE = /^[A-Z0-9]{4}-[A-Z0-9]{4}$/;
const MAX_MESSAGE = 1024 * 1024; // 1 MiB per frame

function safeEqual(a, b) {
  const ha = crypto.createHash('sha256').update(String(a)).digest();
  const hb = crypto.createHash('sha256').update(String(b)).digest();
  return crypto.timingSafeEqual(ha, hb);
}

function tokenFrom(req, url) {
  const auth = req.headers['authorization'] || '';
  const m = /^Bearer\s+(.+)$/i.exec(auth);
  if (m) return m[1].trim();
  return req.headers['x-relay-token'] || null;
}

function send(ws, obj) {
  if (ws && ws.readyState === ws.OPEN) ws.send(JSON.stringify(obj));
}

function createRelay({ token, log = () => {} } = {}) {
  if (!token || token.length < 16) throw new Error('RELAY_TOKEN must be set (at least 16 characters)');
  const sessions = new Map(); // code -> { phone, controller }
  const startedAt = Date.now();

  const server = http.createServer((req, res) => {
    const url = new URL(req.url, 'http://relay');
    if (url.pathname === '/healthz') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({
        ok: true,
        service: 'tremux-relay',
        uptimeSeconds: Math.round((Date.now() - startedAt) / 1000),
        sessions: sessions.size,
      }));
      return;
    }
    if (url.pathname === '/') {
      res.writeHead(200, { 'content-type': 'text/plain' });
      res.end('tremux-relay: see https://github.com/fitzyracing1/tremux/tree/main/relay\n');
      return;
    }
    res.writeHead(404, { 'content-type': 'text/plain' });
    res.end('not found\n');
  });

  const wss = new WebSocketServer({ noServer: true, maxPayload: MAX_MESSAGE });

  server.on('upgrade', (req, socket, head) => {
    const url = new URL(req.url, 'http://relay');
    const role = url.pathname === '/phone' ? 'phone' : url.pathname === '/controller' ? 'controller' : null;
    const code = (url.searchParams.get('code') || '').toUpperCase();
    const reject = (status, text) => {
      socket.write(`HTTP/1.1 ${status} ${text}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
      socket.destroy();
    };
    if (!role) return reject(404, 'Not Found');
    if (!CODE_RE.test(code)) return reject(400, 'Bad Request');
    if (role === 'controller') {
      const given = tokenFrom(req, url);
      if (!given || !safeEqual(given, token)) {
        log(`rejected controller for ${code}: bad token`);
        return reject(401, 'Unauthorized');
      }
    }
    wss.handleUpgrade(req, socket, head, (ws) => attach(ws, role, code));
  });

  function attach(ws, role, code) {
    let session = sessions.get(code);
    if (!session) { session = { phone: null, controller: null }; sessions.set(code, session); }
    const other = role === 'phone' ? 'controller' : 'phone';

    if (role === 'phone' && session.phone) {
      // A code belongs to one phone. A reconnecting phone replaces a dead one.
      if (session.phone.readyState === session.phone.OPEN && session.phone.isAlive !== false) {
        send(ws, { type: 'error', message: 'code already in use' });
        ws.close(4409, 'code in use');
        return;
      }
      session.phone.terminate();
    }
    if (role === 'controller' && session.controller) {
      send(session.controller, { type: 'error', message: 'replaced by a newer controller' });
      session.controller.close(4000, 'replaced');
    }
    session[role] = ws;
    ws.isAlive = true;
    log(`${role} joined ${code}`);

    if (session[other]) {
      send(ws, { type: 'paired', peer: other });
      send(session[other], { type: 'paired', peer: role });
    } else {
      send(ws, { type: 'waiting', peer: other });
    }

    ws.on('pong', () => { ws.isAlive = true; });
    ws.on('message', (data, isBinary) => {
      if (isBinary) return;
      const peer = session[other];
      if (peer && peer.readyState === peer.OPEN) {
        peer.send(data.toString());
      } else if (role === 'controller') {
        // Tell the controller its command went nowhere instead of hanging.
        let id = null;
        try { id = JSON.parse(data.toString()).id ?? null; } catch (_) {}
        send(ws, { type: 'error', id, message: 'phone not connected' });
      }
    });
    ws.on('close', () => {
      if (session[role] !== ws) return;
      session[role] = null;
      log(`${role} left ${code}`);
      send(session[other], { type: 'peer_left', peer: role });
      if (!session.phone && !session.controller) sessions.delete(code);
    });
    ws.on('error', () => {});
  }

  // Keepalive: drop sockets that stop answering pings (phones that went to sleep).
  const interval = setInterval(() => {
    for (const ws of wss.clients) {
      if (ws.isAlive === false) { ws.terminate(); continue; }
      ws.isAlive = false;
      try { ws.ping(); } catch (_) {}
    }
  }, 25000);
  server.on('close', () => clearInterval(interval));

  return { server, wss, sessions, close: () => new Promise((r) => { for (const c of wss.clients) c.terminate(); server.close(() => r()); }) };
}

module.exports = { createRelay, CODE_RE };

if (require.main === module) {
  const relay = createRelay({
    token: process.env.RELAY_TOKEN,
    log: (m) => console.log(new Date().toISOString(), m),
  });
  const port = Number(process.env.PORT || 8080);
  relay.server.listen(port, () => console.log(`tremux-relay listening on :${port}`));
}
