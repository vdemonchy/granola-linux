'use strict';
// Linux stand-in for chrome-extension-host, the Go binary Granola ships for
// macOS in Resources/native-host/. Granola's Chrome extension starts it through
// native messaging (host name com.granola.app). It only relays messages:
//
//   Chrome <-> host   4-byte little-endian length, then UTF-8 JSON (stdin/stdout)
//   host <-> app      one JSON message per line, over the Unix socket Granola
//                     listens on: /tmp/granola-chrome-extension-<id>.sock, where
//                     <id> is the first 12 hex digits of sha256($HOME)
//
// It writes no files, opens no network connections, and starts no processes.
// It connects only to a socket that this user owns (see checkSocket).
// Ported from tirtha4/Granola-for-Linux#5 by Kieran (TigerWolf), updated for
// Granola 7.891's host name and socket path.

const crypto = require('crypto');
const fs = require('fs');
const net = require('net');
const os = require('os');
const nodePath = require('path');

const TO_APP_MAX = 64 * 1024 * 1024; // Chrome's limit for extension -> host
const TO_CHROME_MAX = 1024 * 1024;   // Chrome's limit for host -> extension
const RETRY_MS = 1500;

function socketPath(home = os.homedir()) {
  const id = crypto.createHash('sha256').update(home).digest('hex').slice(0, 12);
  return `/tmp/granola-chrome-extension-${id}.sock`;
}

// Granola fixes its socket at a path in /tmp, so another local user could
// create it first (Granola then fails to replace it) and read or inject
// extension messages. Only talk to a socket that is ours: a socket file owned
// by this user with no group or other write bits, in a directory owned by
// root or this user that others cannot write to unless it is sticky (/tmp is
// 1777: only the owner can then remove or rename our socket). Returns the
// lstat result, or throws with the reason.
function checkSocket(path, { lstat = fs.lstatSync, uid = process.getuid() } = {}) {
  const st = lstat(path);
  if (!st.isSocket()) throw new Error(`${path} is not a socket`);
  if (st.uid !== uid) throw new Error(`${path} belongs to uid ${st.uid}, not ${uid}`);
  if (st.mode & 0o022) throw new Error(`${path} is writable by group or others`);
  const dir = nodePath.dirname(path);
  const dt = lstat(dir);
  if (!dt.isDirectory()) throw new Error(`${dir} is not a directory`);
  if (dt.uid !== 0 && dt.uid !== uid) throw new Error(`${dir} belongs to uid ${dt.uid}`);
  if ((dt.mode & 0o022) && !(dt.mode & 0o1000)) throw new Error(`${dir} is writable by others and not sticky`);
  return st;
}

function frame(json) {
  const body = Buffer.from(json, 'utf8');
  const out = Buffer.alloc(4 + body.length);
  out.writeUInt32LE(body.length, 0);
  body.copy(out, 4);
  return out;
}

// Splits Chrome's length-prefixed stream into messages. Throws on a frame
// longer than Chrome allows: the stream is then corrupt.
function chromeReader(onMessage) {
  let buf = Buffer.alloc(0);
  return (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (buf.length >= 4) {
      const len = buf.readUInt32LE(0);
      if (len > TO_APP_MAX) throw new Error(`invalid frame length ${len}`);
      if (buf.length < 4 + len) break;
      onMessage(buf.subarray(4, 4 + len).toString('utf8'));
      buf = buf.subarray(4 + len);
    }
  };
}

function lineReader(onLine) {
  let buf = '';
  return (chunk) => {
    buf += chunk.toString('utf8');
    let n;
    while ((n = buf.indexOf('\n')) !== -1) {
      const line = buf.slice(0, n);
      buf = buf.slice(n + 1);
      if (line.trim()) onLine(line);
    }
  };
}

function run({ stdin = process.stdin, stdout = process.stdout, path = socketPath(), log = (m) => process.stderr.write(`chrome-extension-host: ${m}\n`) } = {}) {
  let sock = null;
  let queue = []; // lines for the app, held until the socket connects

  const toChrome = lineReader((line) => {
    if (Buffer.byteLength(line) > TO_CHROME_MAX) return log('dropped a message over 1 MiB from the app');
    stdout.write(frame(line));
  });

  let lastRefusal = '';
  const retry = () => setTimeout(connect, RETRY_MS).unref();
  const refuse = (why) => {
    if (why !== lastRefusal) log(`not connecting: ${why}`);
    lastRefusal = why;
  };

  function connect() {
    let before;
    try {
      before = checkSocket(path);
    } catch (e) {
      // ENOENT: Granola is not running yet. Anything else: refuse, say why.
      if (e.code !== 'ENOENT') refuse(e.message);
      return retry();
    }
    const s = net.createConnection(path);
    s.on('connect', () => {
      // Node cannot read the peer's uid (SO_PEERCRED). Check the path again
      // instead: the same inode, still ours, means we reached the socket we
      // checked, not one swapped in between.
      let after;
      try { after = checkSocket(path); } catch (e) { refuse(e.message); return s.destroy(); }
      if (after.ino !== before.ino || after.dev !== before.dev) {
        refuse(`${path} changed while connecting`);
        return s.destroy();
      }
      lastRefusal = '';
      sock = s;
      s.on('data', toChrome);
      for (const line of queue) s.write(line);
      queue = [];
    });
    s.on('error', () => {});
    s.on('close', () => {
      // Granola quit. Exit, as Granola's macOS host does ("Socket closed,
      // exiting"): the extension sees the native port disconnect, shows "Not
      // connected", and starts a new host within 30 s that waits for Granola.
      // Staying up would leave it on Granola's last "connected" status.
      if (sock === s) {
        log('Granola closed the connection, exiting');
        return process.exit(0);
      }
      // Granola is not running yet: try again.
      retry();
    });
  }
  connect();

  const fromChrome = chromeReader((json) => {
    let line;
    // Re-serialize so the message is one line, as the app's reader expects.
    try { line = JSON.stringify(JSON.parse(json)) + '\n'; } catch { return log('dropped a message that is not JSON'); }
    if (sock) sock.write(line); else queue.push(line);
  });
  stdin.on('data', (chunk) => {
    try { fromChrome(chunk); } catch (e) { log(e.message); process.exit(1); }
  });
  // Chrome closes stdin when the extension disconnects.
  stdin.on('end', () => process.exit(0));
}

module.exports = { socketPath, checkSocket, frame, chromeReader, lineReader, run };

if (require.main === module) run();
