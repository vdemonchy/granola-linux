'use strict';
// Linux meeting detection: tell Granola which apps are recording from the mic.
//
// Granola detects a call from the apps using the microphone (macOS: Control
// Center's sensor log; Windows: a native WASAPI monitor). On Linux its observer
// is a stub that always reports no app, so "Meeting detected" notifications and
// "Start Granola automatically for online meetings" never fire.
// granola-linux.sh points that stub at globalThis.__linuxMic, which install()
// sets to observe() below.
//
// observe() runs `pw-dump --monitor` (PipeWire), tracks the audio capture
// streams (media.class Stream/Input/Audio) and the clients that own them (the
// process fields, application.process.*, are on the client), maps the app
// behind each stream to the
// macOS bundle id Granola knows (as Granola's Windows monitor maps .exe names),
// and calls back with [{ bundleId, deviceUID }] whenever that list changes.
// Granola's own capture and captures of an output (sink monitor) are skipped.

const { spawn: nodeSpawn } = require('child_process');

// Process binary (lowercased) -> bundle id in Granola's meeting app table.
const BINARIES = {
  'firefox': 'org.mozilla.firefox',
  'firefox-bin': 'org.mozilla.firefox',
  'firefox-esr': 'org.mozilla.firefox',
  'zen': 'app.zen-browser.zen',
  'zen-bin': 'app.zen-browser.zen',
  'chrome': 'com.google.Chrome',
  'google-chrome': 'com.google.Chrome',
  'google-chrome-stable': 'com.google.Chrome',
  'chromium': 'com.google.Chrome',
  'chromium-browser': 'com.google.Chrome',
  'google-chrome-beta': 'com.google.Chrome.beta',
  'brave': 'com.brave.Browser',
  'brave-browser': 'com.brave.Browser',
  'msedge': 'com.microsoft.edgemac',
  'microsoft-edge': 'com.microsoft.edgemac',
  'vivaldi': 'com.vivaldi.Vivaldi',
  'vivaldi-bin': 'com.vivaldi.Vivaldi',
  'opera': 'com.operasoftware.Opera',
  'zoom': 'us.zoom.xos',
  'slack': 'com.tinyspeck.slackmacgap',
  'teams-for-linux': 'com.microsoft.teams2',
  'teams': 'com.microsoft.teams2',
  'discord': 'com.hnc.Discord',
  'webex': 'com.cisco.webexmeetingsapp',
  'ciscocollabhost': 'com.cisco.webexmeetingsapp',
};

// Flatpak app id (pipewire.access.portal.app_id) -> bundle id.
const FLATPAKS = {
  'org.mozilla.firefox': 'org.mozilla.firefox',
  'app.zen_browser.zen': 'app.zen-browser.zen',
  'com.google.chrome': 'com.google.Chrome',
  'org.chromium.chromium': 'com.google.Chrome',
  'com.brave.browser': 'com.brave.Browser',
  'com.microsoft.edge': 'com.microsoft.edgemac',
  'com.vivaldi.vivaldi': 'com.vivaldi.Vivaldi',
  'com.opera.opera': 'com.operasoftware.Opera',
  'us.zoom.zoom': 'us.zoom.xos',
  'com.slack.slack': 'com.tinyspeck.slackmacgap',
  'com.github.ismaelmartinez.teams_for_linux': 'com.microsoft.teams2',
  'com.discordapp.discord': 'com.hnc.Discord',
};

// The binary granola-linux.sh installs: Granola's own capture is not a call.
const SELF_BINARY = 'granola';
const DEBOUNCE_MS = 1000;

function lower(v) {
  return typeof v === 'string' ? v.toLowerCase() : '';
}

// The bundle id for one capture stream's properties, or undefined.
function appIdFor(props, selfPid = process.pid) {
  const binary = lower(props['application.process.binary']);
  if (binary === SELF_BINARY || String(props['application.process.id']) === String(selfPid)) return undefined;
  // Recording what an output plays (a sink monitor) is not using the mic.
  if (props['stream.capture.sink'] === true || lower(props['target.object']).endsWith('.monitor')) return undefined;
  return FLATPAKS[lower(props['pipewire.access.portal.app_id'])] ?? BINARIES[binary];
}

function newState() {
  return { streams: new Map(), clients: new Map() };
}

