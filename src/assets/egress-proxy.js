// egress-proxy.js: the one way out of a session under the Apptainer runtime.
//
// A session there has no network of its own (--net --network=none). This
// runs outside it, on the host's network, and listens on a unix socket that
// the session reaches through the relay beside this file. It speaks HTTP
// CONNECT and nothing else: a client asks for host:port, and gets a tunnel
// or a refusal.
//
//   node egress-proxy.js --socket PATH [--lifeline FIFO] [--host-services]
//
// It is a trust boundary. The agent in the session writes every byte this
// parses, and what it must not be talked into is the thing the session was
// denied: this machine's own loopback and its own services. So:
//   - a destination is judged by address, never by name: the name is
//     resolved here, every address it resolves to is checked, and the
//     connection is made to an address that was checked
//   - the request line is the only part of a request that is read, and
//     nothing from a request is ever sent back
//   - an option it does not know stops it. The launcher that starts it is
//     installed separately and may be newer than the image this is in, and
//     a setting it asked for must not be quietly ignored
//
// It writes a file named `ready` beside the socket once it is listening, and
// exits when the lifeline, a fifo the launcher holds open, reaches its end:
// a proxy must not outlive the session it serves. The lifeline is open
// before `ready` is written, and one that nobody holds ends the proxy at once.
//
// No dependencies beyond node itself. Kept to what node 18 has, because the
// tests run it with whatever node the machine running them has.
'use strict';

const net = require('net');
const dns = require('dns');
const dgram = require('dgram');
const fs = require('fs');
const os = require('os');
const path = require('path');

const MAX_HEAD = 8192;            // a request's header block, in bytes
const HEAD_TIMEOUT_MS = 30000;    // how long a client has to send one
const CONNECT_TIMEOUT_MS = 20000; // per address tried
const DRAIN_MS = 2000;            // how long a refused client is still read
const ROUTE_TIMEOUT_MS = 2000;    // how long the kernel has to say where an address is
const LIFELINE_POLL_MS = 250;     // how often the lifeline is looked at

// ---------------------------------------------------------------------------
// Addresses. One form inside: { family: 4 | 6, bytes: [...] }. An IPv4
// address written as IPv6 (::ffff:a.b.c.d) is the IPv4 address.
// ---------------------------------------------------------------------------

function parseIPv4Strict(s) {
    if (typeof s !== 'string') return null;
    const m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(s);
    if (!m) return null;
    const bytes = [];
    for (let i = 1; i <= 4; i++) {
        if (m[i].length > 1 && m[i][0] === '0') return null;
        const n = Number(m[i]);
        if (n > 255) return null;
        bytes.push(n);
    }
    return { family: 4, bytes };
}

// The forms inet_aton takes, which is what a resolver does with a "name"
// made of numbers: one to four parts, each decimal, octal (leading 0) or hex
// (leading 0x), the last one filling whatever bytes are left. 2130706433,
// 0x7f.1 and 0177.0.0.1 are all 127.0.0.1.
function parseIPv4Loose(s) {
    if (typeof s !== 'string' || s.length === 0 || s.length > 64) return null;
    const parts = s.split('.');
    if (parts.length > 4) return null;
    const nums = [];
    for (const p of parts) {
        let n;
        if (/^0[xX][0-9a-fA-F]{1,8}$/.test(p)) n = parseInt(p.slice(2), 16);
        else if (/^0[0-7]{0,11}$/.test(p)) n = parseInt(p, 8);
        else if (/^[1-9][0-9]{0,9}$/.test(p)) n = parseInt(p, 10);
        else return null;
        nums.push(n);
    }
    const last = nums.pop();
    for (const n of nums) if (n > 255) return null;
    if (last >= Math.pow(256, 4 - nums.length)) return null;
    const bytes = nums.slice();
    for (let i = 3 - nums.length; i >= 0; i--) bytes.push(Math.floor(last / Math.pow(256, i)) % 256);
    return { family: 4, bytes };
}

