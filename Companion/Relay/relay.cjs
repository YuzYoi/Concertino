'use strict';

const http = require('node:http');
const { createHash } = require('node:crypto');
const { WebSocket, WebSocketServer } = require('ws');

const chunk = 64 * 1024;
const hex = /^[0-9a-f]{64}$/;

function budget(rate, burst = rate) {
  let tokens = burst, last = performance.now();
  return (amount = 1) => {
    const now = performance.now();
    tokens = Math.min(burst, tokens + (now - last) * rate / 1000);
    last = now;
    if (amount > tokens) return false;
    tokens -= amount;
    return true;
  };
}

function reject(socket, status) {
  socket.end('HTTP/1.1 ' + status + ' ' + http.STATUS_CODES[status] +
    '\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Length: 0\r\n\r\n', () => socket.destroy());
}

// Only the digest of the ASCII bearer is registered. Neither the relay nor
// its configuration needs the TLS-PSK shared by the two apps.
function createRelay(registrations, pingInterval = 25_000) {
  const ids = (registrations ?? '').split(',');
  if (ids.length > 16 || ids.some(id => !hex.test(id)) || new Set(ids).size !== ids.length) {
    throw new Error('CONCERTINO_RELAY_ROUTES requires 1–16 distinct comma-separated SHA-256 digests.');
  }
  const routes = new Map(ids.map(id => [id, { join: budget(2, 10) }]));
  const upgrades = budget(16, 48);
  const sockets = new WebSocketServer({
    noServer: true, clientTracking: false, perMessageDeflate: false, autoPong: false,
    maxPayload: chunk, maxFragments: 128, maxBufferedChunks: 256, closeTimeout: 1500
  });
  const server = http.createServer({
    maxHeaderSize: 4096, headersTimeout: 5000, requestTimeout: 5000, connectionsCheckingInterval: 1000
  }, (_, res) => {
    res.writeHead(404, { Connection: 'close', 'Content-Length': 0 }).end();
  });
  server.maxConnections = 64;
  server.maxRequestsPerSocket = 1;
  server.maxHeadersCount = 0; // Bound by bytes. Never silently truncate duplicate auth headers.
  server.on('clientError', (_, socket) => socket.destroy());
  server.on('connect', (_, socket) => socket.destroy());
  server.on('checkContinue', (_, res) => res.writeHead(417, { Connection: 'close' }).end());

  server.on('upgrade', (req, socket, head) => {
    socket.on('error', () => socket.destroy());
    if (!upgrades()) return reject(socket, 429);
    if (req.method !== 'GET' || req.url !== '/relay') return reject(socket, 404);
    const h = req.headers;
    if (req.httpVersion !== '1.1' || h['sec-websocket-version'] !== '13' ||
        h['sec-websocket-protocol'] !== undefined || h['transfer-encoding'] !== undefined ||
        (h['content-length'] ?? '0') !== '0' || head.length) return reject(socket, 400);
    const role = h['x-concertino-role'];
    if (role !== 'host' && role !== 'client') return reject(socket, 400);
    const bearer = /^Bearer ([0-9a-f]{64})$/.exec(h.authorization ?? '');
    if (!bearer || req.headersDistinct.authorization.length !== 1) return reject(socket, 403);
    const route = routes.get(createHash('sha256').update(bearer[1], 'ascii').digest('hex'));
    if (!route) return reject(socket, 403);
    if (!route.join()) return reject(socket, 429);
    if (role === 'client' && !route.room) return reject(socket, 404);
    if (route.room && (role === 'host' || route.room.client ||
        route.room.host.readyState !== WebSocket.OPEN)) return reject(socket, 409);

    // No asynchronous verification between the vacancy check and reservation.
    sockets.handleUpgrade(req, socket, head, ws => {
      const room = route.room ??= {};
      room[role] = ws;
      const other = role === 'host' ? 'client' : 'host';
      const messages = budget(256), bytes = budget(2 * 1024 * 1024);
      let alive = true, pending = 0;
      function disconnect() {
        if (route.room !== room) return;
        route.room = undefined;
        room.host.terminate();
        room.client?.terminate();
      }
      function writeDone(error) { if (error) disconnect(); }
      const timer = setInterval(() => {
        if (!alive || ws.readyState !== WebSocket.OPEN) return disconnect();
        alive = false;
        ws.ping(undefined, false, writeDone);
      }, pingInterval);
      ws.on('error', disconnect);
      ws.on('close', () => { clearInterval(timer); disconnect(); });
      ws.on('pong', () => {
        if (!messages()) return disconnect();
        alive = true;
      });
      ws.on('ping', data => {
        if (!messages() || ws.bufferedAmount + data.length > 4 * chunk) return disconnect();
        ws.pong(data, false, writeDone);
      });
      ws.on('message', (data, binary) => {
        const peer = room[other];
        if (!binary || !data.length || !messages() || !bytes(data.length) ||
            peer?.readyState !== WebSocket.OPEN || peer.bufferedAmount + data.length > 4 * chunk) {
          return disconnect();
        }
        // Propagate a slow reader's backpressure to the sender. Keep room
        // under the hard limit for frames already in the parser's current read.
        const count = data.length;
        pending += count;
        if (pending >= chunk) ws.pause();
        peer.send(data, { binary: true }, error => {
          pending -= count;
          if (error) return disconnect();
          if (!pending && ws.isPaused && route.room === room) ws.resume();
        });
      });
      if (role === 'client') {
        room.host.send('ready', writeDone);
        ws.send('ready', writeDone);
      }
    });
  });
  return server;
}

module.exports = { createRelay };

if (require.main === module) {
  const { PORT = '8787', CONCERTINO_RELAY_ROUTES, CONCERTINO_RELAY_BIND = '127.0.0.1' } = process.env;
  if (!/^[1-9]\d{0,4}$/.test(PORT) || Number(PORT) > 65535 ||
      !['127.0.0.1', '0.0.0.0'].includes(CONCERTINO_RELAY_BIND)) {
    console.error('Invalid PORT or CONCERTINO_RELAY_BIND.');
    process.exit(1);
  }
  try {
    const server = createRelay(CONCERTINO_RELAY_ROUTES);
    server.on('error', () => { console.error('Relay unavailable.'); process.exit(1); });
    server.listen(Number(PORT), CONCERTINO_RELAY_BIND);
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
}
