'use strict';
// node --test tests/
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { PassThrough } = require('node:stream');
const test = require('node:test');

const mic = require('../app-shim/mic-observer.js');

function node(id, props) {
  return { id, type: 'PipeWire:Interface:Node', info: { props } };
}
function capture(id, binary, extra = {}) {
  return node(id, { 'media.class': 'Stream/Input/Audio', 'application.process.binary': binary, ...extra });
}
function client(id, binary, pid = 1000 + id) {
  return { id, type: 'PipeWire:Interface:Client', info: { props: { 'application.process.binary': binary, 'application.process.id': pid } } };
}
// pw-dump --monitor's framing: each batch is a pretty-printed array.
function dump(batch) {
  return JSON.stringify(batch, null, 2) + '\n';
}

test('maps browsers and meeting apps to the bundle ids Granola knows', () => {
  assert.equal(mic.appIdFor({ 'application.process.binary': 'zen' }), 'app.zen-browser.zen');
  assert.equal(mic.appIdFor({ 'application.process.binary': 'Firefox' }), 'org.mozilla.firefox');
  assert.equal(mic.appIdFor({ 'application.process.binary': 'chrome' }), 'com.google.Chrome');
  assert.equal(mic.appIdFor({ 'application.process.binary': 'zoom' }), 'us.zoom.xos');
  assert.equal(mic.appIdFor({ 'application.process.binary': 'teams-for-linux' }), 'com.microsoft.teams2');
  assert.equal(mic.appIdFor({ 'application.process.binary': 'bwrap', 'pipewire.access.portal.app_id': 'us.zoom.Zoom' }), 'us.zoom.xos');
  assert.equal(mic.appIdFor({ 'application.process.binary': 'arecord' }), undefined);
});

test('every mapped id is one of Granola\'s meeting apps', () => {
  // From Granola 7.925's meeting app table (third_party_meeting_automation).
  const known = new Set(['com.google.Chrome', 'com.google.Chrome.beta', 'org.mozilla.firefox', 'us.zoom.xos',
    'com.tinyspeck.slackmacgap', 'com.cisco.webexmeetingsapp', 'com.microsoft.teams2', 'com.microsoft.edgemac',
    'com.brave.Browser', 'com.hnc.Discord', 'com.vivaldi.Vivaldi', 'app.zen-browser.zen', 'com.operasoftware.Opera']);
  for (const id of [...Object.values(mic.BINARIES), ...Object.values(mic.FLATPAKS)]) assert.ok(known.has(id), id);
});

test('skips Granola itself and captures of an output', () => {
  assert.equal(mic.appIdFor({ 'application.process.binary': 'granola' }), undefined);
  assert.equal(mic.appIdFor({ 'application.process.binary': 'zen', 'application.process.id': 42 }, 42), undefined);
  assert.equal(mic.appIdFor({ 'application.process.binary': 'zen', 'stream.capture.sink': true }), undefined);
  assert.equal(mic.appIdFor({ 'application.process.binary': 'zen', 'target.object': 'alsa_output.pci.analog-stereo.monitor' }), undefined);
});

test('one entry per app, in the order the streams appeared', () => {
  const state = mic.newState();
  mic.applyBatch(state, [capture(7, 'zoom'), capture(5, 'zen'), capture(9, 'zoom'), capture(11, 'granola')]);
  assert.deepEqual(mic.micApps(state), [
    { bundleId: 'us.zoom.xos', deviceUID: undefined },
    { bundleId: 'app.zen-browser.zen', deviceUID: undefined },
  ]);
});

test('applies additions, removals and nodes that are not captures', () => {
  const state = mic.newState();
  assert.equal(mic.applyBatch(state, [capture(5, 'zen'), node(6, { 'media.class': 'Audio/Sink' })]), true);
  assert.deepEqual([...state.streams.keys()], [5]);
  assert.equal(mic.applyBatch(state, [{ id: 6, info: null }]), false);
  assert.equal(mic.applyBatch(state, [{ id: 5, info: null }]), true);
  assert.equal(state.streams.size, 0);
});