function parseIPv6(s) {
    if (typeof s !== 'string' || s.length < 2 || s.length > 45) return null;
    if (!/^[0-9A-Fa-f:.]+$/.test(s)) return null;
    let text = s;
    if (text.indexOf('.') !== -1) {
        // A dotted IPv4 address may stand for the last two groups.
        const i = text.lastIndexOf(':');
        if (i === -1) return null;
        const v4 = parseIPv4Strict(text.slice(i + 1));
        if (!v4) return null;
        text = text.slice(0, i + 1) +
            ((v4.bytes[0] << 8) | v4.bytes[1]).toString(16) + ':' +
            ((v4.bytes[2] << 8) | v4.bytes[3]).toString(16);
    }
    let groups;
    const halves = text.split('::');
    if (halves.length > 2) return null;
    if (halves.length === 2) {
        const left = halves[0] === '' ? [] : halves[0].split(':');
        const right = halves[1] === '' ? [] : halves[1].split(':');
        if (left.length + right.length > 7) return null;
        groups = left.slice();
        for (let i = left.length + right.length; i < 8; i++) groups.push('0');
        groups = groups.concat(right);
    } else {
        groups = text.split(':');
        if (groups.length !== 8) return null;
    }
    const bytes = [];
    for (const g of groups) {
        if (!/^[0-9A-Fa-f]{1,4}$/.test(g)) return null;
        const n = parseInt(g, 16);
        bytes.push(n >> 8, n & 255);
    }
    let mapped = bytes[10] === 255 && bytes[11] === 255;
    for (let i = 0; i < 10 && mapped; i++) if (bytes[i] !== 0) mapped = false;
    if (mapped) return { family: 4, bytes: bytes.slice(12) };
    return { family: 6, bytes };
}

// An address as a resolver or the interface list gives it. A zone
// (fe80::1%eth0) does not parse, which callers treat as a refusal.
function parseAddress(s) {
    return parseIPv4Strict(s) || parseIPv6(s);
}

// One spelling per address, so that two can be compared as strings and what
// is handed to connect() is what was checked.
function formatAddress(a) {
    if (a.family === 4) return a.bytes.join('.');
    const groups = [];
    for (let i = 0; i < 16; i += 2) groups.push(((a.bytes[i] << 8) | a.bytes[i + 1]).toString(16));
    return groups.join(':');
}

// ---------------------------------------------------------------------------
// The destination policy. Docker's bridge, in effect: anything but this
// machine. Private ranges are allowed (a cluster's git server and package
// mirror live there). Refused, always: loopback, the "this host" addresses
// that reach it, link-local (where most cloud metadata services are), the
// metadata services that are elsewhere, multicast.
// Refused unless the session was started with --sandbox-host-services: any
// address that belongs to one of this machine's own interfaces.
// ---------------------------------------------------------------------------

// Metadata services outside the link-local range. They hand a machine's own
// credentials to whoever asks from it, and what usually keeps a container
// from them, a limit of one network hop, does not hold here: this connects
// from the machine itself.
const METADATA = new Set([
    '100.100.100.200',                                              // Alibaba Cloud
    '168.63.129.16',                                                // Azure
    'fd00:ec2:0:0:0:0:0:254',                                       // AWS, over IPv6
    'fd00:ec2:0:0:0:0:0:23',                                        // AWS, a pod's role (EKS), over IPv6
    'fd20:ce:0:0:0:0:0:254',                                        // Google Cloud, over IPv6
    'fd00:c1:0:0:0:0:a9fe:a9fe',                                    // Oracle Cloud, over IPv6
    'fd00:42:0:0:0:0:0:42',                                         // Scaleway, over IPv6
]);

// The IPv4 address an IPv6 one carries: the deprecated ::a.b.c.d, and
// NAT64's 64:ff9b::/96 and 64:ff9b:1::/48. null when it carries none.
function carriedV4(a) {
    if (a.family !== 6) return null;
    const b = a.bytes;
    const low = b.slice(0, 12).every((x) => x === 0);
    const nat64 = b[0] === 0 && b[1] === 0x64 && b[2] === 0xff && b[3] === 0x9b &&
        (b.slice(4, 12).every((x) => x === 0) || (b[4] === 0 && b[5] === 1));
    return low || nat64 ? { family: 4, bytes: b.slice(12) } : null;
}

function refusalV4(b) {
    if (METADATA.has(b.join('.'))) return 'metadata';
    if (b[0] === 0) return 'unspecified';
    if (b[0] === 127) return 'loopback';
    if (b[0] === 169 && b[1] === 254) return 'link-local';
    if (b[0] >= 224 && b[0] <= 239) return 'multicast';
    if (b[0] >= 240) return 'reserved';
    return null;
}

