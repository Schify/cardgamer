'use strict';
// CardGamer signaling bridge.
//
// Forwards the WebRTC handshake (offer / answer / ICE candidates) between a room's host and its players.
// It carries NO game data: once two peers are connected they talk directly. It never executes anything it receives,
// keeps rooms in memory only, and validates and rebuilds every message instead of passing client data through.
//
// Protocol (JSON text frames), matching autoload/RTCManager.gd:
//   host   -> {type:"create_room"}                       <- {type:"room_created", room}
//   player -> {type:"join_room", room}                   <- {type:"room_joined", client_id}   (host gets {type:"peer_join", client_id})
//   host   -> {type:"signal", target:<client_id>, payload}      player gets {type:"signal", from:"host", payload}
//   player -> {type:"signal", target:1, payload}                host gets   {type:"signal", from:<client_id>, payload}
//   payload = {type:"offer"|"answer", sdp:string, candidates:[{media,index,name}]}
//   host gets {type:"peer_left", client_id}; anybody may get {type:"error", message}.
//
// Configuration (environment): PORT=8080 HOST=127.0.0.1 ALLOWED_ORIGINS=https://yourgame.example,... (empty = any)
//   TRUST_PROXY=1 (read the client IP from the last X-Forwarded-For entry; only behind your own reverse proxy)

const http = require('http');
const crypto = require('crypto');
const { WebSocketServer } = require('ws');

const DEFAULTS = {
  port: 8080,
  host: '127.0.0.1',
  allowedOrigins: [],
  trustProxy: false,
  maxMessageBytes: 32 * 1024,     // one frame; an SDP with candidates is a few KB
  maxSdpChars: 20000,
  maxCandidates: 40,
  maxRooms: 500,
  maxClientsPerRoom: 8,
  roomMaxAgeMs: 12 * 3600 * 1000,
  helloTimeoutMs: 10000,
  heartbeatMs: 20000,
  maxConnsPerIp: 10,
  createsPerMinutePerIp: 6,
  joinsPerMinutePerIp: 30,        // wrong codes count too, so guessing a code is slow
  msgBurst: 40,                   // per connection: token bucket
  msgPerSec: 10,
  log: () => {},
};

const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';   // no 0/O/1/I
const CODE_LEN = 6;

function newCode() {
  let s = '';
  for (let i = 0; i < CODE_LEN; i++) s += ALPHABET[crypto.randomInt(ALPHABET.length)];
  return s;
}

// a counter of events in a sliding one-minute window
class Window {
  constructor() { this.stamps = []; }
  hit(now, limit) {
    const cut = now - 60000;
    while (this.stamps.length && this.stamps[0] < cut) this.stamps.shift();
    if (this.stamps.length >= limit) return false;
    this.stamps.push(now);
    return true;
  }
}

function cleanPayload(p, o) {
  if (!p || typeof p !== 'object' || Array.isArray(p)) return null;
  if (p.type !== 'offer' && p.type !== 'answer') return null;
  if (typeof p.sdp !== 'string' || p.sdp.length === 0 || p.sdp.length > o.maxSdpChars) return null;
  const cands = [];
  if (p.candidates !== undefined) {
    if (!Array.isArray(p.candidates) || p.candidates.length > o.maxCandidates) return null;
    for (const c of p.candidates) {
      if (!c || typeof c !== 'object') return null;
      if (typeof c.name !== 'string' || c.name.length > 400) return null;
      if (typeof c.media !== 'string' || c.media.length > 64) return null;
      if (!Number.isInteger(c.index) || c.index < 0 || c.index > 64) return null;
      cands.push({ media: c.media, index: c.index, name: c.name });
    }
  }
  return { type: p.type, sdp: p.sdp, candidates: cands };
}

