'use strict';
// node --test tests/
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const bridge = require('../native-host/bridge.js');
const BRIDGE = path.join(__dirname, '..', 'native-host', 'bridge.js');

function framed(obj) {
  return bridge.frame(JSON.stringify(obj));
}

// Collect length-prefixed messages from a stream.
function reader(stream) {
  const msgs = [];
  let waiters = [];
  stream.on('data', bridge.chromeReader((json) => {
    msgs.push(JSON.parse(json));
    waiters.forEach((w) => w());
    waiters = [];
  }));
  return async (n) => {
    while (msgs.length < n) await new Promise((r) => waiters.push(r));
    return msgs.slice(0, n);
  };
}

// A stand-in for Granola's socket, framed like its handleConnection: it sends
// a status line on connect and answers each line.
function fakeApp(sockPath) {
  const got = [];
  const server = net.createServer((c) => {
    c.write(JSON.stringify({ type: 'granola:status', connected: true }) + '\n');
    let buf = '';
    c.on('data', (d) => {
      buf += d;
      let n;
      while ((n = buf.indexOf('\n')) !== -1) {
        const msg = JSON.parse(buf.slice(0, n));
        buf = buf.slice(n + 1);
        got.push(msg);
        c.write(JSON.stringify({ type: 'echo', of: msg.type }) + '\n');
      }
    });
  });
  // Granola chmods its socket to 0600 right after listening; do the same.
  return new Promise((r) => server.listen(sockPath, () => { fs.chmodSync(sockPath, 0o600); r({ server, got }); }));
}

function sandboxHome() {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'granola-host-'));
  const sock = bridge.socketPath(home);
  fs.rmSync(sock, { force: true });
  return { home, sock };
}

test('socket path matches Granola: sha256($HOME), first 12 hex digits', () => {
  const id = crypto.createHash('sha256').update('/home/me').digest('hex').slice(0, 12);
  assert.equal(bridge.socketPath('/home/me'), `/tmp/granola-chrome-extension-${id}.sock`);
});

test('Chrome frames are split however the bytes arrive', () => {
  const got = [];
  const read = bridge.chromeReader((m) => got.push(m));
  const bytes = Buffer.concat([framed({ a: 1 }), framed({ b: 'é' })]);
  for (const b of bytes) read(Buffer.from([b]));
  assert.deepEqual(got.map((m) => JSON.parse(m)), [{ a: 1 }, { b: 'é' }]);
  const bad = Buffer.alloc(4); bad.writeUInt32LE(64 * 1024 * 1024 + 1);
  assert.throws(() => read(bad), /invalid frame length/);
});

test('relays both ways, and queues messages sent before Granola is up', async (t) => {
  const { home, sock } = sandboxHome();
  const host = spawn(process.execPath, [BRIDGE], { env: { ...process.env, HOME: home }, stdio: ['pipe', 'pipe', 'inherit'] });
  t.after(() => { host.kill(); fs.rmSync(sock, { force: true }); fs.rmSync(home, { recursive: true, force: true }); });
  const next = reader(host.stdout);

  // Sent while no socket exists yet: the host retries every 1.5 s.
  host.stdin.write(framed({ type: 'early' }));
  await new Promise((r) => setTimeout(r, 500));
  const { server, got } = await fakeApp(sock);
  t.after(() => server.close());

  host.stdin.write(framed({ type: 'hello', text: 'a\nb' }));
  const msgs = await next(3);
  assert.deepEqual(msgs, [
    { type: 'granola:status', connected: true },
    { type: 'echo', of: 'early' },
    { type: 'echo', of: 'hello' },
  ]);
  assert.deepEqual(got, [{ type: 'early' }, { type: 'hello', text: 'a\nb' }]);
});

test('exits when Chrome closes stdin', async (t) => {
  const { home } = sandboxHome();
  const host = spawn(process.execPath, [BRIDGE], { env: { ...process.env, HOME: home }, stdio: ['pipe', 'ignore', 'inherit'] });
  host.stdin.end();
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  const code = await new Promise((r) => host.on('exit', r));
  assert.equal(code, 0);
});