// null when the address may be connected to, otherwise the rule that
// refuses it. `own` is ownAddresses() of the machine's interface list.
function refusal(a, own, allowHost) {
    let fixed = null;
    if (a.family === 4) {
        fixed = refusalV4(a.bytes);
    } else {
        const b = a.bytes;
        let zeros = 0;
        while (zeros < 16 && b[zeros] === 0) zeros++;
        if (zeros === 16) return 'unspecified';
        if (zeros === 15 && b[15] === 1) return 'loopback';
        if (b[0] === 0xfe && (b[1] & 0xc0) === 0x80) return 'link-local';
        if (b[0] === 0xff) return 'multicast';
        if (METADATA.has(formatAddress(a))) return 'metadata';
        // An IPv4 address carried in an IPv6 one is judged as the IPv4
        // address as well, by every rule.
        const v4 = carriedV4(a);
        if (v4) {
            fixed = refusalV4(v4.bytes);
            if (!fixed && !allowHost && own.has(formatAddress(v4))) return 'own-address';
        }
    }
    if (fixed) return fixed;
    if (!allowHost && own.has(formatAddress(a))) return 'own-address';
    return null;
}

// The set of this machine's own addresses, from os.networkInterfaces().
function ownAddresses(interfaces) {
    const own = new Set();
    for (const name of Object.keys(interfaces || {})) {
        for (const entry of interfaces[name] || []) {
            const a = parseAddress(String(entry && entry.address).split('%')[0]);
            if (a) own.add(formatAddress(a));
        }
    }
    return own;
}

// The interface list is not the whole of it. node leaves out every interface
// that is not up and running, and the kernel goes on delivering to their
// addresses: a docker bridge with no container on it, an empty libvirt
// bridge, a cluster's service addresses on a dummy interface. A service
// listening on every address answers at each of those. So the kernel is
// asked as well, without privilege: see routesToSelf.
// EINVAL is the kernel's answer for a destination under a `blackhole` route
// (a VPN's kill switch null-routes a range that way). Nothing sent there
// arrives anywhere, this machine included: it is elsewhere, and the next
// two questions are still asked of it. Taken for "no answer", one such
// address among a name's refused the whole name.
const NO_ROUTE = { ENETUNREACH: 1, EHOSTUNREACH: 1, EADDRNOTAVAIL: 1, EAFNOSUPPORT: 1, EACCES: 1, EINVAL: 1 };

const NOBODYS = { 4: '192.0.2.1', 6: '2001:db8:0:0:0:0:0:1' };   // set aside for documentation

// cb gets 'yes', 'no' or 'unknown'.
function canBind(family, address, cb) {
    let sock = null;
    let done = false;
    const finish = (answer) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        if (sock) { try { sock.close(); } catch (e) { /* never opened */ } }
        cb(answer);
    };
    const failed = (e) => finish(e && (e.code === 'EADDRNOTAVAIL' || e.code === 'EAFNOSUPPORT') ? 'no' : 'unknown');
    const timer = setTimeout(() => finish('unknown'), ROUTE_TIMEOUT_MS);
    try {
        sock = dgram.createSocket(family === 4 ? 'udp4' : 'udp6');
        sock.on('error', failed);
        sock.bind({ port: 0, address, exclusive: true }, () => finish('yes'));
    } catch (e) {
        failed(e);
    }
}

// Whether an IPv6 address is inside a route the kernel calls local. The
// kernel's own list of IPv6 routes is one line a route, in a form that has
// not changed: destination, prefix length, and in the ninth place its
// flags, of which 0x80000000 is "local". 'yes', 'no', or 'unknown' when the
// list is there and cannot be read.
const RTF_LOCAL = 0x80000000;
function localRoute6(a, read) {
    let text;
    try { text = (read || fs.readFileSync)('/proc/net/ipv6_route', 'latin1'); } catch (e) {
        // No such file: no IPv6 on this machine, or no Linux under it.
        return e && e.code === 'ENOENT' ? 'no' : 'unknown';
    }
    for (const line of String(text).split('\n')) {
        const f = line.trim().split(/\s+/);
        if (f.length < 10 || !/^[0-9a-f]{32}$/i.test(f[0])) continue;
        if (((parseInt(f[8], 16) >>> 0) & RTF_LOCAL) === 0) continue;
        const bits = parseInt(f[1], 16);
        // A local route to every address is a transparent proxy's (`ip -6
        // route add local ::/0 dev lo table N`), which only the packets its
        // own rule marks ever take. The list does not say which table a
        // route is in, and no machine's own addresses are all of them.
        if (!(bits >= 1 && bits <= 128)) continue;
        let same = true;
        for (let i = 0; i < 16 && same; i++) {
            const want = bits >= (i + 1) * 8 ? 0xff : bits <= i * 8 ? 0 : (0xff << (8 - (bits - i * 8))) & 0xff;
            if ((a.bytes[i] & want) !== (parseInt(f[0].substr(i * 2, 2), 16) & want)) same = false;
        }
        if (same) return 'yes';
    }
    return 'no';
}

