// The table test for src/assets/egress-proxy.js. Run by tests/unit/proxy.bats:
//
//   node egress-proxy-table.js parser|policy|live|socket
//
// The proxy is a trust boundary: it runs on the host's network, and the
// sandboxed agent writes the bytes it parses. So the parser and the
// destination policy are pure functions, and this file is their table. The
// "live" group then drives the whole server over real sockets, with the name
// lookup and the outgoing connection replaced, so that nothing here depends
// on the machine it runs on or reaches the network.
'use strict';

const assert = require('assert');
const net = require('net');
const fs = require('fs');
const os = require('os');
const path = require('path');

const proxy = require(path.join(__dirname, '..', '..', 'src', 'assets', 'egress-proxy.js'));

let failed = 0;
let ran = 0;

// Nothing here may outlive the test or hold it up. Every program it starts
// is ended with it, and a table that has not finished in a minute is a
// failure that says so: a test that waits for ever takes the whole CI job
// with it, and tells nobody which check it was.
const started = [];
function track(child) { started.push(child); return child; }
function endAll() { for (const c of started) { try { c.kill('SIGKILL'); } catch (e) { /* gone */ } } }
process.on('exit', endAll);
const watchdog = setTimeout(() => {
    console.log('FAIL the table did not finish in 60 seconds; the last check that ran was number ' + ran);
    endAll();
    process.exit(1);
}, 60000);
function check(name, got, want) {
    ran++;
    try {
        assert.deepStrictEqual(got, want);
    } catch (e) {
        failed++;
        console.log('FAIL ' + name + '\n       got:  ' + JSON.stringify(got) + '\n       want: ' + JSON.stringify(want));
    }
}

// ---------------------------------------------------------------------------
// The parser
// ---------------------------------------------------------------------------

