'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { once } = require('node:events');
const { setTimeout: pause } = require('node:timers/promises');
const { WebSocket } = require('ws');
const { createRelay } = require('./relay.cjs');

const a = 'a1'.repeat(32), b = 'b2'.repeat(32);
const digest = token => createHash('sha256').update(token, 'ascii').digest('hex');

async function fixture(t, heartbeat) {
  const server = createRelay([a, b].map(digest).join(','), heartbeat);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'ws://127.0.0.1:' + server.address().port;
  const peers = [];
  t.after(async () => {
    for (const peer of peers) peer.terminate();
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
  });
  function connect(role, token = a, options = {}, path = '/relay') {
    const ws = new WebSocket(url + path, {
      headers: { Authorization: 'Bearer ' + token, 'X-Concertino-Role': role },
      handshakeTimeout: 1500, ...options
    });
    peers.push(ws);
    ws.status = new Promise(resolve => {
      ws.once('open', () => resolve(101));
      ws.once('unexpected-response', (_, res) => {
        res.resume();
        resolve(res.statusCode);
      });
    });
    ws.closed = new Promise(resolve => ws.once('close', resolve));
    ws.on('error', () => {});
    ws.frames = [];
    ws.on('message', (data, binary) => ws.frames.push(binary ? data : data.toString()));
    return ws;
  }
  async function pair(token = a, options) {
    const host = connect('host', token);
    assert.equal(await host.status, 101);
    assert.deepEqual(host.frames, []);
    const ready = once(host, 'message');
    const client = connect('client', token, options);
    await Promise.all([ready, once(client, 'message')]);
    assert.deepEqual(host.frames, ['ready']);
    assert.deepEqual(client.frames, ['ready']);
    return [host, client];
  }
  return { connect, pair };
}

test('only distinct registered SHA-256 digests can start the relay', () => {
  for (const value of [undefined, '', 'no', a.toUpperCase(), a + ',', a + ',' + a,
    Array.from({ length: 17 }, (_, i) => digest(String(i))).join(',')]) {
    assert.throws(() => createRelay(value), /CONCERTINO_RELAY_ROUTES/);
  }
});

test('reject unregistered bearers, duplicate credentials, wrong routes, and early clients', async t => {
  const { connect } = await fixture(t);
  for (const token of [a.toUpperCase(), a.slice(1), '0'.repeat(64), digest(a)]) {
    assert.equal(await connect('host', token).status, 403);
  }
  assert.equal(await connect('host', a, { headers: {
    Authorization: ['Bearer ' + a, 'Bearer ' + a], 'X-Concertino-Role': 'host'
  } }).status, 403);
  assert.equal(await connect('other').status, 400);
  assert.equal(await connect('host', a, {}, '/relay?query=1').status, 404);
  assert.equal(await connect('client').status, 404);
  const early = connect('host');
  assert.equal(await early.status, 101);
  assert.equal(await connect('host').status, 409);
  const waiting = once(early, 'pong');
  early.ping();
  await waiting;
  early.send(Buffer.from([1]));
  await early.closed;
  assert.deepEqual(early.frames, []);
});

test('pair exactly once per route, reject takeover, preserve bytes and isolate peers', async t => {
  const { connect, pair } = await fixture(t);
  const [host, client] = await pair();
  assert.equal(await connect('host').status, 409);
  assert.equal(await connect('client').status, 409);
  const [second, phone] = await pair(b);
  const full = Buffer.alloc(65536, 255), small = Buffer.from([0]);
  const delivered = Promise.all([once(host, 'message'), once(client, 'message'), once(phone, 'message')]);
  host.send(full);
  client.send(small);
  second.send(Buffer.from([42]));
  await delivered;
  const pong = once(client, 'pong');
  client.ping('pulse');
  assert.equal((await pong)[0].toString(), 'pulse');
  assert.deepEqual(host.frames, ['ready', small]);
  assert.deepEqual(client.frames, ['ready', full]);
  assert.deepEqual(second.frames, ['ready']);
  assert.deepEqual(phone.frames, ['ready', Buffer.from([42])]);
  client.close();
  await host.closed;
  assert.equal(await connect('client').status, 404);
  const [next, replacement] = await pair();
  next.terminate();
  await replacement.closed;
  assert.equal(second.readyState, WebSocket.OPEN);
});

for (const [name, payload] of [['text', 'ready'], ['empty', Buffer.alloc(0)], ['oversize', Buffer.alloc(65537)]]) {
  test('drop both peers on ' + name + ' without forwarding it', async t => {
    const { pair } = await fixture(t);
    const [host, client] = await pair();
    client.send(payload);
    await Promise.all([client.closed, host.closed]);
    assert.deepEqual(host.frames, ['ready']);
  });
}

test('apply the 64 KiB limit to the complete binary message', async t => {
  const { pair } = await fixture(t);
  const [host, client] = await pair();
  const half = Buffer.alloc(32768, 9);
  const first = once(client, 'message');
  host.send(half, { fin: false });
  host.send(half);
  assert.deepEqual((await first)[0], Buffer.concat([half, half]));
  host.send(half, { fin: false });
  host.send(Buffer.alloc(32769));
  await Promise.all([host.closed, client.closed]);
  assert.equal(client.frames.length, 2);
});

test('preserve simultaneous bursts through slow readers in both directions', async t => {
  const { pair } = await fixture(t);
  const [host, client] = await pair();
  const blocks = start => Array.from({ length: 16 }, (_, i) => Buffer.alloc(65536, start + i));
  const up = blocks(1), down = blocks(41);
  host.pause();
  client.pause();
  for (let i = 0; i < up.length; i++) {
    host.send(down[i]);
    client.send(up[i]);
  }
  await pause(50);
  client.resume();
  host.resume();
  for (let i = 0; i < 200 && (host.frames.length < 17 || client.frames.length < 17); i++) await pause(10);
  assert.deepEqual(host.frames, ['ready', ...up]);
  assert.deepEqual(client.frames, ['ready', ...down]);
});

test('keep idle peers alive, expire an unresponsive peer and release its route', async t => {
  const { pair } = await fixture(t, 100);
  const [host, client] = await pair();
  const [other, silent] = await pair(b, { autoPong: false });
  await Promise.all([silent.closed, other.closed]);
  await pause(100);
  assert.equal(host.readyState, WebSocket.OPEN);
  assert.deepEqual(client.frames, ['ready']);
  await pair(b);
});

test('throttle repeated joins and cut off a burst of application messages', async t => {
  const { pair, connect } = await fixture(t);
  const [host, client] = await pair();
  const codes = await Promise.all(Array.from({ length: 16 }, () => connect('client').status));
  assert.ok(codes.includes(429));
  for (let i = 0; i < 512; i++) client.send(Buffer.from([1]));
  await Promise.all([host.closed, client.closed]);
  assert.ok(host.frames.length < 513);
});