// Is this address the machine's own? Three questions, in this order:
//   1. Which address would the kernel send from (routeAnswer)? A datagram
//      socket is pointed at the address, nothing is sent, and the kernel
//      names the source. The destination itself, whatever state its
//      interface is in, or loopback (nothing sent from ::1 or 127.0.0.1
//      leaves the machine): the machine's own. Another address: go on.
//   2. Can a socket be bound to it (canBind)? The kernel allows that for
//      the machine's own alone, so yes is the machine's own: a second
//      address in one subnet, or a range made local with `src`, whose route
//      names another address to send from. No: go on. And where a machine
//      allows it for any address (ip_nonlocal_bind, found by trying one
//      that is nobody's), yes says nothing: go on.
//   3. For IPv6, is it inside a route the kernel calls local (localRoute6)?
//      A range routed to the machine (`ip -6 route add local ...`) answers
//      the first "another address" once the machine has a global one, and
//      no socket can be bound in it. Yes is the machine's own. No, and every
//      IPv4 address that comes this far, is elsewhere.
// cb gets 'own', 'other', or 'unknown' when an answer could not be had,
// which callers treat as a refusal: the agent in the session can make this
// process run out of descriptors, and must gain nothing by it.
function routesToSelf(address, cb) {
    routeAnswer(address, (answer) => {
        if (answer !== 'other') return cb(answer);
        const a = parseAddress(address);
        const text = formatAddress(a);
        // "Elsewhere", by the first two questions: the third.
        const elsewhere = () => {
            if (a.family !== 6) return cb('other');
            const local = localRoute6(a);
            cb(local === 'yes' ? 'own' : local === 'no' ? 'other' : 'unknown');
        };
        canBind(a.family, text, (bound) => {
            if (bound !== 'yes') return bound === 'no' ? elsewhere() : cb('unknown');
            canBind(a.family, NOBODYS[a.family], (any) => {
                if (any === 'unknown') return cb('unknown');
                if (any === 'yes' && text !== NOBODYS[a.family]) return elsewhere();
                cb('own');
            });
        });
    });
}

function routeAnswer(address, cb) {
    const a = parseAddress(address);
    if (!a) return cb('unknown');
    const want = formatAddress(a);
    let sock = null;
    let done = false;
    const finish = (answer) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        if (sock) { try { sock.close(); } catch (e) { /* never opened */ } }
        cb(answer);
    };
    const failed = (e) => finish(e && NO_ROUTE[e.code] ? 'other' : 'unknown');
    const timer = setTimeout(() => finish('unknown'), ROUTE_TIMEOUT_MS);
    try {
        sock = dgram.createSocket(a.family === 4 ? 'udp4' : 'udp6');
        sock.on('error', failed);
        // The discard port. No datagram is sent: connect() on a datagram
        // socket only has the kernel choose a route.
        // An error comes to this callback and not to the 'error' event:
        // unread, every failure would look like "from elsewhere".
        sock.connect(9, want, (err) => {
            if (err) return failed(err);
            let from = null;
            try { from = parseAddress(String(sock.address().address).split('%')[0]); } catch (e) { return failed(e); }
            if (!from) return finish('unknown');
            const loop = from.family === 4 ? from.bytes[0] === 127
                : from.bytes.slice(0, 15).every((x) => x === 0) && from.bytes[15] === 1;
            finish(loop || formatAddress(from) === want ? 'own' : 'other');
        });
    } catch (e) {
        failed(e);
    }
}

// The order a name's addresses are tried in: IPv4 before IPv6, each kind in
// the order the resolver gave. They are tried one after another, each for
// CONNECT_TIMEOUT_MS, and on a machine that has an IPv6 address and no IPv6
// way out (a filtered one is common on a cluster) a connection to a name
// with both kinds would wait out the first. A Docker container's bridge is
// IPv4 alone and never meets this. All of them have been judged by then.
function v4First(addresses) {
    return addresses.filter((x) => !x.includes(':')).concat(addresses.filter((x) => x.includes(':')));
}