function parserGroup() {
    const B = (s) => Buffer.from(s, 'latin1');

    // --- finding the end of the header block ---
    check('head: nothing yet', proxy.splitHead(B('CONNECT exa')).state, 'more');
    check('head: a request line alone is not a request', proxy.splitHead(B('CONNECT a.example:443 HTTP/1.1\r\n')).state, 'more');
    let r = proxy.splitHead(B('CONNECT a.example:443 HTTP/1.1\r\nHost: a.example\r\n\r\n'));
    check('head: complete', [r.state, r.line, r.rest.length], ['done', 'CONNECT a.example:443 HTTP/1.1', 0]);
    r = proxy.splitHead(B('CONNECT a.example:443 HTTP/1.1\r\n\r\n\x16\x03\x01hello'));
    check('head: bytes after the block are kept', [r.state, r.rest.toString('latin1')], ['done', '\x16\x03\x01hello']);
    check('head: 8 KiB without an end is too large', proxy.splitHead(Buffer.alloc(8193, 0x61)).state, 'toolarge');
    check('head: exactly at the cap, still waiting', proxy.splitHead(Buffer.alloc(8192, 0x61)).state, 'more');
    r = proxy.splitHead(Buffer.concat([B('CONNECT a.example:443 HTTP/1.1\r\nX: '), Buffer.alloc(8200, 0x61), B('\r\n\r\n')]));
    check('head: an end that comes after the cap does not count', r.state, 'toolarge');
    // A bare LF is not a line end here. Accepting it would make this parser
    // and a stricter one downstream disagree about where a request stops.
    check('head: bare LF does not end the block', proxy.splitHead(B('CONNECT a.example:443 HTTP/1.1\n\n')).state, 'more');

    // --- the request line ---
    const line = (s) => {
        const t = proxy.parseRequestLine(s);
        return t.ok ? [t.kind, t.host, t.port] : [t.status];
    };
    check('line: a name', line('CONNECT api.anthropic.com:443 HTTP/1.1'), ['name', 'api.anthropic.com', 443]);
    check('line: HTTP/1.0', line('CONNECT example.com:8443 HTTP/1.0'), ['name', 'example.com', 8443]);
    check('line: a name is lowercased', line('CONNECT API.Example.COM:443 HTTP/1.1'), ['name', 'api.example.com', 443]);
    check('line: a trailing dot', line('CONNECT example.com.:443 HTTP/1.1'), ['name', 'example.com.', 443]);
    check('line: one label', line('CONNECT gitserver:443 HTTP/1.1'), ['name', 'gitserver', 443]);
    check('line: underscore and dash', line('CONNECT my_host-1.internal:22 HTTP/1.1'), ['name', 'my_host-1.internal', 22]);
    check('line: IPv4', line('CONNECT 93.184.216.34:443 HTTP/1.1'), ['v4', '93.184.216.34', 443]);
    check('line: bracketed IPv6', line('CONNECT [2606:4700::1111]:443 HTTP/1.1'), ['v6', '2606:4700:0:0:0:0:0:1111', 443]);
    check('line: bracketed loopback parses (the policy refuses it)', line('CONNECT [::1]:443 HTTP/1.1'), ['v6', '0:0:0:0:0:0:0:1', 443]);
    check('line: mapped IPv4 in brackets is the IPv4 address', line('CONNECT [::ffff:127.0.0.1]:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);

    // Ports: 1 to 65535, in plain decimal.
    check('line: port 1', line('CONNECT example.com:1 HTTP/1.1'), ['name', 'example.com', 1]);
    check('line: port 65535', line('CONNECT example.com:65535 HTTP/1.1'), ['name', 'example.com', 65535]);
    check('line: port 0', line('CONNECT example.com:0 HTTP/1.1'), [400]);
    check('line: port 65536', line('CONNECT example.com:65536 HTTP/1.1'), [400]);
    check('line: port with a leading zero', line('CONNECT example.com:0443 HTTP/1.1'), [400]);
    check('line: port with a sign', line('CONNECT example.com:+443 HTTP/1.1'), [400]);
    check('line: port in hex', line('CONNECT example.com:0x1bb HTTP/1.1'), [400]);
    check('line: six digits', line('CONNECT example.com:100000 HTTP/1.1'), [400]);
    check('line: no port', line('CONNECT example.com HTTP/1.1'), [400]);
    check('line: empty port', line('CONNECT example.com: HTTP/1.1'), [400]);
    check('line: empty host', line('CONNECT :443 HTTP/1.1'), [400]);

    // Numeric IPv4 in every form a resolver would take. Each is the address
    // it stands for, so the policy sees 127.0.0.1 and not a "name".
    check('line: decimal IPv4', line('CONNECT 2130706433:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);
    check('line: hex IPv4', line('CONNECT 0x7f000001:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);
    check('line: hex parts', line('CONNECT 0x7f.0.0.0x1:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);
    check('line: octal parts', line('CONNECT 0177.0.0.01:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);
    check('line: two parts', line('CONNECT 127.1:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);
    check('line: three parts', line('CONNECT 169.254.43518:80 HTTP/1.1'), ['v4', '169.254.169.254', 80]);
    check('line: numeric with a trailing dot', line('CONNECT 127.0.0.1.:80 HTTP/1.1'), ['v4', '127.0.0.1', 80]);
    check('line: literal 0.0.0.0', line('CONNECT 0.0.0.0:80 HTTP/1.1'), ['v4', '0.0.0.0', 80]);
    check('line: a single 0', line('CONNECT 0:80 HTTP/1.1'), ['v4', '0.0.0.0', 80]);
    // What ends in a number and is not an address is refused, not looked up.
    check('line: a part out of range', line('CONNECT 256.0.0.1:80 HTTP/1.1'), [400]);
    check('line: five parts', line('CONNECT 1.2.3.4.5:80 HTTP/1.1'), [400]);
    check('line: a bad octal digit', line('CONNECT 08.0.0.1:80 HTTP/1.1'), [400]);
    check('line: decimal too large', line('CONNECT 4294967296:80 HTTP/1.1'), [400]);
    check('line: a name ending in a number', line('CONNECT example.123:80 HTTP/1.1'), [400]);
    check('line: a name ending in hex', line('CONNECT example.0x7f:80 HTTP/1.1'), [400]);
    check('line: an empty label', line('CONNECT a..example:80 HTTP/1.1'), [400]);
    check('line: a label starting with a dash', line('CONNECT -a.example:80 HTTP/1.1'), [400]);

    // Brackets hold IPv6 and nothing else.
    check('line: IPv6 without brackets', line('CONNECT ::1:443 HTTP/1.1'), [400]);
    check('line: a name in brackets', line('CONNECT [example.com]:443 HTTP/1.1'), [400]);
    check('line: IPv4 in brackets', line('CONNECT [127.0.0.1]:443 HTTP/1.1'), [400]);
    check('line: a zone in brackets', line('CONNECT [fe80::1%eth0]:443 HTTP/1.1'), [400]);
    check('line: an encoded zone', line('CONNECT [fe80::1%25eth0]:443 HTTP/1.1'), [400]);
    check('line: unclosed bracket', line('CONNECT [::1:443 HTTP/1.1'), [400]);
    check('line: bracket then junk', line('CONNECT [::1]x:443 HTTP/1.1'), [400]);

    // Anything that is not CONNECT is refused as a method (D12), whatever
    // it asks for; anything that is not a request at all is a bad request.
    check('line: absolute-form GET', line('GET http://example.com/ HTTP/1.1'), [405]);
    check('line: origin-form GET', line('GET / HTTP/1.1'), [405]);
    check('line: POST', line('POST http://example.com/x HTTP/1.1'), [405]);
    check('line: OPTIONS *', line('OPTIONS * HTTP/1.1'), [405]);
    check('line: lowercase connect', line('connect example.com:443 HTTP/1.1'), [400]);
    check('line: HTTP/2 preface', line('PRI * HTTP/2.0'), [400]);
    check('line: HTTP/1.2', line('CONNECT example.com:443 HTTP/1.2'), [400]);
    check('line: no version', line('CONNECT example.com:443'), [400]);
    check('line: two spaces', line('CONNECT  example.com:443 HTTP/1.1'), [400]);
    check('line: a tab', line('CONNECT\texample.com:443 HTTP/1.1'), [400]);
    check('line: trailing space', line('CONNECT example.com:443 HTTP/1.1 '), [400]);
    check('line: leading space', line(' CONNECT example.com:443 HTTP/1.1'), [400]);
    check('line: empty', line(''), [400]);
    check('line: binary', line('\x16\x03\x01\x02\x00'), [400]);
    check('line: a URL as the target', line('CONNECT http://example.com:443 HTTP/1.1'), [400]);
    check('line: userinfo', line('CONNECT user@example.com:443 HTTP/1.1'), [400]);
    check('line: a path', line('CONNECT example.com:443/x HTTP/1.1'), [400]);
    check('line: a NUL in the name', line('CONNECT exa\0mple.com:443 HTTP/1.1'), [400]);
    check('line: a non-ASCII name', line('CONNECT ex\xe4mple.com:443 HTTP/1.1'), [400]);
    check('line: a name of 254 characters', line('CONNECT ' + 'a'.repeat(63) + '.' + 'b'.repeat(63) + '.' + 'c'.repeat(63) + '.' + 'd'.repeat(62) + ':443 HTTP/1.1'), [400]);
    check('line: a label of 64 characters', line('CONNECT ' + 'a'.repeat(64) + '.example:443 HTTP/1.1'), [400]);

    // --- addresses ---
    const v6 = (s) => { const a = proxy.parseIPv6(s); return a ? proxy.formatAddress(a) : null; };
    check('v6: ::', v6('::'), '0:0:0:0:0:0:0:0');
    check('v6: full', v6('2001:db8:0:0:0:0:0:1'), '2001:db8:0:0:0:0:0:1');
    check('v6: compressed middle', v6('2001:db8::1'), '2001:db8:0:0:0:0:0:1');
    check('v6: compressed end', v6('fe80::'), 'fe80:0:0:0:0:0:0:0');
    check('v6: upper case', v6('FE80::ABCD'), 'fe80:0:0:0:0:0:0:abcd');
    check('v6: mapped, dotted', v6('::ffff:10.1.2.3'), '10.1.2.3');
    check('v6: mapped, hex', v6('::ffff:a01:203'), '10.1.2.3');
    check('v6: dotted tail', v6('64:ff9b::192.0.2.1'), '64:ff9b:0:0:0:0:c000:201');
    check('v6: too many groups', v6('1:2:3:4:5:6:7:8:9'), null);
    check('v6: too few groups', v6('1:2:3:4:5:6:7'), null);
    check('v6: two compressions', v6('1::2::3'), null);
    check('v6: a group of five digits', v6('12345::1'), null);
    check('v6: a triple colon', v6(':::1'), null);
    check('v6: a lone leading colon', v6(':1:2:3:4:5:6:7'), null);
    check('v6: a lone trailing colon', v6('1:2:3:4:5:6:7:'), null);
    check('v6: eight groups and a compression', v6('1:2:3:4::5:6:7:8'), null);
    check('v6: dotted tail in the middle', v6('::1.2.3.4:1'), null);
    check('v6: dotted tail with an octal part', v6('::ffff:0177.0.0.1'), null);
    check('v6: dotted tail out of range', v6('::ffff:256.0.0.1'), null);
    check('v6: a zone', v6('fe80::1%eth0'), null);
    check('v6: empty', v6(''), null);
    check('v6: not hex', v6('g::1'), null);

    const v4 = (s) => { const a = proxy.parseIPv4Strict(s); return a ? proxy.formatAddress(a) : null; };
    check('v4 strict: plain', v4('192.168.1.10'), '192.168.1.10');
    check('v4 strict: leading zero', v4('192.168.01.10'), null);
    check('v4 strict: three parts', v4('192.168.1'), null);
    check('v4 strict: out of range', v4('192.168.1.256'), null);
    check('v4 strict: empty part', v4('192.168..1'), null);
    check('v4 strict: hex', v4('0x7f.0.0.1'), null);
}

// ---------------------------------------------------------------------------
// The destination policy
// ---------------------------------------------------------------------------

// The host this table pretends to run on. The policy takes the list as an
// argument, so nothing below depends on the machine running the test.
const HOST_INTERFACES = {
    lo: [
        { address: '127.0.0.1', family: 'IPv4', internal: true },
        { address: '::1', family: 'IPv6', internal: true },
    ],
    eth0: [
        { address: '10.20.30.40', family: 'IPv4', internal: false },
        { address: '2001:db8:aa::40', family: 'IPv6', internal: false },
        { address: 'fe80::1234:5678:9abc:def0', family: 'IPv6', internal: false, scopeid: 2 },
    ],
    docker0: [{ address: '172.17.0.1', family: 4, internal: false }],
};

function policyGroup() {
    const own = proxy.ownAddresses(HOST_INTERFACES);
    const rule = (addr, allowHost) => {
        const a = proxy.parseAddress(addr);
        if (!a) return 'UNPARSED';
        return proxy.refusal(a, own, !!allowHost);
    };
    const refused = (name, addr, want) => {
        check('policy: ' + name + ' (' + addr + ')', rule(addr, false), want);
        // The setting opens the machine's own addresses and nothing else.
        if (want !== 'own-address') check('policy: ' + name + ' (' + addr + '), host services allowed', rule(addr, true), want);
    };
    const allowed = (name, addr) => refused(name, addr, null);

    // Loopback, by every spelling.
    refused('loopback', '127.0.0.1', 'loopback');
    refused('loopback, far end of the block', '127.255.255.254', 'loopback');
    refused('loopback, another address in it', '127.8.9.10', 'loopback');
    refused('loopback, IPv6', '::1', 'loopback');
    refused('loopback, mapped', '::ffff:127.0.0.1', 'loopback');
    refused('loopback, mapped in hex', '::ffff:7f00:1', 'loopback');
    refused('loopback, IPv4-compatible', '::127.0.0.1', 'loopback');
    refused('loopback, through NAT64', '64:ff9b::7f00:1', 'loopback');
    refused('loopback, through the local NAT64 prefix', '64:ff9b:1::127.0.0.1', 'loopback');

    // "This host" addresses, which reach localhost on Linux.
    refused('unspecified', '0.0.0.0', 'unspecified');
    refused('unspecified block', '0.1.2.3', 'unspecified');
    refused('unspecified, IPv6', '::', 'unspecified');
    refused('unspecified, mapped', '::ffff:0.0.0.0', 'unspecified');

    // Link-local: the cloud metadata service lives here.
    refused('metadata service', '169.254.169.254', 'link-local');
    refused('link-local', '169.254.0.1', 'link-local');
    refused('link-local, mapped', '::ffff:169.254.169.254', 'link-local');
    refused('link-local, IPv6', 'fe80::1', 'link-local');
    refused('link-local, IPv6, top of the block', 'febf:ffff::1', 'link-local');
    allowed('just past IPv6 link-local', 'fec0::1');
    allowed('just before IPv4 link-local', '169.253.255.255');
    allowed('just past IPv4 link-local', '169.255.0.1');

    // And the ones that are elsewhere, one address each.
    refused('metadata, Alibaba Cloud', '100.100.100.200', 'metadata');
    refused('metadata, Azure', '168.63.129.16', 'metadata');
    refused('metadata, Azure, mapped', '::ffff:168.63.129.16', 'metadata');
    refused('metadata, Azure, through NAT64', '64:ff9b::168.63.129.16', 'metadata');
    refused('metadata, AWS over IPv6', 'fd00:ec2::254', 'metadata');
    refused('metadata, Google Cloud over IPv6', 'fd20:ce::254', 'metadata');
    refused('metadata, an EKS pod\'s role over IPv6', 'fd00:ec2::23', 'metadata');
    refused('metadata, Oracle Cloud over IPv6', 'fd00:c1::a9fe:a9fe', 'metadata');
    refused('metadata, Scaleway over IPv6', 'fd00:42::42', 'metadata');
    allowed('beside a metadata address', '100.100.100.201');
    allowed('beside a metadata address, IPv6', 'fd00:ec2::253');

    refused('multicast', '224.0.0.1', 'multicast');
    refused('multicast, top', '239.255.255.255', 'multicast');
    refused('multicast, IPv6', 'ff02::1', 'multicast');
    refused('reserved', '240.0.0.1', 'reserved');
    refused('broadcast', '255.255.255.255', 'reserved');

    // Private ranges are allowed, as Docker's bridge allows them: cluster
    // git servers and package mirrors live there.
    allowed('RFC 1918, 10/8', '10.0.0.5');
    allowed('RFC 1918, 172.16/12', '172.16.5.5');
    allowed('RFC 1918, 192.168/16', '192.168.1.1');
    allowed('carrier-grade NAT', '100.64.0.1');
    allowed('unique local IPv6', 'fd12:3456:789a::1');
    allowed('public IPv4', '93.184.216.34');
    allowed('public IPv6', '2606:4700:4700::1111');
    allowed('just before loopback', '126.255.255.255');
    allowed('just past loopback', '128.0.0.1');
    allowed('just before multicast', '223.255.255.255');
    allowed('just past "this host"', '1.0.0.0');

    // The machine's own addresses (D13): refused unless the setting allows
    // them, and loopback stays refused with it.
    check('policy: own IPv4', rule('10.20.30.40', false), 'own-address');
    check('policy: own IPv4, allowed by the setting', rule('10.20.30.40', true), null);
    check('policy: own IPv4, mapped', rule('::ffff:10.20.30.40', false), 'own-address');
    check('policy: own IPv4, mapped, allowed by the setting', rule('::ffff:10.20.30.40', true), null);
    for (const by of ['64:ff9b::10.20.30.40', '64:ff9b:1::10.20.30.40', '::10.20.30.40']) {
        check('policy: own IPv4, carried as ' + by, rule(by, false), 'own-address');
        check('policy: own IPv4, carried as ' + by + ', allowed by the setting', rule(by, true), null);
    }
    check('policy: a neighbour, through NAT64', rule('64:ff9b::10.20.30.41', false), null);
    check('policy: own IPv6', rule('2001:db8:aa::40', false), 'own-address');
    check('policy: own IPv6, written out', rule('2001:0db8:00aa:0000:0000:0000:0000:0040', false), 'own-address');
    check('policy: own IPv6, allowed by the setting', rule('2001:db8:aa::40', true), null);
    check('policy: the docker bridge is this machine too', rule('172.17.0.1', false), 'own-address');
    check('policy: a neighbour on the same network is not', rule('10.20.30.41', false), null);
    check('policy: own link-local stays link-local with the setting', rule('fe80::1234:5678:9abc:def0', true), 'link-local');
    check('policy: own loopback stays loopback with the setting', rule('127.0.0.1', true), 'loopback');
    check('policy: an empty interface list is no addresses', proxy.ownAddresses({}).size, 0);
    check('policy: the list is read whatever shape the family has', proxy.ownAddresses(HOST_INTERFACES).has('172.17.0.1'), true);

    // A name is judged by every address it resolves to.
    const decide = (addrs, allowHost) => {
        const d = proxy.decide(addrs, own, !!allowHost);
        return d.ok ? d.addresses : ['REFUSED', d.rule, d.address];
    };
    check('decide: one public address', decide(['93.184.216.34']), ['93.184.216.34']);
    check('decide: several, in order', decide(['2606:4700::1111', '93.184.216.34']), ['2606:4700:0:0:0:0:0:1111', '93.184.216.34']);
    check('decide: public and loopback', decide(['93.184.216.34', '127.0.0.1']), ['REFUSED', 'loopback', '127.0.0.1']);
    check('decide: loopback and public', decide(['::1', '93.184.216.34']), ['REFUSED', 'loopback', '0:0:0:0:0:0:0:1']);
    check('decide: public and the metadata service', decide(['93.184.216.34', '169.254.169.254']), ['REFUSED', 'link-local', '169.254.169.254']);
    check('decide: a name for this machine', decide(['10.20.30.40']), ['REFUSED', 'own-address', '10.20.30.40']);
    check('decide: a name for this machine, allowed', decide(['10.20.30.40'], true), ['10.20.30.40']);
    check('decide: this machine and its loopback, allowed', decide(['10.20.30.40', '127.0.0.1'], true), ['REFUSED', 'loopback', '127.0.0.1']);
    check('decide: nothing resolved', decide([]), ['REFUSED', 'unresolved', '']);
    check('decide: an answer that is not an address', decide(['93.184.216.34', 'not-an-address']), ['REFUSED', 'unparsed', '']);
    check('decide: an address with a zone', decide(['fe80::1%eth0']), ['REFUSED', 'unparsed', '']);
    check('decide: a mapped answer is connected to as IPv4', decide(['::ffff:93.184.216.34']), ['93.184.216.34']);

    // The command line (the contract with the launcher, which is not in the
    // image): an option the proxy does not know stops it. A newer launcher
    // must not have a setting quietly ignored by an older image.
    const args = (a) => { const r = proxy.parseArgs(a); return r.error ? 'ERROR' : [r.socket, r.lifeline, r.hostServices]; };
    check('args: socket only', args(['--socket', '/egress/e.sock']), ['/egress/e.sock', null, false]);
    check('args: all three', args(['--socket', '/egress/e.sock', '--lifeline', '/egress-life', '--host-services']), ['/egress/e.sock', '/egress-life', true]);
    check('args: none', args([]), 'ERROR');
    check('args: no socket', args(['--lifeline', '/x']), 'ERROR');
    check('args: an unknown option', args(['--socket', '/s', '--allow-everything']), 'ERROR');
    check('args: a positional argument', args(['/egress/e.sock']), 'ERROR');
    check('args: an option without its value', args(['--socket']), 'ERROR');
    check('args: an option given twice', args(['--socket', '/a', '--socket', '/b']), 'ERROR');
}

// ---------------------------------------------------------------------------
// The server, over real sockets
// ---------------------------------------------------------------------------

function listen(server, where) {
    return new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(where, () => resolve(server));
    });
}

// Send `chunks` to the proxy one after another, with a pause between them,
// and collect what comes back until the proxy closes or `until` matches.
function talk(port, chunks, until) {
    return new Promise((resolve) => {
        const c = net.connect(port, '127.0.0.1');
        let got = Buffer.alloc(0);
        let done = false;
        const finish = () => { if (!done) { done = true; c.destroy(); resolve(got.toString('latin1')); } };
        c.on('data', (d) => { got = Buffer.concat([got, d]); if (until && until.test(got.toString('latin1'))) finish(); });
        c.on('close', finish);
        c.on('error', finish);
        c.on('connect', () => {
            let i = 0;
            const next = () => {
                if (i >= chunks.length) return;
                c.write(Buffer.from(chunks[i++], 'latin1'));
                setTimeout(next, 30);
            };
            next();
        });
        setTimeout(finish, 5000);
    });
}

async function liveGroup() {
    // The "internet": one server, which says who it is and echoes.
    const upstreamSeen = [];
    const upstream = await listen(net.createServer((s) => {
        s.write('UPSTREAM-HELLO\n');
        s.on('data', (d) => { upstreamSeen.push(d.toString('latin1')); s.write('echo:' + d.toString('latin1')); });
        s.on('error', () => {});
    }), { port: 0, host: '127.0.0.1' });
    const upstreamPort = upstream.address().port;

    const names = {
        'good.example': ['93.184.216.34'],
        'slow.example': ['93.184.216.34'],
        'two.example': ['203.0.113.9', '93.184.216.34'],
        'mixed.example': ['93.184.216.34', '127.0.0.1'],
        'rebind.example': ['127.0.0.1'],
        'metadata.example': ['169.254.169.254'],
        'thishost.example': ['10.20.30.40'],
        'dead.example': ['198.51.100.7'],
        'bridge.example': ['172.18.0.1'],
        'both.example': ['93.184.216.34', '172.18.0.1'],
        'unsure.example': ['203.0.113.77'],
        'dual.example': ['2001:db8:5::1', '93.184.216.34'],
        // The address the kernel will not answer about, carried in an IPv6
        // one (NAT64's prefix).
        'carried.example': ['64:ff9b::cb00:714d'],
    };
    const lookups = [];
    const connects = [];
    const logs = [];
    // What the kernel is asked, in place of the kernel: the table must not
    // depend on the machine it runs on. 172.18.0.1 is on no interface in
    // HOST_INTERFACES, as an address on a bridge that is down is on none in
    // node's list, and the kernel still delivers to it. Loopback is always
    // this machine: that is how the proxy knows that asking works at all.
    const asked = [];
    const kernel = (address, cb) => {
        asked.push(address);
        process.nextTick(cb, address === '127.0.0.1' || address === '172.18.0.1' ? 'own'
            : address === '203.0.113.77' ? 'unknown' : 'other');
    };
    const make = (allowHost) => proxy.createProxy({
        allowHost,
        interfaces: () => HOST_INTERFACES,
        routesToSelf: kernel,
        log: (...a) => logs.push(a.join(' ')),
        lookup: (host, cb) => {
            lookups.push(host);
            if (!names[host]) { const e = new Error('nope'); e.code = 'ENOTFOUND'; return cb(e); }
            const answer = () => cb(null, names[host].map((address) => ({ address, family: address.includes(':') ? 6 : 4 })));
            // One name takes its time, as a real lookup does.
            if (host === 'slow.example') setTimeout(answer, 200); else answer();
        },
        // Every destination is the one upstream. What is recorded is what
        // the proxy asked for, which must be an address it has checked.
        connect: (port, address) => {
            connects.push(address + ':' + port);
            if (address === '203.0.113.9' || address === '198.51.100.7') {
                const s = new net.Socket();
                process.nextTick(() => s.destroy(Object.assign(new Error('refused'), { code: 'ECONNREFUSED' })));
                return s;
            }
            return net.connect(upstreamPort, '127.0.0.1');
        },
    });
    const server = await listen(make(false), { port: 0, host: '127.0.0.1' });
    const port = server.address().port;
    const status = (s) => s.split('\r\n')[0];
    const reset = () => { lookups.length = 0; connects.length = 0; logs.length = 0; upstreamSeen.length = 0; asked.length = 0; };

    // A name with both kinds of address: IPv4 is tried first, so that a
    // machine with an IPv6 address and no IPv6 way out does not wait out the
    // first of them at every connection.
    reset();
    await talk(port, ['CONNECT dual.example:443 HTTP/1.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: of a name with both kinds, the IPv4 address is tried first', connects, ['93.184.216.34:443']);

    // A client that connects and says nothing is not kept for ever.
    {
        const quick = await listen(proxy.createProxy({ headTimeoutMs: 200, interfaces: () => HOST_INTERFACES, routesToSelf: kernel }), { port: 0, host: '127.0.0.1' });
        const silent = net.connect(quick.address().port, '127.0.0.1');
        let closed = false;
        silent.on('close', () => { closed = true; });
        silent.on('error', () => {});
        const began = Date.now();
        while (!closed && Date.now() - began < 3000) await new Promise((r) => setTimeout(r, 20));
        check('live: a client that sends no request is hung up on', closed, true);
        silent.destroy();
        await new Promise((r) => quick.close(r));
    }

    // An answer reaches a client that is still sending, and reads only when
    // it has sent: one in the middle of an upload. What it sends is more
    // than the connection will hold, so unless the proxy goes on reading
    // (and dropping) it, the client is still writing when the proxy hangs
    // up, and the answer is lost with the connection.
    {
        let lost = 0;
        for (let round = 0; round < 3; round++) {
            const got405 = await new Promise((resolve) => {
                const c = net.connect(port, '127.0.0.1');
                let d = '';
                c.pause();
                c.on('data', (x) => { d += x.toString('latin1'); });
                c.on('error', () => {});
                c.on('close', () => resolve(d));
                c.write('POST /upload HTTP/1.1\r\nHost: x\r\n\r\n');
                c.write(Buffer.alloc(48 * 1024 * 1024, 0x41), () => c.resume());
            });
            if (!/^HTTP\/1\.1 405 /.test(got405)) lost++;
        }
        check('live: a refusal reaches a client that was still sending', lost, 0);
    }

    // A tunnel, end to end.
    reset();
    let got = await talk(port, ['CONNECT good.example:443 HTTP/1.1\r\nHost: good.example:443\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: a tunnel opens', status(got), 'HTTP/1.1 200 Connection established');
    check('live: and carries the upstream', /UPSTREAM-HELLO/.test(got), true);
    check('live: the name was looked up once', lookups, ['good.example']);
    check('live: the connection went to the checked address, not the name', connects, ['93.184.216.34:443']);

    // The request line in pieces: the first read is not the request.
    reset();
    got = await talk(port, ['CONN', 'ECT good.exa', 'mple:443 HTT', 'P/1.1\r', '\nHost: x\r\n', '\r', '\n'], /UPSTREAM-HELLO/);
    check('live: a request line split across reads', status(got), 'HTTP/1.1 200 Connection established');
    check('live: split, still one connection out', connects, ['93.184.216.34:443']);

    // Bytes sent with the request, before the answer, reach the upstream.
    reset();
    got = await talk(port, ['CONNECT good.example:443 HTTP/1.1\r\n\r\nEARLY-BYTES'], /echo:EARLY-BYTES/);
    check('live: pipelined bytes reach the upstream', /echo:EARLY-BYTES/.test(got), true);
    check('live: pipelined bytes arrive whole and once', upstreamSeen.join(''), 'EARLY-BYTES');

    // And bytes that arrive while the proxy is still resolving and
    // connecting are not lost either.
    reset();
    got = await talk(port, ['CONNECT slow.example:443 HTTP/1.1\r\n\r\n', 'LATE-', 'BYTES'], /echo:.*BYTES/);
    check('live: bytes sent while the name is being looked up are kept, in order', upstreamSeen.join(''), 'LATE-BYTES');

    // The headers are ignored and never come back.
    reset();
    got = await talk(port, ['CONNECT good.example:443 HTTP/1.1\r\nX-Secret: SENTINEL-HEADER\r\nHost: 127.0.0.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: a Host header naming loopback changes nothing', status(got), 'HTTP/1.1 200 Connection established');
    check('live: request headers are not echoed', /SENTINEL-HEADER/.test(got), false);
    check('live: request headers are not sent upstream', /SENTINEL-HEADER/.test(upstreamSeen.join('')), false);

    // An oversized header block closes the connection, and nothing is
    // looked up or connected to.
    reset();
    got = await talk(port, ['CONNECT good.example:443 HTTP/1.1\r\nX: ' + 'a'.repeat(9000)]);
    check('live: an oversized header block is refused', status(got), 'HTTP/1.1 431 Request Header Fields Too Large');
    check('live: oversized, nothing looked up', lookups, []);
    check('live: oversized, nothing connected', connects, []);

    // Plain http (D12): refused with a reason, without the request.
    reset();
    got = await talk(port, ['GET http://sentinel-host.example/SENTINEL-PATH HTTP/1.1\r\nHost: sentinel-host.example\r\n\r\n']);
    check('live: plain http is refused', status(got), 'HTTP/1.1 405 Method Not Allowed');
    check('live: the refusal says to use https', /https/.test(got), true);
    check('live: the refusal does not echo the request', /SENTINEL|sentinel/.test(got), false);
    check('live: plain http, nothing looked up', lookups, []);
    check('live: plain http is logged', logs.some((l) => /REFUSED/.test(l) && /not CONNECT/.test(l)), true);

    // Refusals. None of them makes a connection.
    const refusedCase = async (name, target, rule, wantLookup) => {
        reset();
        const g = await talk(port, ['CONNECT ' + target + ' HTTP/1.1\r\n\r\n']);
        check('live: ' + name + ' is refused', status(g), 'HTTP/1.1 403 Forbidden');
        check('live: ' + name + ', no connection made', connects, []);
        check('live: ' + name + ', looked up or not', lookups.length, wantLookup ? 1 : 0);
        check('live: ' + name + ', the log names the rule', logs.some((l) => l.indexOf('REFUSED') !== -1 && l.indexOf(rule) !== -1), true);
        return g;
    };
    await refusedCase('literal loopback', '127.0.0.1:22', 'loopback', false);
    await refusedCase('literal loopback, IPv6', '[::1]:22', 'loopback', false);
    await refusedCase('decimal loopback', '2130706433:22', 'loopback', false);
    await refusedCase('octal loopback', '0177.0.0.1:22', 'loopback', false);
    await refusedCase('hex loopback', '0x7f.1:22', 'loopback', false);
    await refusedCase('literal 0.0.0.0', '0.0.0.0:22', 'unspecified', false);
    await refusedCase('the metadata service', '169.254.169.254:80', 'link-local', false);
    await refusedCase('a name that resolves to loopback', 'rebind.example:443', 'loopback', true);
    await refusedCase('a name with one public and one loopback address', 'mixed.example:443', 'loopback', true);
    await refusedCase('a name that resolves to the metadata service', 'metadata.example:80', 'link-local', true);
    got = await refusedCase('this machine, by address', '10.20.30.40:5432', 'own-address', false);
    check('live: the refusal names the setting', /--sandbox-host-services/.test(got), true);
    await refusedCase('this machine, by name', 'thishost.example:5432', 'own-address', true);
    check('live: the log says how to allow it', logs.some((l) => /--sandbox-host-services/.test(l)), true);
    check('live: what the interface list settles, the kernel is not asked', asked.indexOf('10.20.30.40'), -1);

    // An address of this machine's that the interface list does not have:
    // node lists only interfaces that are up and running. The kernel knows.
    got = await refusedCase('an address on an interface that is down, by address', '172.18.0.1:5432', 'own-address', false);
    check('live: that refusal names the setting too', /--sandbox-host-services/.test(got), true);
    check('live: the kernel was asked about it', asked.indexOf('172.18.0.1') !== -1, true);
    await refusedCase('an address on an interface that is down, by name', 'bridge.example:5432', 'own-address', true);
    await refusedCase('a name with one public address and one on an interface that is down', 'both.example:443', 'own-address', true);
    // An answer that could not be had is not "somewhere else".
    reset();
    got = await talk(port, ['CONNECT unsure.example:443 HTTP/1.1\r\n\r\n']);
    check('live: an address the kernel would not answer about is refused', status(got), 'HTTP/1.1 403 Forbidden');
    check('live: and no connection is made', connects, []);
    // Nor is one about the IPv4 address that an IPv6 one carries.
    reset();
    got = await talk(port, ['CONNECT carried.example:443 HTTP/1.1\r\n\r\n']);
    check('live: no answer about the IPv4 address an IPv6 one carries is a refusal', [status(got), connects.length], ['HTTP/1.1 403 Forbidden', 0]);
    check('live: and the carried address was asked about', asked.indexOf('203.0.113.77') !== -1, true);
    // And an ordinary address is asked about, once, and let through.
    reset();
    got = await talk(port, ['CONNECT good.example:443 HTTP/1.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: a public address is asked about and connected to', [status(got), asked.filter((x) => x === '93.184.216.34').length],
        ['HTTP/1.1 200 Connection established', 1]);

    // Bad requests.
    for (const [name, target] of [['port 0', 'good.example:0'], ['port 65536', 'good.example:65536'], ['a name ending in a number', 'x.123:80']]) {
        reset();
        got = await talk(port, ['CONNECT ' + target + ' HTTP/1.1\r\n\r\n']);
        check('live: ' + name + ' is a bad request', status(got), 'HTTP/1.1 400 Bad Request');
        check('live: ' + name + ', nothing looked up', lookups, []);
    }

    // A name that does not resolve, and an upstream that does not answer.
    reset();
    got = await talk(port, ['CONNECT nowhere.example:443 HTTP/1.1\r\n\r\n']);
    check('live: an unknown name', status(got), 'HTTP/1.1 502 Bad Gateway');
    reset();
    got = await talk(port, ['CONNECT dead.example:443 HTTP/1.1\r\n\r\n']);
    check('live: an upstream that refuses', status(got), 'HTTP/1.1 502 Bad Gateway');
    reset();
    got = await talk(port, ['CONNECT two.example:443 HTTP/1.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: the second address is tried when the first fails', status(got), 'HTTP/1.1 200 Connection established');
    check('live: both were addresses the proxy had checked', connects, ['203.0.113.9:443', '93.184.216.34:443']);

    // With the setting, the machine's own addresses are reachable, and
    // loopback is still not.
    const open = await listen(make(true), { port: 0, host: '127.0.0.1' });
    const openPort = open.address().port;
    reset();
    got = await talk(openPort, ['CONNECT 10.20.30.40:5432 HTTP/1.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: with host services, this machine by address', status(got), 'HTTP/1.1 200 Connection established');
    reset();
    got = await talk(openPort, ['CONNECT thishost.example:5432 HTTP/1.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: with host services, this machine by name', status(got), 'HTTP/1.1 200 Connection established');
    reset();
    got = await talk(openPort, ['CONNECT 172.18.0.1:5432 HTTP/1.1\r\n\r\n'], /UPSTREAM-HELLO/);
    check('live: with host services, an address on an interface that is down', status(got), 'HTTP/1.1 200 Connection established');
    check('live: with host services, the kernel is asked nothing', asked, []);
    reset();
    got = await talk(openPort, ['CONNECT 127.0.0.1:5432 HTTP/1.1\r\n\r\n']);
    check('live: with host services, loopback is still refused', status(got), 'HTTP/1.1 403 Forbidden');
    reset();
    got = await talk(openPort, ['CONNECT rebind.example:5432 HTTP/1.1\r\n\r\n']);
    check('live: with host services, a name for loopback is still refused', status(got), 'HTTP/1.1 403 Forbidden');

    // The kernel is asked about an IPv4 address inside an IPv6 one, too.
    reset();
    got = await talk(port, ['CONNECT [64:ff9b::172.18.0.1]:5432 HTTP/1.1\r\n\r\n']);
    check('live: an address on an interface that is down, through NAT64', status(got), 'HTTP/1.1 403 Forbidden');
    check('live: and no connection was made to it', connects, []);

    // An interface list that cannot be read is not "no addresses": nothing
    // can be told apart from this machine, so nothing is let through.
    const blind = await listen(proxy.createProxy({
        allowHost: false, log: (...a) => logs.push(a.join(' ')),
        routesToSelf: kernel,
        interfaces: () => { throw new Error('uv_interface_addresses'); },
        lookup: (host, cb) => cb(null, [{ address: '93.184.216.34', family: 4 }]),
        connect: (p, address) => { connects.push(address + ':' + p); return net.connect(upstreamPort, '127.0.0.1'); },
    }), { port: 0, host: '127.0.0.1' });
    reset();
    got = await talk(blind.address().port, ['CONNECT good.example:443 HTTP/1.1\r\n\r\n']);
    check('live: with no interface list, a public address is refused too', status(got), 'HTTP/1.1 403 Forbidden');
    check('live: with no interface list, no connection made', connects, []);

    // The same when the kernel cannot be asked: one that does not know
    // loopback for its own knows nothing, and its "somewhere else" about a
    // public address lets nothing through.
    const deaf = await listen(proxy.createProxy({
        allowHost: false, log: (...a) => logs.push(a.join(' ')),
        interfaces: () => HOST_INTERFACES,
        routesToSelf: (address, cb) => process.nextTick(cb, 'other'),
        lookup: (host, cb) => cb(null, [{ address: '93.184.216.34', family: 4 }]),
        connect: (p, address) => { connects.push(address + ':' + p); return net.connect(upstreamPort, '127.0.0.1'); },
    }), { port: 0, host: '127.0.0.1' });
    reset();
    got = await talk(deaf.address().port, ['CONNECT good.example:443 HTTP/1.1\r\n\r\n']);
    check('live: with a kernel that cannot be asked, a public address is refused too', status(got), 'HTTP/1.1 403 Forbidden');
    check('live: with a kernel that cannot be asked, no connection made', connects, []);

    server.close(); open.close(); blind.close(); deaf.close(); upstream.close();
}

// ---------------------------------------------------------------------------
// The kernel itself, asked for real: which addresses are this machine's
// ---------------------------------------------------------------------------

const ask = (address) => new Promise((resolve) => proxy.routesToSelf(address, resolve));

// Run inside a network namespace of its own (see routeGroup), where there is
// an interface that was never brought up, with an address, and a server
// listening on every address. This is the case the interface list misses.
async function downInterfaceCase(address) {
    const listed = Object.values(os.networkInterfaces()).some((l) => (l || []).some((e) => e.address === address));
    check('route: node does not list an address on an interface that is down', listed, false);
    check('route: the kernel says it is this machine\'s', await ask(address), 'own');
    check('route: and that an address beside it is not', await ask('10.96.0.11'), 'other');

    // A second address in one subnet, and a range made local with a source of
    // its own: the kernel would send to either from another of the machine's
    // addresses, which looks like "not this machine" and is not.
    check('route: a second address in the same subnet is this machine\'s', await ask('10.98.0.6'), 'own');
    check('route: and the first', await ask('10.98.0.5'), 'own');
    check('route: a neighbour in that subnet is not', await ask('10.98.0.7'), 'other');
    check('route: an address in a range routed to this machine is its own', await ask('10.55.1.1'), 'own');
    // The same under IPv6, where the kernel answers "from ::1" and lets no
    // socket be bound in the range: both of the other questions said "not
    // this machine".
    const local6 = require('child_process').spawnSync('ip', ['-6', 'route', 'show', 'table', 'local'], { encoding: 'utf8' }).stdout || '';
    if (/2001:db8:77::\/64/.test(local6)) {
        const addrs6 = require('child_process').spawnSync('ip', ['-6', 'addr', 'show', 'dev', 'sbxup'], { encoding: 'utf8' }).stdout || '';
        check('route: the machine has an IPv6 address of its own to send from here', /2001:db8:1::40/.test(addrs6), true);
        check('route: an IPv6 address in a range routed to this machine is its own', await ask('2001:db8:77::5'), 'own');
        check('route: and one outside the range is not', await ask('2001:db8:99::5'), 'other');
        check('route: the machine\'s own IPv6 address is its own', await ask('2001:db8:1::40'), 'own');
    } else {
        console.log('note: no IPv6 range could be routed to this machine here; that case was not tried');
    }

    const seen = [];
    const service = await listen(net.createServer((c) => { seen.push(1); c.end('SERVICE-HELLO'); }), { port: 0, host: '0.0.0.0' });
    const target = address + ':' + service.address().port;
    const closed = await listen(proxy.createProxy({ allowHost: false }), { port: 0, host: '127.0.0.1' });
    const second = await talk(closed.address().port, ['CONNECT 10.98.0.6:' + service.address().port + ' HTTP/1.1\r\n\r\n']);
    check('route: the proxy refuses a service on the second address', second.split('\r\n')[0], 'HTTP/1.1 403 Forbidden');
    let got = await talk(closed.address().port, ['CONNECT ' + target + ' HTTP/1.1\r\n\r\n']);
    check('route: the proxy refuses a service on that address', got.split('\r\n')[0], 'HTTP/1.1 403 Forbidden');
    check('route: and names the setting', /--sandbox-host-services/.test(got), true);
    check('route: and the service saw nothing', seen.length, 0);
    const opened = await listen(proxy.createProxy({ allowHost: true }), { port: 0, host: '127.0.0.1' });
    got = await talk(opened.address().port, ['CONNECT ' + target + ' HTTP/1.1\r\n\r\n'], /SERVICE-HELLO/);
    check('route: with host services the same service is reached, so the refusal was the rule', got.split('\r\n')[0],
        'HTTP/1.1 200 Connection established');
    service.close(); closed.close(); opened.close();
}

// The same machine, set to let a program bind any address at all. There the
// second question is answered "yes" for every address, and has to count for
// nothing, or everything would be this machine.
async function nonlocalCase() {
    check('route: with ip_nonlocal_bind, somebody else\'s address is not this machine\'s', await ask('10.98.0.7'), 'other');
    check('route: with ip_nonlocal_bind, this machine\'s still is', await ask('10.96.0.10'), 'own');
}

async function routeGroup() {
    const { execFileSync, spawnSync } = require('child_process');
    check('route: loopback is this machine', await ask('127.0.0.1'), 'own');
    check('route: an address reserved for documentation is not', await ask('192.0.2.1'), 'other');
    check('route: what is not an address has no answer', await ask('not-an-address'), 'unknown');
    // A failure of the question itself comes to connect()'s callback. Left
    // unread there, it was taken for "from elsewhere", which lets through.
    {
        const dgram = require('dgram');
        const real = dgram.createSocket;
        // The second question, a bind, answers "not this machine's" here, so
        // that the first one's answer is what decides.
        dgram.createSocket = () => ({
            on(ev, fn) { if (ev === 'error') this.failed = fn; }, close() {}, address() { return { address: '0.0.0.0' }; },
            connect(port, address, cb) { const e = new Error('refused'); e.code = 'EPERM'; process.nextTick(cb, e); },
            bind() { const e = new Error('not here'); e.code = 'EADDRNOTAVAIL'; process.nextTick(() => this.failed(e)); },
        });
        try { check('route: a question the kernel will not answer has no answer', await ask('198.51.100.7'), 'unknown'); }
        finally { dgram.createSocket = real; }
        // A destination under a blackhole route: the kernel's answer to the
        // first question is EINVAL, which is "nowhere", and the other two
        // questions decide. Taken for no answer, a name with one such
        // address among its own was refused whole.
        dgram.createSocket = () => ({
            on(ev, fn) { if (ev === 'error') this.failed = fn; }, close() {}, address() { return { address: '0.0.0.0' }; },
            connect(port, address, cb) { const e = new Error('blackhole'); e.code = 'EINVAL'; process.nextTick(cb, e); },
            bind() { const e = new Error('not here'); e.code = 'EADDRNOTAVAIL'; process.nextTick(() => this.failed(e)); },
        });
        try { check('route: a destination under a blackhole route is elsewhere', await ask('198.51.100.7'), 'other'); }
        finally { dgram.createSocket = real; }
        // For an IPv6 address the third question is the kernel's list of
        // routes, and one that is there and cannot be read is no answer.
        {
            const fs = require('fs');
            const realRead = fs.readFileSync;
            dgram.createSocket = () => ({
                on(ev, fn) { if (ev === 'error') this.failed = fn; }, close() {}, address() { return { address: '2001:db8:1::1' }; },
                connect(port, address, cb) { process.nextTick(cb); },
                bind() { const e = new Error('not here'); e.code = 'EADDRNOTAVAIL'; process.nextTick(() => this.failed(e)); },
            });
            fs.readFileSync = (file, ...rest) => {
                if (file === '/proc/net/ipv6_route') throw Object.assign(new Error('closed'), { code: 'EACCES' });
                return realRead(file, ...rest);
            };
            try { check('route: an IPv6 route list that cannot be read is no answer', await ask('2001:db8:66::9'), 'unknown'); }
            finally { dgram.createSocket = real; fs.readFileSync = realRead; }
        }
        // The first question answered ("from elsewhere"), and the second,
        // the bind, failed for a reason that says nothing: no answer either.
        dgram.createSocket = () => ({
            on(ev, fn) { if (ev === 'error') this.failed = fn; }, close() {}, address() { return { address: '203.0.113.50' }; },
            connect(port, address, cb) { process.nextTick(cb); },
            bind() { const e = new Error('no'); e.code = 'EPERM'; process.nextTick(() => this.failed(e)); },
        });
        try { check('route: a bind that fails for no telling reason is no answer', await ask('198.51.100.7'), 'unknown'); }
        finally { dgram.createSocket = real; }
        // A destination the kernel would send to from loopback is this
        // machine, whatever its address and whatever a bind would say:
        // nothing that leaves from 127.0.0.1 or ::1 leaves the machine.
        for (const from of ['127.0.0.1', '::1']) {
            dgram.createSocket = () => ({
                on() {}, close() {}, address() { return { address: from }; },
                connect(port, address, cb) { process.nextTick(cb); },
                bind() { const e = new Error('no'); e.code = 'EADDRNOTAVAIL'; process.nextTick(() => this.failed && this.failed(e)); },
            });
            try { check('route: what would be sent to from ' + from + ' is this machine', await ask(from === '::1' ? '2001:db8:66::9' : '198.51.100.7'), 'own'); }
            finally { dgram.createSocket = real; }
        }
    }
    // The kernel's own list of IPv6 routes, read as text.
    {
        const a = (s) => proxy.parseAddress(s);
        const line = (dest, bits, flags) => dest + ' ' + bits + ' 00000000000000000000000000000000 00 00000000000000000000000000000000 00000000 00000001 00000000 ' + flags + '       lo\n';
        const list = line('20010db8007700000000000000000000', '40', '80200001') + line('20010db8009900000000000000000000', '40', '00000001') +
            line('20010db800aa00000000000000000000', '2f', '80200001');
        const from = () => list;
        check('routes6: an address in a local range', proxy.localRoute6(a('2001:db8:77::5'), from), 'yes');
        check('routes6: one in a range that is routed and not local', proxy.localRoute6(a('2001:db8:99::5'), from), 'no');
        check('routes6: one in no range', proxy.localRoute6(a('2001:db8:55::5'), from), 'no');
        check('routes6: a prefix that ends inside a byte, inside', proxy.localRoute6(a('2001:db8:ab::1'), from), 'yes');
        check('routes6: and outside', proxy.localRoute6(a('2001:db8:a8::1'), from), 'no');
        // A transparent proxy's local route to everything, in a table of
        // its own, makes no address the machine's: every name with an IPv6
        // address was refused on such a machine.
        const tproxy = () => line('00000000000000000000000000000000', '00', '80200001') + list;
        check('routes6: a local route to everything names no address', proxy.localRoute6(a('2606:4700:4700::1111'), tproxy), 'no');
        check('routes6: and a local range beside it is still local', proxy.localRoute6(a('2001:db8:77::5'), tproxy), 'yes');
        check('routes6: no list is no IPv6', proxy.localRoute6(a('2001:db8:77::5'), () => { throw Object.assign(new Error('x'), { code: 'ENOENT' }); }), 'no');
        check('routes6: a list that cannot be read is no answer', proxy.localRoute6(a('2001:db8:77::5'), () => { throw Object.assign(new Error('x'), { code: 'EACCES' }); }), 'unknown');
        check('order: IPv4 first, each kind as it came', proxy.v4First(['2001:db8::1', '192.0.2.1', '2001:db8::2', '192.0.2.2']),
            ['192.0.2.1', '192.0.2.2', '2001:db8::1', '2001:db8::2']);
    }
    // The proxy only ever runs on Linux, and the rest is about Linux.
    if (process.platform !== 'linux') { console.log('note: not Linux; the interface that is down was not tried'); return; }
    // Every IPv4 address node does list is one the kernel agrees about.
    for (const list of Object.values(os.networkInterfaces())) {
        for (const e of list || []) {
            if (e.internal || e.address.indexOf(':') !== -1) continue;
            check('route: ' + e.address + ', which node lists, is this machine', await ask(e.address), 'own');
        }
    }

    // On this machine as it is: every IPv4 address the kernel has that node
    // left out. A docker bridge with no container on it is the usual one.
    let hostCases = 0;
    try {
        const listed = new Set();
        for (const list of Object.values(os.networkInterfaces())) for (const e of list || []) listed.add(e.address);
        const out = execFileSync('ip', ['-o', '-4', 'addr', 'show'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
        for (const line of out.split('\n')) {
            const m = /\binet (\d+\.\d+\.\d+\.\d+)\//.exec(line);
            if (!m || listed.has(m[1])) continue;
            hostCases++;
            check('route: ' + m[1] + ', on an interface node leaves out, is this machine', await ask(m[1]), 'own');
        }
    } catch (e) { /* no `ip` here */ }
    console.log('note: addresses on this machine that node leaves out: ' + hostCases);

    // And one made for the purpose, where a namespace may be made.
    // As root, a network namespace alone. With a user namespace as well,
    // root is root only over files whose owner is mapped into it, and the
    // owner of this file is not: node could not read the table it was
    // started for, which is how CI's first run of this group failed.
    const NS = process.getuid && process.getuid() === 0 ? ['-n'] : ['-Urn'];
    // What the checks inside said, when they said nothing that counts.
    const said = (r) => 'status ' + r.status + (r.stderr ? ': ' + String(r.stderr).trim().split('\n').slice(-3).join(' | ') : '');
    const setup = 'ip link set lo up && ip link add sbxdown type dummy && ip addr add 10.96.0.10/32 dev sbxdown' +
        ' && ip addr add 10.98.0.5/24 dev sbxdown && ip addr add 10.98.0.6/24 dev sbxdown' +
        ' && ip route add local 10.55.0.0/16 dev lo src 10.98.0.5' +
        ' && { ip -6 route add local 2001:db8:77::/64 dev lo 2>/dev/null || true; }' +
        // And an address of the machine's own to send from. With one, the
        // kernel no longer answers "from ::1" for the range above.
        ' && { { ip link add sbxup type dummy && ip link set sbxup up && ip -6 addr add 2001:db8:1::40/64 dev sbxup nodad; } 2>/dev/null || true; }';
    if (spawnSync('unshare', [...NS, 'sh', '-c', setup], { stdio: 'ignore' }).status !== 0) {
        console.log('note: no network namespace can be made here; the proxy against an interface that is down was not tried');
        // Where it is asked for, that is a failure and not a note: a passing
        // test's notes are read by nobody, and without this group nothing
        // holds the questions the proxy asks the kernel.
        if (process.env.SANDBOX_REQUIRE_NETNS) check('route: a network namespace can be made here (SANDBOX_REQUIRE_NETNS)', false, true);
        return;
    }
    const inside = spawnSync('unshare', [...NS, 'sh', '-c', setup + ' && exec "$0" "$1" route-inside', process.execPath, __filename],
        { encoding: 'utf8', timeout: 30000 });
    process.stdout.write(inside.stdout || '');
    const m = /^(\d+) checks, (\d+) failed$/m.exec(inside.stdout || '');
    if (!m) console.log('note: inside the namespace: ' + said(inside));
    check('route: the checks inside the namespace ran', !!m && Number(m[1]) > 0, true);
    if (m) { ran += Number(m[1]); failed += Number(m[2]); }
    console.log('note: the proxy was run against an interface that is down');

    const nonlocal = setup + ' && echo 1 > /proc/sys/net/ipv4/ip_nonlocal_bind';
    if (spawnSync('unshare', [...NS, 'sh', '-c', nonlocal], { stdio: 'ignore' }).status !== 0) {
        console.log('note: ip_nonlocal_bind cannot be set here, and was not tried');
        return;
    }
    const any = spawnSync('unshare', [...NS, 'sh', '-c', nonlocal + ' && exec "$0" "$1" route-nonlocal', process.execPath, __filename],
        { encoding: 'utf8', timeout: 30000 });
    process.stdout.write(any.stdout || '');
    const a = /^(\d+) checks, (\d+) failed$/m.exec(any.stdout || '');
    if (!a) console.log('note: with ip_nonlocal_bind: ' + said(any));
    check('route: the checks with ip_nonlocal_bind ran', !!a && Number(a[1]) > 0, true);
    if (a) { ran += Number(a[1]); failed += Number(a[2]); }
}

// ---------------------------------------------------------------------------
// The socket, the ready marker and the lifeline: the program itself
// ---------------------------------------------------------------------------

async function socketGroup() {
    const { spawn, execFileSync } = require('child_process');
    // A unix socket's path is limited to about a hundred bytes, and a test
    // directory under macOS's TMPDIR is longer than that.
    const dir = fs.mkdtempSync(path.join(fs.existsSync('/tmp') ? '/tmp' : os.tmpdir(), 'sbxp.'));
    const script = path.join(__dirname, '..', '..', 'src', 'assets', 'egress-proxy.js');
    const sock = path.join(dir, 'e.sock');
    const life = path.join(dir, 'life');
    const wait = (ms) => new Promise((r) => setTimeout(r, ms));
    const until = async (f) => { for (let i = 0; i < 100 && !f(); i++) await wait(50); return f(); };
    try {
        execFileSync('mkfifo', [life]);
        // Held open for reading and writing, as the launcher holds it.
        const holder = fs.openSync(life, fs.constants.O_RDWR);
        let err = '';
        const child = track(spawn(process.execPath, [script, '--socket', sock, '--lifeline', life], { stdio: ['ignore', 'ignore', 'pipe'] }));
        child.stderr.on('data', (d) => { err += d; });
        let exit = null;
        child.on('exit', (code, signal) => { exit = signal || code; });

        check('socket: the ready marker appears', await until(() => fs.existsSync(path.join(dir, 'ready'))), true);
        check('socket: it is a socket', fs.existsSync(sock) && fs.statSync(sock).isSocket(), true);
        check('socket: only its owner may connect', fs.statSync(sock).mode & 0o777, 0o600);
        const answer = await new Promise((resolve) => {
            const c = net.connect(sock);
            let got = '';
            c.on('connect', () => c.write('GET / HTTP/1.1\r\n\r\n'));
            c.on('data', (d) => { got += d; });
            c.on('close', () => resolve(got.split('\r\n')[0]));
            c.on('error', (e) => resolve('ERR ' + e.code));
        });
        check('socket: it answers there', answer, 'HTTP/1.1 405 Method Not Allowed');
        check('socket: it is still running while the lifeline is held', exit, null);

        fs.closeSync(holder);
        check('socket: it exits when the lifeline closes', await until(() => exit !== null), true);
        check('socket: with status 0', exit, 0);
        check('socket: and says why', /lifeline/.test(err), true);

        // The lifeline is held before the proxy says it is ready. A launcher
        // that goes away the instant it sees `ready` must still end the
        // proxy; one that opened the fifo only afterwards would wait for a
        // writer for ever. Many times, because it was a race.
        for (let round = 0; round < 15; round++) {
            fs.rmSync(path.join(dir, 'ready'), { force: true });
            const h = fs.openSync(life, fs.constants.O_RDWR);
            const p = track(spawn(process.execPath, [script, '--socket', sock, '--lifeline', life], { stdio: 'ignore' }));
            let code = null;
            p.on('exit', (c, sig) => { code = sig || c; });
            // As tight as it can be made: watch for the file, close at once.
            while (!fs.existsSync(path.join(dir, 'ready')) && code === null) await wait(1);
            fs.closeSync(h);
            const ended = await until(() => code !== null);
            if (!ended) p.kill('SIGKILL');
            check('socket: closing the lifeline the moment it is ready ends it (round ' + round + ')', [ended, code], [true, 0]);
            if (!ended) break;
        }

        // A lifeline nobody holds: the launcher is already gone. The proxy
        // ends at once, and does not wait for a writer that will never come.
        fs.rmSync(path.join(dir, 'ready'), { force: true });
        const orphan = track(spawn(process.execPath, [script, '--socket', sock, '--lifeline', life], { stdio: 'ignore' }));
        let orphanExit = null;
        orphan.on('exit', (c, sig) => { orphanExit = sig || c; });
        const orphanEnded = await until(() => orphanExit !== null);
        if (!orphanEnded) orphan.kill('SIGKILL');
        check('socket: with nobody holding the lifeline it ends at once', [orphanEnded, orphanExit], [true, 0]);
        // And without saying it is ready on the way: a launcher's stand-in
        // that looks for the marker must not find a proxy that is leaving.
        check('socket: and it never said it was ready', fs.existsSync(path.join(dir, 'ready')), false);

        // And a lifeline that is not a fifo is a mistake, said as one.
        fs.writeFileSync(path.join(dir, 'plain'), '');
        const wrong = track(spawn(process.execPath, [script, '--socket', path.join(dir, 'w.sock'), '--lifeline', path.join(dir, 'plain')], { stdio: 'ignore' }));
        let wrongExit = null;
        wrong.on('exit', (code, signal) => { wrongExit = signal || code; });
        await until(() => wrongExit !== null);
        check('socket: a lifeline that is not a fifo is exit 1', wrongExit, 1);
        check('socket: and nothing listens', fs.existsSync(path.join(dir, 'w.sock')), false);

        // Ready is said by a proxy that is listening, and by no other: the
        // launcher takes the marker for a socket it can hand to a session,
        // and tries the next place when there is none. Some other kind of
        // file at the socket's path is not removed, and is no socket.
        {
            const taken = path.join(dir, 'taken');
            fs.mkdirSync(taken);
            fs.writeFileSync(path.join(taken, 'e.sock'), 'not a socket');
            const p = track(spawn(process.execPath, [script, '--socket', path.join(taken, 'e.sock')], { stdio: 'ignore' }));
            let code = null;
            p.on('exit', (c, signal) => { code = signal || c; });
            await until(() => code !== null);
            check('socket: a path that cannot be listened on is exit 1', code, 1);
            check('socket: and it never said it was ready there', fs.existsSync(path.join(taken, 'ready')), false);
            check('socket: and the file that was at the path is as it was', fs.readFileSync(path.join(taken, 'e.sock'), 'latin1'), 'not a socket');
        }

        // An option it does not know stops it before it listens.
        const bad = track(spawn(process.execPath, [script, '--socket', path.join(dir, 'b.sock'), '--no-such-option'], { stdio: ['ignore', 'ignore', 'pipe'] }));
        let badErr = '';
        bad.stderr.on('data', (d) => { badErr += d; });
        let badExit = null;
        bad.on('exit', (code, signal) => { badExit = signal || code; });
        await until(() => badExit !== null);
        check('socket: an unknown option is exit 64', badExit, 64);
        check('socket: and names the option', /--no-such-option/.test(badErr), true);
        check('socket: and nothing listens', fs.existsSync(path.join(dir, 'b.sock')), false);

        // The relay: TCP on loopback to the socket.
        fs.rmSync(path.join(dir, 'ready'), { force: true });
        const holder2 = fs.openSync(life, fs.constants.O_RDWR);
        const child2 = track(spawn(process.execPath, [script, '--socket', sock, '--lifeline', life], { stdio: 'ignore' }));
        await until(() => fs.existsSync(path.join(dir, 'ready')));
        const relayScript = path.join(__dirname, '..', '..', 'src', 'assets', 'egress-relay.js');
        const free = await listen(net.createServer(), { port: 0, host: '127.0.0.1' });
        const relayPort = free.address().port;
        await new Promise((r) => free.close(r));
        const relay = track(spawn(process.execPath, [relayScript, sock, String(relayPort)], { stdio: 'ignore' }));
        const viaRelay = async () => new Promise((resolve) => {
            const c = net.connect(relayPort, '127.0.0.1');
            let got = '';
            c.on('connect', () => c.write('GET / HTTP/1.1\r\n\r\n'));
            c.on('data', (d) => { got += d; });
            c.on('close', () => resolve(got.split('\r\n')[0]));
            c.on('error', () => resolve(''));
        });
        let relayed = '';
        await until(() => { viaRelay().then((a) => { relayed = relayed || a; }); return relayed !== ''; });
        check('socket: the relay carries a connection to the proxy', relayed, 'HTTP/1.1 405 Method Not Allowed');
        // Ctrl-C in the terminal reaches the relay as it reaches the agent.
        // A session that survives it must still have a way out.
        relay.kill('SIGINT'); relay.kill('SIGQUIT');
        await new Promise((r) => setTimeout(r, 300));
        let afterInt = '';
        await until(() => { viaRelay().then((a) => { afterInt = afterInt || a; }, () => { afterInt = afterInt || 'gone'; }); return afterInt !== ''; });
        check('socket: the relay is still there after an interrupt', afterInt, 'HTTP/1.1 405 Method Not Allowed');
        relay.kill(); fs.closeSync(holder2);
        let exit2 = null;
        child2.on('exit', (code, signal) => { exit2 = signal || code; });
        check('socket: that proxy ends with its lifeline too', [await until(() => exit2 !== null), exit2], [true, 0]);
    } finally {
        fs.rmSync(dir, { recursive: true, force: true });
    }
}

(async () => {
    const group = process.argv[2];
    if (group === 'parser') parserGroup();
    else if (group === 'policy') policyGroup();
    else if (group === 'live') await liveGroup();
    else if (group === 'socket') await socketGroup();
    else if (group === 'route') await routeGroup();
    else if (group === 'route-inside') await downInterfaceCase('10.96.0.10');
    else if (group === 'route-nonlocal') await nonlocalCase();
    else { console.log('usage: egress-proxy-table.js parser|policy|live|socket|route'); process.exit(64); }
    clearTimeout(watchdog);
    console.log(ran + ' checks, ' + failed + ' failed');
    process.exit(failed ? 1 : 0);
})().catch((e) => { console.log('FAIL the table itself threw: ' + (e && e.stack || e)); process.exit(1); });
