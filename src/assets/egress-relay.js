// egress-relay.js: inside a session under the Apptainer runtime, the other
// half of egress-proxy.js.
//
// The session has no network but its own loopback, and the proxy is a unix
// socket bound in from outside. Programs want a proxy at an address, so this
// listens on 127.0.0.1:3128 and hands each connection to the socket, byte
// for byte. It decides nothing: what may be reached is the proxy's business.
//
//   node egress-relay.js [SOCKET [PORT]]     (/egress/e.sock, 3128)
'use strict';

const net = require('net');

const socket = process.argv[2] || '/egress/e.sock';
const port = Number(process.argv[3] || 3128);
const log = (...a) => console.error('egress-relay:', ...a);

// An interrupt from the keyboard goes to every process in the terminal's
// foreground, and this is one of them. It is meant for whatever the agent is
// running. A session that takes it and carries on must still have a network,
// so this does not die of it. It ends when the session does.
process.on('SIGINT', () => {});
process.on('SIGQUIT', () => {});

const server = net.createServer({ allowHalfOpen: true }, (client) => {
    const upstream = net.connect({ path: socket, allowHalfOpen: true });
    upstream.on('error', (e) => { log('cannot reach the proxy at', socket, String(e.code || e.message)); client.destroy(); });
    client.on('error', () => upstream.destroy());
    upstream.on('close', () => { if (!client.writableEnded) client.destroy(); });
    client.on('close', () => { if (!upstream.writableEnded) upstream.destroy(); });
    client.pipe(upstream);
    upstream.pipe(client);
});
server.on('error', (e) => { log('cannot listen on 127.0.0.1:' + port, String(e.code || e.message)); process.exit(1); });
server.listen(port, '127.0.0.1');