// Judge everything a name resolved to. One refused address refuses the name:
// a name that answers with a public address and a loopback one is an attack,
// not a choice of routes.
function decide(addresses, own, allowHost) {
    if (!addresses || addresses.length === 0) return { ok: false, rule: 'unresolved', address: '' };
    const checked = [];
    for (const text of addresses) {
        const a = parseAddress(text);
        if (!a) return { ok: false, rule: 'unparsed', address: '' };
        const rule = refusal(a, own, allowHost);
        if (rule) return { ok: false, rule, address: formatAddress(a) };
        checked.push(formatAddress(a));
    }
    return { ok: true, addresses: checked };
}

// ---------------------------------------------------------------------------
// The parser
// ---------------------------------------------------------------------------

// The header block ends at the first empty line, and has to do so within
// MAX_HEAD bytes. Returns the request line and whatever followed the block,
// which belongs to the tunnel.
function splitHead(buf) {
    const end = buf.indexOf('\r\n\r\n');
    if (end === -1 || end + 4 > MAX_HEAD) {
        return { state: buf.length > MAX_HEAD || end !== -1 ? 'toolarge' : 'more' };
    }
    const head = buf.toString('latin1', 0, end);
    const eol = head.indexOf('\r\n');
    return { state: 'done', line: eol === -1 ? head : head.slice(0, eol), rest: buf.slice(end + 4) };
}