// Granola's list for the current capture streams: one entry per app, in the
// order the streams appeared. A stream's own properties win over its client's.
function micApps(state, selfPid = process.pid) {
  const seen = new Set();
  const out = [];
  for (const node of state.streams.values()) {
    const props = { ...state.clients.get(node['client.id']), ...node };
    const bundleId = appIdFor(props, selfPid);
    if (bundleId === undefined || seen.has(bundleId)) continue;
    seen.add(bundleId);
    out.push({ bundleId, deviceUID: undefined });
  }
  return out;
}

// pw-dump --monitor prints one JSON array per batch of changes; each array
// opens with "[" and closes with "]" on lines of their own. Calls onBatch with
// each parsed array, however the bytes arrive.
function dumpReader(onBatch) {
  let buf = '';
  let lines = [];
  return (chunk) => {
    buf += chunk.toString('utf8');
    let n;
    while ((n = buf.indexOf('\n')) !== -1) {
      const line = buf.slice(0, n);
      buf = buf.slice(n + 1);
      lines.push(line);
      if (line === ']') {
        const text = lines.join('\n');
        lines = [];
        let batch;
        try { batch = JSON.parse(text); } catch { continue; }
        if (Array.isArray(batch)) onBatch(batch);
      }
    }
  };
}

// Apply one pw-dump batch to the state: capture streams and clients, each
// id -> props (ids are reused, so the latest object wins). An object with
// info: null was removed. Returns whether anything tracked changed.
function applyBatch(state, batch) {
  let changed = false;
  for (const obj of batch) {
    if (!obj || typeof obj.id !== 'number') continue;
    if (obj.info === null) {
      changed = state.streams.delete(obj.id) || changed;
      changed = state.clients.delete(obj.id) || changed;
      continue;
    }
    const props = obj.info?.props;
    if (!props) continue;
    if (obj.type === 'PipeWire:Interface:Client') {
      state.clients.set(obj.id, props);
      changed = true;
    } else if (obj.type === 'PipeWire:Interface:Node') {
      if (props['media.class'] === 'Stream/Input/Audio') {
        state.streams.set(obj.id, props);
        changed = true;
      } else if (state.streams.delete(obj.id)) {
        changed = true;
      }
    }
  }
  return changed;
}

// Granola's observer contract: call onApps with the mic apps whenever they
// change, return a function that stops observing.
function observe(onApps, {
  spawn = nodeSpawn,
  selfPid = process.pid,
  debounceMs = DEBOUNCE_MS,
  log = (m) => console.log(`granola-linux: ${m}`),
} = {}) {
  const state = newState();
  let last = '';       // the list Granola has
  let pending = null;  // the list waiting out the debounce
  let timer = null;
  let stopped = false;

  const keyOf = (apps) => apps.map((a) => a.bundleId).join(',');
  // Report a new list once it has held for debounceMs. Batches that do not
  // change the list (other clients coming and going) do not restart the wait.
  const update = () => {
    const apps = micApps(state, selfPid);
    const key = keyOf(apps);
    if (key === last) {
      if (timer) clearTimeout(timer);
      timer = null;
      pending = null;
      return;
    }
    if (key === pending) return;
    pending = key;
    if (timer) clearTimeout(timer);
    timer = setTimeout(() => {
      timer = null;
      pending = null;
      if (stopped) return;
      last = key;
      onApps(apps);
    }, debounceMs);
  };

  let child;
  try {
    child = spawn('pw-dump', ['--monitor', '--no-colors'], { stdio: ['ignore', 'pipe', 'ignore'] });
  } catch (e) {
    log(`meeting detection is off: could not run pw-dump (${e.message})`);
    onApps([]);
    return () => {};
  }
  child.on('error', (e) => {
    log(`meeting detection is off: could not run pw-dump (${e.message}). Install PipeWire's tools (pipewire-bin).`);
    if (!stopped) onApps([]);
  });
  child.on('exit', (code) => {
    if (!stopped) log(`pw-dump exited (${code}); meeting detection stopped`);
  });
  child.stdout.on('data', dumpReader((batch) => {
    if (applyBatch(state, batch) && !stopped) update();
  }));

  return () => {
    stopped = true;
    if (timer) clearTimeout(timer);
    child.kill();
  };
}

function install() {
  globalThis.__linuxMic = (onApps) => observe(onApps);
}

module.exports = { BINARIES, FLATPAKS, appIdFor, newState, micApps, dumpReader, applyBatch, observe, install };
