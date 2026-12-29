# Optional private relay for Concertino Companion

Use one relay for your own paired devices when a direct local connection is unavailable. Local pairing works without a relay. The Mac must stay online. The relay holds no message history, has no offline delivery and requires no service account.

## Test on loopback

From the repository root, with Node.js 24 or newer, run these commands. Only the install step needs npm package access. Tests create synthetic routes and use ephemeral ports on `127.0.0.1`.

```sh
work=$(mktemp -d)
cp Companion/Relay/package*.json Companion/Relay/*.cjs "$work/"
cd "$work"
npm ci --ignore-scripts --omit=dev --omit=optional --no-audit --no-fund
node --test --test-timeout=5000 relay.test.cjs
```

## Run a private instance

1. Enter the relay's WSS URL on the Mac when pairing locally. In each paired device's menu, choose **Copy relay registration code**. Keep the QR code, pairing secret and bearer private. The registration code is a 64-character lowercase hexadecimal digest and cannot itself be used as the bearer.
2. Set `CONCERTINO_RELAY_ROUTES` to 1–16 distinct digests, separated by commas without spaces. Replace the placeholders below with the copied values. Invalid or missing configuration stops startup.
3. Run `node relay.cjs` in the test directory with this variable set, or use Docker from the repository root. Direct execution listens on `127.0.0.1:8787` by default. `PORT` selects a port from 1 to 65535.

```sh
export CONCERTINO_RELAY_ROUTES='<digest-one>,<digest-two>'
docker build --pull -t concertino-relay Companion/Relay
docker run --name concertino-relay --restart unless-stopped --detach \
  --read-only --cap-drop ALL --security-opt no-new-privileges \
  --memory 128m --pids-limit 64 -p 127.0.0.1:8787:8787 \
  -e CONCERTINO_RELAY_BIND=0.0.0.0 -e CONCERTINO_RELAY_ROUTES concertino-relay
```

The all-interface bind is for the container only. Keep its network private and its published port on loopback. To add or revoke a route, change the list and restart the process. With Docker, export the new list, run `docker rm -f concertino-relay` and repeat the run command. This disconnects all routes. Revoke lost devices on the Mac as well.

## Require TLS at the edge

Expose only `wss://relay.example.com/relay` on a dedicated hostname with a trusted certificate. The process speaks plain HTTP/1.1 on the private hop. Never expose that listener directly. Use one instance because both connections must reach the same in-memory route.

For example, inside an existing Nginx TLS server block, substitute the local port if needed.

```nginx
access_log off;
location = /relay {
    if ($request_method != GET) { return 405; }
    if ($args != "") { return 404; }
    proxy_pass http://127.0.0.1:8787;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 90s;
    proxy_send_timeout 90s;
}
location / { return 404; }
```

Disable request logging, tracing and header capture throughout the proxy chain, including error logs that may contain IP addresses. Enforce connection and request quotas at the edge. Keep the proxy and relay under your control. Anyone holding the bearer can occupy either role and interrupt service. The proxy sees that bearer, and traffic size, timing and endpoints remain visible. The apps authenticate and encrypt the inner byte stream separately with TLS-PSK. Treat the relay as a private service and never offer unrestricted public routing.

## Protocol and limits

- Only a WebSocket upgrade on `GET /relay` is accepted. Both peers send `Authorization: Bearer <token>` and `X-Concertino-Role: host` or `client`. The token is 64 lowercase hex characters. The allowlist digest is the lowercase SHA-256 of those 64 ASCII bytes.
- One host waits per route. A client without a host receives HTTP 404. Occupied roles return 409. Invalid credentials return 403. Both peers receive one text message, `ready`, then only nonempty binary messages of at most 64 KiB pass. Closing either socket ends the pair. The Mac must reconnect before another client joins.
- The relay pings every 25 seconds. A missing pong at the next tick closes the connection. Limits include 64 TCP connections, 16 upgrades/second globally and 2 joins/second per route, with short bursts. Each side can send up to 256 messages/second and 2 MiB/second, with a 256 KiB outgoing queue limit. Overload rejects new joins or closes both peers.