test('exits when Granola closes the connection, so the extension shows it disconnected', async (t) => {
  const { home, sock } = sandboxHome();
  const { server } = await fakeApp(sock);
  const conns = [];
  server.on('connection', (c) => conns.push(c));
  const host = spawn(process.execPath, [BRIDGE], { env: { ...process.env, HOME: home }, stdio: ['pipe', 'pipe', 'ignore'] });
  t.after(() => { host.kill(); server.close(); fs.rmSync(sock, { force: true }); fs.rmSync(home, { recursive: true, force: true }); });
  const next = reader(host.stdout);
  assert.deepEqual(await next(1), [{ type: 'granola:status', connected: true }]);
  const exited = new Promise((r) => host.on('exit', r));
  conns.forEach((c) => c.destroy());
  assert.equal(await exited, 0);
});

// Fake lstat results for checkSocket.
function fakeStat({ socket = false, dir = false, uid = 1000, mode = 0o600, ino = 1 }) {
  return { isSocket: () => socket, isDirectory: () => dir, uid, mode, ino, dev: 1 };
}
function lstatOf(sock, parent) {
  return (p) => (p === '/tmp/x.sock' ? fakeStat({ socket: true, ...sock }) : fakeStat({ dir: true, ...parent }));
}

test('checkSocket trusts only our own socket in a safe directory', () => {
  const ok = { lstat: lstatOf({}, { uid: 0, mode: 0o41777 }), uid: 1000 };
  assert.doesNotThrow(() => bridge.checkSocket('/tmp/x.sock', ok));
  const bad = [
    [lstatOf({ uid: 1001 }, { uid: 0, mode: 0o41777 }), /belongs to uid 1001/],          // squatted by another user
    [lstatOf({ mode: 0o140666 }, { uid: 0, mode: 0o41777 }), /writable by group or others/],
    [lstatOf({ mode: 0o140620 }, { uid: 0, mode: 0o41777 }), /writable by group or others/],
    [lstatOf({ socket: false }, { uid: 0, mode: 0o41777 }), /not a socket/],
    [lstatOf({}, { uid: 0, mode: 0o40777 }), /writable by others and not sticky/],
    [lstatOf({}, { uid: 1001, mode: 0o40700 }), /belongs to uid 1001/],
  ];
  for (const [lstat, why] of bad) assert.throws(() => bridge.checkSocket('/tmp/x.sock', { lstat, uid: 1000 }), why);
});

// A squatted socket: right path, but writable by everyone. The host must not
// connect, and must say why.
async function refusesSquat(t, prepare) {
  const { home, sock } = sandboxHome();
  const { server, got } = await fakeApp(sock);
  let clients = 0;
  server.on('connection', () => { clients++; });
  prepare(sock);
  const host = spawn(process.execPath, [BRIDGE], { env: { ...process.env, HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
  t.after(() => { host.kill(); server.close(); fs.rmSync(sock, { force: true }); fs.rmSync(home, { recursive: true, force: true }); });
  let stderr = '';
  host.stderr.on('data', (d) => { stderr += d; });
  host.stdin.write(framed({ type: 'secret' }));
  await new Promise((r) => setTimeout(r, 2000));
  assert.equal(clients, 0);
  assert.deepEqual(got, []);
  return stderr;
}

test('refuses a socket writable by group or others', async (t) => {
  const stderr = await refusesSquat(t, (sock) => fs.chmodSync(sock, 0o666));
  assert.match(stderr, /not connecting: .* is writable by group or others/);
});

test('refuses a path that is not a socket', async (t) => {
  const { home, sock } = sandboxHome();
  fs.writeFileSync(sock, '');
  const host = spawn(process.execPath, [BRIDGE], { env: { ...process.env, HOME: home }, stdio: ['pipe', 'pipe', 'pipe'] });
  t.after(() => { host.kill(); fs.rmSync(sock, { force: true }); fs.rmSync(home, { recursive: true, force: true }); });
  let stderr = '';
  host.stderr.on('data', (d) => { stderr += d; });
  await new Promise((r) => setTimeout(r, 1000));
  assert.match(stderr, /not connecting: .* is not a socket/);
});