const LABEL = /^[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?$/;

// "CONNECT host:port HTTP/1.x", exactly. The host is a name, an IPv4 address
// in any numeric form, or an IPv6 address in brackets. Anything else that is
// a well-formed HTTP/1 request is 405 (plain http is not carried); anything
// that is not is 400.
function parseRequestLine(line) {
    const bad = { ok: false, status: 400 };
    const m = /^([A-Z]+) (\S+) HTTP\/1\.[01]$/.exec(line);
    if (!m) return bad;
    if (m[1] !== 'CONNECT') return { ok: false, status: 405 };
    const target = m[2];
    if (!/^[\x21-\x7e]+$/.test(target) || target.length > 300) return bad;

    let hostText, portText;
    if (target[0] === '[') {
        const b = /^\[([0-9A-Fa-f:.]+)\]:(\d+)$/.exec(target);
        if (!b) return bad;
        hostText = b[1]; portText = b[2];
    } else {
        const i = target.lastIndexOf(':');
        if (i <= 0) return bad;
        hostText = target.slice(0, i); portText = target.slice(i + 1);
    }
    if (!/^[1-9][0-9]{0,4}$/.test(portText)) return bad;
    const port = Number(portText);
    if (port > 65535) return bad;

    if (target[0] === '[') {
        const a = parseIPv6(hostText);
        if (!a) return bad;
        return { ok: true, kind: a.family === 4 ? 'v4' : 'v6', host: formatAddress(a), port };
    }

    const host = hostText.toLowerCase();
    const bare = host.endsWith('.') ? host.slice(0, -1) : host;
    if (bare.length === 0 || bare.length > 253) return bad;
    const labels = bare.split('.');
    const last = labels[labels.length - 1];
    // A host whose last label is a number is an address, or it is nothing.
    // Left to a resolver, "2130706433" and "0x7f.1" are both 127.0.0.1.
    if (/^[0-9]+$/.test(last) || /^0x[0-9a-f]*$/.test(last)) {
        const a = parseIPv4Loose(bare);
        if (!a) return bad;
        return { ok: true, kind: 'v4', host: formatAddress(a), port };
    }
    for (const label of labels) if (!LABEL.test(label)) return bad;
    return { ok: true, kind: 'name', host, port };
}

function parseArgs(argv) {
    const out = { socket: null, lifeline: null, hostServices: false };
    const seen = {};
    for (let i = 0; i < argv.length; i++) {
        const a = argv[i];
        if (seen[a]) return { error: 'option given twice: ' + a };
        seen[a] = true;
        if (a === '--host-services') { out.hostServices = true; continue; }
        if (a === '--socket' || a === '--lifeline') {
            const v = argv[++i];
            if (typeof v !== 'string' || v === '' || v.slice(0, 2) === '--') return { error: a + ' needs a path' };
            out[a.slice(2)] = v;
            continue;
        }
        return { error: 'unknown option: ' + a };
    }
    if (!out.socket) return { error: '--socket is required' };
    return out;
}

// ---------------------------------------------------------------------------
// The server
// ---------------------------------------------------------------------------

const REASONS = {
    'loopback': "That is this machine's own loopback address, which a sandbox session does not reach.",
    'unspecified': 'That address means "this machine", which a sandbox session does not reach.',
    'link-local': 'That is a link-local address (where cloud metadata services live), which a sandbox session does not reach.',
    'metadata': "That is a cloud provider's metadata service, which a sandbox session does not reach.",
    'multicast': 'That is a multicast address, which a sandbox session does not reach.',
    'reserved': 'That is a reserved address, which a sandbox session does not reach.',
    'own-address': 'That address belongs to the machine this session runs on. A sandbox session does not reach ' +
        'services on its own machine unless it is started with --sandbox-host-services (or SANDBOX_HOST_SERVICES=1).',
    'interfaces-unreadable': "This machine's own addresses could not be listed, so no destination can be told apart from " +
        'them. Starting the session with --sandbox-host-services (or SANDBOX_HOST_SERVICES=1) allows them.',
};
const PLAIN_HTTP = 'This sandbox session reaches the network through a proxy that carries https only. ' +
    'Plain http:// is not available here; use an https:// address.';

// Built from constants only: nothing a client sent goes into a response.
function response(status, reason, body, extra) {
    const text = body + '\n';
    return 'HTTP/1.1 ' + status + ' ' + reason + '\r\n' + (extra || '') +
        'Content-Type: text/plain; charset=utf-8\r\nContent-Length: ' + Buffer.byteLength(text) +
        '\r\nConnection: close\r\n\r\n' + text;
}

// opts: allowHost, and for the tests lookup(host, cb), connect(port, address),
// interfaces(), routesToSelf(address, cb) and log(...).
function createProxy(opts) {
    const allowHost = !!opts.allowHost;
    const log = opts.log || (() => {});
    const interfaces = opts.interfaces || os.networkInterfaces;
    const toSelf = opts.routesToSelf || routesToSelf;
    const lookup = opts.lookup || ((host, cb) => dns.lookup(host, { all: true, verbatim: true }, cb));
    const connect = opts.connect || ((port, host) => net.connect({ port, host, allowHalfOpen: true }));
    const headTimeout = opts.headTimeoutMs || HEAD_TIMEOUT_MS;

    // Read at every request, not once: interfaces come and go in a session's
    // life (a VPN, a docker bridge). null when the list cannot be had, which
    // refuses everything unless the setting makes the list unnecessary.
    function own() {
        if (allowHost) return new Set();
        try { return ownAddresses(interfaces()); } catch (e) { return null; }
    }

    // Whether asking the kernel works here at all, found by asking it about
    // loopback, which is this machine on every machine. Until that has been
    // seen to answer 'own', an 'other' about anything else means nothing,
    // and nothing is let through on the strength of one.
    let asked = false;
    function kernelAnswers(cb) {
        if (asked) return cb(true);
        toSelf('127.0.0.1', (v4) => {
            if (v4 === 'own') { asked = true; return cb(true); }
            toSelf('::1', (v6) => { asked = v6 === 'own'; cb(asked); });
        });
    }

    // The first of `addresses` that the kernel says is this machine's own,
    // or that it would not say anything about: cb(address, answer). With
    // neither, cb(null).
    function firstOwn(addresses, i, cb) {
        if (i >= addresses.length) return cb(null);
        toSelf(addresses[i], (answer) => {
            if (answer !== 'other') return cb(addresses[i], answer);
            const v4 = carriedV4(parseAddress(addresses[i]));
            if (!v4) return firstOwn(addresses, i + 1, cb);
            toSelf(formatAddress(v4), (carried) => {
                if (carried !== 'other') return cb(addresses[i], carried);
                firstOwn(addresses, i + 1, cb);
            });
        });
    }

    return net.createServer({ allowHalfOpen: true }, (client) => {
        let buf = Buffer.alloc(0);
        let upstream = null;
        let gone = false;
        const headTimer = setTimeout(() => client.destroy(), headTimeout);
        client.on('error', () => {});
        client.on('close', () => { gone = true; clearTimeout(headTimer); if (upstream) upstream.destroy(); });

        // Answer and hang up. What the client is still sending is read and
        // dropped for a moment first: closing with bytes unread resets the
        // connection, and the answer can be lost with it.
        function refuse(text) {
            if (gone) return;
            client.removeAllListeners('data');
            client.on('data', () => {});
            client.resume();
            client.end(text);
            setTimeout(() => client.destroy(), DRAIN_MS).unref();
        }

        function onData(chunk) {
            buf = Buffer.concat([buf, chunk]);
            const head = splitHead(buf);
            if (head.state === 'more') return;
            clearTimeout(headTimer);
            client.removeListener('data', onData);
            // Whatever comes next belongs to the tunnel. It waits in the
            // socket until there is an upstream to give it to.
            client.pause();
            buf = null;
            if (head.state === 'toolarge') {
                log('REFUSED', 'a header block over', MAX_HEAD, 'bytes');
                return refuse(response(431, 'Request Header Fields Too Large', 'The request headers are too large.'));
            }
            const req = parseRequestLine(head.line);
            if (!req.ok && req.status === 405) {
                log('REFUSED', 'not CONNECT (plain http is not carried)');
                return refuse(response(405, 'Method Not Allowed', PLAIN_HTTP, 'Allow: CONNECT\r\n'));
            }
            if (!req.ok) {
                log('REFUSED', 'a request that is not "CONNECT host:port HTTP/1.x"');
                return refuse(response(400, 'Bad Request', 'Expected "CONNECT host:port HTTP/1.1".'));
            }
            const target = (req.kind === 'v6' ? '[' + req.host + ']' : req.host) + ':' + req.port;
            if (req.kind === 'name') {
                lookup(req.host, (err, found) => {
                    if (gone) return;
                    if (err) {
                        log('DNSFAIL', target, String(err.code || err.message));
                        return refuse(response(502, 'Bad Gateway', 'The name could not be resolved.'));
                    }
                    judge(target, req.port, (found || []).map((f) => f && f.address), head.rest);
                });
            } else {
                judge(target, req.port, [req.host], head.rest);
            }
        }

        function judge(target, port, addresses, rest) {
            const mine = own();
            if (mine === null) {
                log('REFUSED', target, "(this machine's own addresses could not be listed)");
                return refuse(response(403, 'Forbidden', REASONS['interfaces-unreadable']));
            }
            const d = decide(addresses, mine, allowHost);
            if (!d.ok && (d.rule === 'unresolved' || d.rule === 'unparsed')) {
                log('DNSFAIL', target, d.rule);
                return refuse(response(502, 'Bad Gateway', 'The name did not resolve to an address.'));
            }
            if (!d.ok) {
                log('REFUSED', target, d.address, 'rule=' + d.rule +
                    (d.rule === 'own-address' ? " (this machine's own address; --sandbox-host-services allows it)" : ''));
                return refuse(response(403, 'Forbidden', REASONS[d.rule]));
            }
            // With the setting, this machine's own addresses are allowed
            // and there is nothing to ask.
            if (allowHost) return dial(target, port, v4First(d.addresses), 0, rest);
            kernelAnswers((works) => {
                if (gone) return;
                if (!works) {
                    log('REFUSED', target, '(the kernel would not say which addresses are this machine\'s own)');
                    return refuse(response(403, 'Forbidden', REASONS['interfaces-unreadable']));
                }
                firstOwn(d.addresses, 0, (address, answer) => {
                    if (gone) return;
                    if (address === null) return dial(target, port, v4First(d.addresses), 0, rest);
                    if (answer === 'own') {
                        log('REFUSED', target, address, 'rule=own-address' +
                            " (this machine's own address, on an interface that is not up; --sandbox-host-services allows it)");
                        return refuse(response(403, 'Forbidden', REASONS['own-address']));
                    }
                    log('REFUSED', target, address, "(the kernel would not say whether this is one of this machine's own addresses)");
                    refuse(response(403, 'Forbidden', REASONS['interfaces-unreadable']));
                });
            });
        }

        function dial(target, port, addresses, i, rest) {
            if (gone) return;
            if (i >= addresses.length) {
                return refuse(response(502, 'Bad Gateway', 'The destination could not be connected to.'));
            }
            const address = addresses[i];
            const sock = connect(port, address);
            upstream = sock;
            let settled = false;
            const fail = (code) => {
                if (settled) return;
                settled = true;
                clearTimeout(timer);
                sock.destroy();
                upstream = null;
                log('UPERR', target, address, code);
                dial(target, port, addresses, i + 1, rest);
            };
            const timer = setTimeout(() => fail('ETIMEDOUT'), CONNECT_TIMEOUT_MS);
            sock.once('error', (e) => fail(String((e && e.code) || 'error')));
            sock.once('connect', () => {
                if (settled) return;
                settled = true;
                clearTimeout(timer);
                if (gone) return sock.destroy();
                log('CONNECT', target, '->', address);
                sock.on('error', () => client.destroy());
                sock.on('close', () => { if (!client.writableEnded) client.destroy(); });
                client.removeAllListeners('error');
                client.on('error', () => sock.destroy());
                client.write('HTTP/1.1 200 Connection established\r\n\r\n');
                if (rest && rest.length) sock.write(rest);
                client.pipe(sock);
                sock.pipe(client);
            });
        }

        client.on('data', onData);
    });
}

// ---------------------------------------------------------------------------
// The program
// ---------------------------------------------------------------------------

function main() {
    const log = (...a) => console.error(new Date().toISOString().slice(11, 23), ...a);
    const args = parseArgs(process.argv.slice(2));
    if (args.error) {
        console.error('egress-proxy: ' + args.error);
        console.error('usage: egress-proxy.js --socket PATH [--lifeline FIFO] [--host-services]');
        process.exit(64);
    }
    // Anything unforeseen ends the proxy, and with it the session's way out.
    process.on('uncaughtException', (e) => { log('FATAL', (e && e.stack) || e); process.exit(70); });

    // A socket left by an earlier run would make listen() fail. Remove only
    // that: never some other kind of file that happens to be at the path.
    try {
        if (fs.lstatSync(args.socket).isSocket()) fs.unlinkSync(args.socket);
    } catch (e) { /* nothing there */ }

    // The lifeline first, and held before anything says "ready": a launcher
    // that goes away a moment after starting this must still end it.
    //
    // Opened without blocking, and then simply read, a few times a second.
    // A fifo that no process has open for writing reads as end of file, and
    // that is the whole test. Not either of two other ways:
    //   - a plain open waits for a writer, and if the launcher is already
    //     gone that wait never ends
    //   - waiting to be told the fifo has closed depends on the kernel
    //     saying so, which Linux does not do for a fifo that never had a
    //     writer, and macOS does not do at all
    if (args.lifeline) {
        let fd;
        try {
            fd = fs.openSync(args.lifeline, fs.constants.O_RDONLY | fs.constants.O_NONBLOCK);
            if (!fs.fstatSync(fd).isFIFO()) throw Object.assign(new Error('not a fifo'), { code: 'ENOTFIFO' });
        } catch (e) {
            log('FATAL', 'lifeline', args.lifeline, String(e.code || e.message));
            process.exit(1);
        }
        const scratch = Buffer.alloc(256);
        const held = () => {
            for (;;) {
                let n;
                try {
                    n = fs.readSync(fd, scratch, 0, scratch.length, null);
                } catch (e) {
                    // Nothing to read, and somebody could still write: held.
                    if (e.code === 'EAGAIN' || e.code === 'EWOULDBLOCK') return true;
                    log('FATAL', 'lifeline', String(e.code || e.message));
                    process.exit(1);
                }
                if (n === 0) return false;
                // Whatever was written is of no interest; look again.
            }
        };
        if (!held()) { log('lifeline is not held by anyone, exiting'); process.exit(0); }
        setInterval(() => {
            if (!held()) { log('lifeline closed, exiting'); process.exit(0); }
        }, LIFELINE_POLL_MS);
    }

    const server = createProxy({ allowHost: args.hostServices, log });
    server.on('error', (e) => { log('FATAL', 'cannot listen on', args.socket, String(e.code || e.message)); process.exit(1); });
    // The socket is its owner's alone from the moment it exists.
    process.umask(0o177);
    server.listen(args.socket, () => {
        fs.chmodSync(args.socket, 0o600);
        fs.writeFileSync(path.join(path.dirname(args.socket), 'ready'), '');
        log('listening on', args.socket, args.hostServices ? "(this machine's own addresses allowed)" : '');
    });
}

module.exports = {
    parseIPv4Strict, parseIPv6, parseAddress, formatAddress,
    refusal, ownAddresses, routesToSelf, localRoute6, v4First, decide, splitHead, parseRequestLine, parseArgs, createProxy,
};

if (require.main === module) main();