test('reads the app from the stream\'s client, as PipeWire reports it', () => {
  // PipeWire puts application.process.* on the client, not the node.
  const state = mic.newState();
  mic.applyBatch(state, [client(40, 'wpctl'), client(41, 'zen', 4242),
    node(50, { 'media.class': 'Stream/Input/Audio', 'application.name': 'Zen', 'client.id': 41 })]);
  assert.deepEqual(mic.micApps(state).map((a) => a.bundleId), ['app.zen-browser.zen']);
  // A client id reused by another process: the latest object wins.
  mic.applyBatch(state, [{ id: 41, info: null }, client(41, 'granola')]);
  assert.deepEqual(mic.micApps(state), []);
  assert.deepEqual(mic.micApps(mic.newState()), []);
  // The client's pid is Granola's own: skipped.
  const own = mic.newState();
  mic.applyBatch(own, [client(41, 'zen', 99), node(50, { 'media.class': 'Stream/Input/Audio', 'client.id': 41 })]);
  assert.deepEqual(mic.micApps(own, 99), []);
});

test('reads pw-dump batches however the bytes arrive', () => {
  const got = [];
  const read = mic.dumpReader((b) => got.push(b.map((o) => o.id)));
  const bytes = Buffer.from(dump([capture(1, 'zen')]) + dump([{ id: 1, info: null }, capture(2, 'zoom')]));
  for (let i = 0; i < bytes.length; i += 7) read(bytes.subarray(i, i + 7));
  assert.deepEqual(got, [[1], [1, 2]]);
});

function fakeSpawn() {
  const child = new EventEmitter();
  child.stdout = new PassThrough();
  child.killed = false;
  child.kill = () => { child.killed = true; };
  const calls = [];
  const spawn = (cmd, args) => { calls.push([cmd, ...args]); return child; };
  return { spawn, child, calls };
}

test('observe() reports each change of mic apps once, after a quiet moment', async () => {
  const { spawn, child, calls } = fakeSpawn();
  const seen = [];
  const stop = mic.observe((apps) => seen.push(apps.map((a) => a.bundleId)), { spawn, debounceMs: 20, log: () => {} });
  assert.deepEqual(calls, [['pw-dump', '--monitor', '--no-colors']]);

  child.stdout.write(dump([node(1, { 'media.class': 'Audio/Sink' })]));
  child.stdout.write(dump([capture(5, 'zen')]));
  child.stdout.write(dump([capture(5, 'zen'), capture(6, 'granola')]));
  await new Promise((r) => setTimeout(r, 60));
  child.stdout.write(dump([capture(6, 'granola')])); // no change for Granola
  await new Promise((r) => setTimeout(r, 60));
  child.stdout.write(dump([{ id: 5, info: null }]));
  await new Promise((r) => setTimeout(r, 60));
  assert.deepEqual(seen, [['app.zen-browser.zen'], []]);

  stop();
  assert.equal(child.killed, true);
});

test('observe() is not held back by unrelated PipeWire changes', async () => {
  const { spawn, child } = fakeSpawn();
  const seen = [];
  const stop = mic.observe((apps) => seen.push(apps.map((a) => a.bundleId)), { spawn, debounceMs: 50, log: () => {} });
  child.stdout.write(dump([capture(5, 'zoom')]));
  // Another client (the launcher's wpctl poll) every 20 ms, faster than the debounce.
  for (let i = 0; i < 6; i++) {
    await new Promise((r) => setTimeout(r, 20));
    child.stdout.write(dump([client(200 + i, 'wpctl')]));
  }
  assert.deepEqual(seen, [['us.zoom.xos']]);
  stop();
});

test('observe() reports no apps when pw-dump cannot run', () => {
  const { spawn, child } = fakeSpawn();
  const seen = [];
  const logs = [];
  mic.observe((apps) => seen.push(apps), { spawn, log: (m) => logs.push(m) });
  const err = Object.assign(new Error('spawn pw-dump ENOENT'), { code: 'ENOENT' });
  child.emit('error', err);
  assert.deepEqual(seen, [[]]);
  assert.match(logs[0], /meeting detection is off/);
});

test('install() sets the global the patched Granola observer calls', () => {
  delete globalThis.__linuxMic;
  mic.install();
  assert.equal(typeof globalThis.__linuxMic, 'function');
  delete globalThis.__linuxMic;
});
