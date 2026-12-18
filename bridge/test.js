'use strict';
// node test.js : starts the bridge on a random port and drives it with real WebSocket clients.
const assert = require('assert');
const WebSocket = require('ws');
const { createBridge } = require('./bridge.js');

let passed = 0, failed = 0;
async function test(name, fn) {
  try { await fn(); passed++; console.log('PASS  ' + name); }
  catch (e) { failed++; console.log('FAIL  ' + name + '\n      ' + (e && e.stack || e)); }
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

class Client {
  constructor(port, headers) {
    this.msgs = []; this.waiters = []; this.closed = null;
    this.ws = new WebSocket('ws://127.0.0.1:' + port, { headers });
    this.open = new Promise((res, rej) => { this.ws.on('open', res); this.ws.on('error', rej); this.ws.on('unexpected-response', (q, r) => rej(new Error('HTTP ' + r.statusCode))); });
    this.ws.on('message', (d) => { const m = JSON.parse(d.toString()); const w = this.waiters.shift(); if (w) w(m); else this.msgs.push(m); });
    this.ws.on('close', (code) => { this.closed = code; for (const w of this.waiters.splice(0)) w(null); });
  }
  send(o) { this.ws.send(typeof o === 'string' ? o : JSON.stringify(o)); }
  next(ms = 1000) {
    if (this.msgs.length) return Promise.resolve(this.msgs.shift());
    return new Promise((res, rej) => { const t = setTimeout(() => rej(new Error('timeout waiting for a message')), ms); this.waiters.push((m) => { clearTimeout(t); res(m); }); });
  }
  async quiet(ms = 150) { await sleep(ms); return this.msgs.length === 0; }
  async waitClosed(ms = 1000) { const t = Date.now(); while (this.closed === null && Date.now() - t < ms) await sleep(10); return this.closed; }
}

const offer = (extra) => ({ type: 'offer', sdp: 'v=0 fake', candidates: [{ media: '0', index: 0, name: 'candidate:1 1 udp 1 1.2.3.4 5 typ host' }], ...extra });

async function room(port) {
  const host = new Client(port); await host.open; host.send({ type: 'create_room' });
  const { room: code } = await host.next();
  return { host, code };
}
async function joiner(port, code) {
  const c = new Client(port); await c.open; c.send({ type: 'join_room', room: code });
  return c;
}

(async () => {
  const mk = async (opts) => { const b = createBridge({ port: 0, ...opts }); const port = await b.listen(); return { b, port }; };

  await test('create, join, and relay offer and answer in both directions', async () => {
    const { b, port } = await mk();
    const { host, code } = await room(port);
    assert.match(code, /^[A-HJ-NP-Z2-9]{6}$/);
    const c = await joiner(port, code.toLowerCase());                     // codes are case-insensitive
    const joined = await c.next(); assert.deepStrictEqual(joined, { type: 'room_joined', client_id: 2 });
    assert.deepStrictEqual(await host.next(), { type: 'peer_join', client_id: 2 });
    c.send({ type: 'signal', target: 1, payload: offer() });
    const got = await host.next();
    assert.strictEqual(got.type, 'signal'); assert.strictEqual(got.from, 2); assert.strictEqual(got.payload.type, 'offer');
    host.send({ type: 'signal', target: 2, payload: { type: 'answer', sdp: 'v=0 answer', candidates: [] } });
    const ans = await c.next(); assert.strictEqual(ans.from, 'host'); assert.strictEqual(ans.payload.type, 'answer');
    await b.close();
  });

  await test('client ids are handed out in order, and a second player is independent', async () => {
    const { b, port } = await mk();
    const { host, code } = await room(port);
    const c1 = await joiner(port, code), c2 = await joiner(port, code);
    assert.strictEqual((await c1.next()).client_id, 2); assert.strictEqual((await c2.next()).client_id, 3);
    await host.next(); await host.next();
    c2.send({ type: 'signal', target: 1, payload: offer() });
    assert.strictEqual((await host.next()).from, 3);
    assert.ok(await c1.quiet(), 'player 1 must not see player 2 traffic');
    await b.close();
  });

  await test('the sender is decided by the bridge: a forged "from" is ignored, clients cannot message each other', async () => {
    const { b, port } = await mk();
    const { host, code } = await room(port);
    const c1 = await joiner(port, code), c2 = await joiner(port, code);
    await c1.next(); await c2.next(); await host.next(); await host.next();
    c1.send({ type: 'signal', from: 'host', target: 1, payload: offer() });
    assert.strictEqual((await host.next()).from, 2);
    c1.send({ type: 'signal', target: 3, payload: offer() });            // to the other player
    assert.strictEqual((await c1.next()).type, 'error');
    assert.ok(await c2.quiet());
    host.send({ type: 'signal', target: 99, payload: offer() });
    assert.strictEqual((await host.next()).type, 'error');
    host.send({ type: 'signal', target: '2', payload: offer() });        // wrong type of id
    assert.strictEqual((await host.next()).type, 'error');
    await b.close();
  });

  await test('payloads are validated and rebuilt (extra fields dropped, junk refused)', async () => {
    const { b, port } = await mk({ maxSdpChars: 100, maxCandidates: 2 });
    const { host, code } = await room(port);
    const c = await joiner(port, code); await c.next(); await host.next();
    c.send({ type: 'signal', target: 1, payload: offer({ evil: '<script>', candidates: [{ media: '0', index: 1, name: 'n', extra: 1 }] }) });
    const ok = await host.next();
    assert.deepStrictEqual(Object.keys(ok.payload).sort(), ['candidates', 'sdp', 'type']);
    assert.deepStrictEqual(Object.keys(ok.payload.candidates[0]).sort(), ['index', 'media', 'name']);
    const bad = [
      { type: 'hack', sdp: 'x' }, { type: 'offer' }, { type: 'offer', sdp: 5 }, { type: 'offer', sdp: '' },
      { type: 'offer', sdp: 'x'.repeat(101) },
      { type: 'offer', sdp: 'x', candidates: 'no' },
      { type: 'offer', sdp: 'x', candidates: [{}, {}, {}] },
      { type: 'offer', sdp: 'x', candidates: [{ media: '0', index: -1, name: 'n' }] },
      { type: 'offer', sdp: 'x', candidates: [{ media: '0', index: 1.5, name: 'n' }] },
      { type: 'offer', sdp: 'x', candidates: [{ media: '0', index: 1, name: 'n'.repeat(401) }] },
      [1, 2], 'str', null,
    ];
    for (const p of bad) { c.send({ type: 'signal', target: 1, payload: p }); const r = await c.next(); assert.strictEqual(r.type, 'error', JSON.stringify(p).slice(0, 60)); }
    assert.ok(await host.quiet());
    await b.close();
  });

  await test('garbage: bad json, non-objects, unknown types, binary and oversized frames close the connection', async () => {
    const { b, port } = await mk({ maxMessageBytes: 2000 });
    for (const payload of ['not json', '[1]', '"x"', 'null', JSON.stringify({ type: 5 }), JSON.stringify({ type: 'nope' })]) {
      const c = new Client(port); await c.open; c.send(payload);
      assert.strictEqual((await c.next()).type, 'error', payload); assert.ok(await c.waitClosed() !== null, payload);
    }
    let c = new Client(port); await c.open; c.ws.send(Buffer.from([1, 2, 3]), { binary: true });
    assert.strictEqual(await c.waitClosed(), 1003);
    c = new Client(port); await c.open; c.send(JSON.stringify({ type: 'join_room', room: 'x'.repeat(5000) }));
    assert.strictEqual(await c.waitClosed(), 1009);
    await b.close();
  });

  await test('signalling before create/join is refused; create and join only once per connection', async () => {
    const { b, port } = await mk();
    const c = new Client(port); await c.open;
    c.send({ type: 'signal', target: 1, payload: offer() }); assert.strictEqual((await c.next()).type, 'error');
    c.send({ type: 'create_room' }); await c.next();
    c.send({ type: 'create_room' }); assert.strictEqual((await c.next()).message, 'already in a room');
    c.send({ type: 'join_room', room: 'AAAAAA' }); assert.strictEqual((await c.next()).message, 'already in a room');
    assert.strictEqual(b.rooms.size, 1);
    await b.close();
  });

  await test('unknown room, full room', async () => {
    const { b, port } = await mk({ maxClientsPerRoom: 2 });
    const c = await joiner(port, 'ZZZZZZ'); assert.strictEqual((await c.next()).message, 'no such room');
    const { code } = await room(port);
    const a1 = await joiner(port, code), a2 = await joiner(port, code), a3 = await joiner(port, code);
    await a1.next(); await a2.next(); assert.strictEqual((await a3.next()).message, 'the room is full');
    await b.close();
  });

  await test('a player leaving is reported to the host; the host leaving closes the room for everybody', async () => {
    const { b, port } = await mk();
    const { host, code } = await room(port);
    const c1 = await joiner(port, code), c2 = await joiner(port, code);
    await c1.next(); await c2.next(); await host.next(); await host.next();
    c1.ws.close();
    assert.deepStrictEqual(await host.next(), { type: 'peer_left', client_id: 2 });
    host.ws.close();
    assert.strictEqual((await c2.next()).type, 'error');
    assert.ok(await c2.waitClosed() !== null);
    await sleep(50); assert.strictEqual(b.rooms.size, 0);
    const late = await joiner(port, code); assert.strictEqual((await late.next()).message, 'no such room');
    await b.close();
  });

  await test('silence: a connection that never says hello is dropped', async () => {
    const { b, port } = await mk({ helloTimeoutMs: 100 });
    const c = new Client(port); await c.open;
    assert.strictEqual(await c.waitClosed(1000), 1008);
    await b.close();
  });

  await test('rate limits: room creation, join attempts (wrong codes count), messages per connection', async () => {
    let { b, port } = await mk({ createsPerMinutePerIp: 2 });
    for (let i = 0; i < 2; i++) await room(port);
    const c = new Client(port); await c.open; c.send({ type: 'create_room' });
    assert.match((await c.next()).message, /too many rooms/);
    await b.close();

    ({ b, port } = await mk({ joinsPerMinutePerIp: 3 }));
    for (let i = 0; i < 3; i++) { const j = await joiner(port, 'AAAAA' + i); assert.strictEqual((await j.next()).message, 'no such room'); }
    const j = await joiner(port, 'AAAAA9'); assert.match((await j.next()).message, /too many attempts/);
    await b.close();

    ({ b, port } = await mk({ msgBurst: 5, msgPerSec: 0.001 }));
    const { host, code } = await room(port);
    const p = await joiner(port, code); await p.next(); await host.next();
    for (let i = 0; i < 20; i++) { try { p.send({ type: 'signal', target: 1, payload: offer() }); } catch (e) {} }
    assert.strictEqual(await p.waitClosed(), 1008);
    await b.close();
  });

  await test('connections per address are capped, rooms in total are capped', async () => {
    let { b, port } = await mk({ maxConnsPerIp: 3 });
    const open = []; for (let i = 0; i < 3; i++) { const c = new Client(port); await c.open; open.push(c); }
    await assert.rejects(async () => { const c = new Client(port); await c.open; }, /429/);
    await b.close();
    ({ b, port } = await mk({ maxRooms: 2, createsPerMinutePerIp: 100 }));
    await room(port); await room(port);
    const c = new Client(port); await c.open; c.send({ type: 'create_room' }); assert.strictEqual((await c.next()).message, 'the server is full');
    await b.close();
  });

  await test('origin allow-list', async () => {
    const { b, port } = await mk({ allowedOrigins: ['https://game.example'] });
    await assert.rejects(async () => { const c = new Client(port); await c.open; }, /403/);
    await assert.rejects(async () => { const c = new Client(port, { Origin: 'https://evil.example' }); await c.open; }, /403/);
    const ok = new Client(port, { Origin: 'https://game.example' }); await ok.open;
    await b.close();
  });

  await test('room codes are unique and well spread; health endpoint answers, plain HTTP is refused', async () => {
    const { b, port } = await mk({ createsPerMinutePerIp: 1000, maxRooms: 1000, maxConnsPerIp: 1000 });
    const codes = new Set();
    for (let i = 0; i < 200; i++) { const { code } = await room(port); codes.add(code); }
    assert.strictEqual(codes.size, 200);
    const h = await fetch(`http://127.0.0.1:${port}/health`); assert.strictEqual(h.status, 200);
    const x = await fetch(`http://127.0.0.1:${port}/`); assert.strictEqual(x.status, 426);
    await b.close();
  });

  console.log(`\n${passed} passed, ${failed} failed`);
  process.exit(failed ? 1 : 0);
})();
