'use strict';
// node --test tests/
// Generates granola.sh from granola-linux.sh's heredoc, then runs it with a
// fake Granola binary that records its arguments.
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const ROOT = path.join(__dirname, '..');

function launcher(buildEnv = {}) {
  const sh = fs.readFileSync(path.join(ROOT, 'granola-linux.sh'), 'utf8');
  const m = sh.match(/^cat > "\$INSTALL_DIR\/granola\.sh" <<EOF\n[\s\S]*?\nEOF\n/m);
  assert.ok(m, 'granola.sh heredoc not found in granola-linux.sh');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'granola-launcher-'));
  execFileSync('/bin/bash', ['-c', m[0]], { env: { INSTALL_DIR: dir, ...buildEnv } });
  // Fake Granola: one argument per line.
  fs.writeFileSync(path.join(dir, 'granola'),
    '#!/bin/bash\nprintf "%s\\n" "$@" > "$(dirname "$0")/args"\n', { mode: 0o755 });
  // Only what the launcher needs, so no pactl/wpctl watcher starts.
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.symlinkSync('/usr/bin/dirname', path.join(bin, 'dirname'));
  return dir;
}

function run(env, args = [], buildEnv = {}) {
  const dir = launcher(buildEnv);
  execFileSync('/bin/bash', [path.join(dir, 'granola.sh'), ...args],
    { env: { PATH: path.join(dir, 'bin'), ...env } });
  return fs.readFileSync(path.join(dir, 'args'), 'utf8').trimEnd().split('\n');
}

test('a Wayland session with XWayland keeps native Wayland by default', () => {
  assert.deepEqual(run({ WAYLAND_DISPLAY: 'wayland-0', DISPLAY: ':0' }, ['granola://x']),
    ['--ozone-platform-hint=auto', 'granola://x']);
});

test('Wayland without XWayland keeps the automatic platform choice', () => {
  assert.deepEqual(run({ WAYLAND_DISPLAY: 'wayland-0' }), ['--ozone-platform-hint=auto']);
});

test('an X11 session keeps the automatic platform choice', () => {
  assert.deepEqual(run({ DISPLAY: ':0' }), ['--ozone-platform-hint=auto']);
});

test('GRANOLA_OZONE_PLATFORM overrides the choice', () => {
  const wl = { WAYLAND_DISPLAY: 'wayland-0', DISPLAY: ':0' };
  assert.deepEqual(run({ ...wl, GRANOLA_OZONE_PLATFORM: 'x11' }), ['--ozone-platform=x11']);
  assert.deepEqual(run({ ...wl, GRANOLA_OZONE_PLATFORM: 'wayland' }), ['--ozone-platform=wayland']);
  assert.deepEqual(run({ DISPLAY: ':0', GRANOLA_OZONE_PLATFORM: 'x11' }), ['--ozone-platform=x11']);
  assert.deepEqual(run({ ...wl, GRANOLA_OZONE_PLATFORM: 'bogus --foo' }), ['--ozone-platform-hint=auto']);
});

test('built with --xwayland, a Wayland session with XWayland runs Granola as an X11 client', () => {
  const xw = { XWAYLAND: '1' };
  assert.deepEqual(run({ WAYLAND_DISPLAY: 'wayland-0', DISPLAY: ':0' }, ['granola://x'], xw),
    ['--ozone-platform=x11', 'granola://x']);
  assert.deepEqual(run({ WAYLAND_DISPLAY: 'wayland-0' }, [], xw), ['--ozone-platform-hint=auto']);
  assert.deepEqual(run({ DISPLAY: ':0' }, [], xw), ['--ozone-platform-hint=auto']);
  assert.deepEqual(run({ WAYLAND_DISPLAY: 'wayland-0', DISPLAY: ':0', GRANOLA_OZONE_PLATFORM: 'wayland' }, [], xw),
    ['--ozone-platform=wayland']);
});