function createBridge(options = {}) {
  const o = { ...DEFAULTS, ...options };
  const rooms = new Map();        // code -> {host: ws, clients: Map(id -> ws), nextId, created}
  const perIp = new Map();        // ip -> {conns, creates: Window, joins: Window}
  const stats = { connections: 0, rejected: 0 };

  const server = http.createServer((req, res) => {
    if (req.url === '/health') { res.writeHead(200, { 'content-type': 'text/plain' }); res.end('ok\n'); return; }
    res.writeHead(426, { 'content-type': 'text/plain', upgrade: 'websocket' });
    res.end('WebSocket only\n');
  });
  const wss = new WebSocketServer({ noServer: true, maxPayload: o.maxMessageBytes, perMessageDeflate: false });

  function ipOf(req) {
    if (o.trustProxy) {
      const xf = String(req.headers['x-forwarded-for'] || '').split(',').map((s) => s.trim()).filter(Boolean);
      if (xf.length) return xf[xf.length - 1];
    }
    return req.socket.remoteAddress || 'unknown';
  }
  function ipState(ip) {
    let s = perIp.get(ip);
    if (!s) { s = { conns: 0, creates: new Window(), joins: new Window() }; perIp.set(ip, s); }
    return s;
  }
  const send = (ws, obj) => { if (ws.readyState === ws.OPEN) ws.send(JSON.stringify(obj)); };
  const fail = (ws, message, close) => { send(ws, { type: 'error', message }); if (close) ws.close(1008, message.slice(0, 100)); };

  server.on('upgrade', (req, socket, head) => {
    const ip = ipOf(req);
    const st = ipState(ip);
    const origin = req.headers.origin;
    const originOk = o.allowedOrigins.length === 0 || (origin && o.allowedOrigins.includes(origin));
    if (!originOk || st.conns >= o.maxConnsPerIp) {
      stats.rejected++;
      socket.write(`HTTP/1.1 ${originOk ? 429 : 403} Rejected\r\nConnection: close\r\n\r\n`);
      socket.destroy();
      return;
    }
    wss.handleUpgrade(req, socket, head, (ws) => onConnection(ws, ip, st));
  });

  function onConnection(ws, ip, st) {
    stats.connections++;
    st.conns++;
    const conn = { role: null, room: null, id: 0, tokens: o.msgBurst, last: Date.now(), alive: true };
    const hello = setTimeout(() => { if (!conn.role) ws.close(1008, 'hello timeout'); }, o.helloTimeoutMs);
    ws.on('pong', () => { conn.alive = true; });

    ws.on('message', (data, isBinary) => {
      const now = Date.now();
      conn.tokens = Math.min(o.msgBurst, conn.tokens + ((now - conn.last) / 1000) * o.msgPerSec);
      conn.last = now;
      if (conn.tokens < 1) return ws.close(1008, 'too many messages');
      conn.tokens -= 1;
      if (isBinary) return ws.close(1003, 'text only');
      let m;
      try { m = JSON.parse(data.toString('utf8')); } catch (e) { return fail(ws, 'bad json', true); }
      if (!m || typeof m !== 'object' || Array.isArray(m) || typeof m.type !== 'string') return fail(ws, 'bad message', true);
      handle(ws, conn, st, m, now);
    });

    ws.on('close', () => {
      clearTimeout(hello);
      st.conns = Math.max(0, st.conns - 1);
      if (conn.role === 'host' && conn.room) closeRoom(conn.room, 'The host closed the room');
      else if (conn.role === 'client' && conn.room) {
        const r = rooms.get(conn.room);
        if (r && r.clients.get(conn.id) === ws) {
          r.clients.delete(conn.id);
          send(r.host, { type: 'peer_left', client_id: conn.id });
        }
      }
    });
    ws.on('error', () => {});
    ws.isAlive = () => conn.alive;
    ws.beat = () => { conn.alive = false; try { ws.ping(); } catch (e) {} };
  }

  function closeRoom(code, why) {
    const r = rooms.get(code);
    if (!r) return;
    rooms.delete(code);
    for (const c of r.clients.values()) { send(c, { type: 'error', message: why }); c.close(1001, why.slice(0, 100)); }
    if (r.host.readyState === r.host.OPEN) r.host.close(1001, why.slice(0, 100));
  }

  function handle(ws, conn, st, m, now) {
    switch (m.type) {
      case 'create_room': {
        if (conn.role) return fail(ws, 'already in a room', false);
        if (!st.creates.hit(now, o.createsPerMinutePerIp)) return fail(ws, 'too many rooms from your address, wait a minute', true);
        if (rooms.size >= o.maxRooms) return fail(ws, 'the server is full', true);
        let code;
        do { code = newCode(); } while (rooms.has(code));
        rooms.set(code, { host: ws, clients: new Map(), nextId: 2, created: now });
        conn.role = 'host'; conn.room = code;
        send(ws, { type: 'room_created', room: code });
        o.log('room created');
        return;
      }
      case 'join_room': {
        if (conn.role) return fail(ws, 'already in a room', false);
        if (!st.joins.hit(now, o.joinsPerMinutePerIp)) return fail(ws, 'too many attempts, wait a minute', true);
        const code = typeof m.room === 'string' ? m.room.trim().toUpperCase().slice(0, 16) : '';
        const r = rooms.get(code);
        if (!r) return fail(ws, 'no such room', true);
        if (r.clients.size >= o.maxClientsPerRoom) return fail(ws, 'the room is full', true);
        const id = r.nextId++;
        r.clients.set(id, ws);
        conn.role = 'client'; conn.room = code; conn.id = id;
        send(ws, { type: 'room_joined', client_id: id });
        send(r.host, { type: 'peer_join', client_id: id });
        return;
      }
      case 'signal': {
        if (!conn.role) return fail(ws, 'join or create a room first', false);
        const r = rooms.get(conn.room);
        if (!r) return;
        const payload = cleanPayload(m.payload, o);
        if (!payload) return fail(ws, 'bad signal', false);
        // who it is from is decided here, never taken from the message
        if (conn.role === 'client') {
          if (m.target !== 1) return fail(ws, 'bad target', false);
          send(r.host, { type: 'signal', from: conn.id, payload });
        } else {
          const t = r.clients.get(m.target);
          if (!Number.isInteger(m.target) || !t) return fail(ws, 'no such player', false);
          send(t, { type: 'signal', from: 'host', payload });
        }
        return;
      }
      default:
        return fail(ws, 'unknown message', true);
    }
  }

  const timer = setInterval(() => {
    const now = Date.now();
    for (const ws of wss.clients) {
      if (!ws.isAlive()) { ws.terminate(); continue; }
      ws.beat();
    }
    for (const [code, r] of rooms) if (now - r.created > o.roomMaxAgeMs) closeRoom(code, 'The room expired');
    for (const [ip, s] of perIp) if (s.conns === 0 && s.creates.stamps.length === 0 && s.joins.stamps.length === 0) perIp.delete(ip);
  }, o.heartbeatMs);
  timer.unref();

  return {
    server,
    rooms,
    stats,
    listen: () => new Promise((res) => server.listen(o.port, o.host, () => res(server.address().port))),
    close: () => new Promise((res) => {
      clearInterval(timer);
      for (const ws of wss.clients) ws.terminate();
      server.close(() => res());
    }),
  };
}

module.exports = { createBridge, cleanPayload, DEFAULTS };

if (require.main === module) {
  const b = createBridge({
    port: Number(process.env.PORT || 8080),
    host: process.env.HOST || '127.0.0.1',
    allowedOrigins: (process.env.ALLOWED_ORIGINS || '').split(',').map((s) => s.trim()).filter(Boolean),
    trustProxy: process.env.TRUST_PROXY === '1',
    log: (s) => console.log(new Date().toISOString(), s),
  });
  b.listen().then((p) => console.log(`bridge listening on ${process.env.HOST || '127.0.0.1'}:${p}`));
  for (const sig of ['SIGINT', 'SIGTERM']) process.on(sig, () => b.close().then(() => process.exit(0)));
}
