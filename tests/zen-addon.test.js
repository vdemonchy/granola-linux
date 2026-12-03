'use strict';
// node --test tests/
// Runs make-zen-addon.sh against a stand-in CRX (built here with python3), so
// no Granola code is downloaded or kept.
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const ROOT = path.join(__dirname, '..');
const SCRIPT = path.join(ROOT, 'make-zen-addon.sh');

function py(code, ...args) {
  const r = spawnSync('python3', ['-I', '-c', code, ...args], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout;
}

// A CRX3 file: "Cr24", version 3, header length, a dummy header, then a zip.
function fakeCrx(dir, manifest) {
  const file = path.join(dir, 'ext.crx');
  py(`
import io, json, struct, sys, zipfile
buf = io.BytesIO()
with zipfile.ZipFile(buf, "w") as z:
    z.writestr("manifest.json", sys.argv[2])
    z.writestr("background.js", "// stand-in")
    z.writestr("_metadata/verified_contents.json", "{}")
header = b"\\x00" * 16
open(sys.argv[1], "wb").write(b"Cr24" + struct.pack("<II", 3, len(header)) + header + buf.getvalue())
`, file, JSON.stringify(manifest));
  return file;
}

const MANIFEST = {
  manifest_version: 3, name: 'Granola Companion', version: '9.9.9',
  background: { service_worker: 'background.js' },
  permissions: ['nativeMessaging'], key: 'abc', update_url: 'https://clients2.google.com/service/update2/crx',
};

function run(t, manifest, { sha, version = '9.9.9' } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'granola-zen-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const crx = fakeCrx(dir, manifest);
  const out = path.join(dir, 'out.xpi');
  const r = spawnSync(SCRIPT, [out], {
    encoding: 'utf8',
    env: {
      ...process.env,
      GRANOLA_COMPANION_URL: 'file://' + crx,
      GRANOLA_COMPANION_VERSION: version,
      GRANOLA_COMPANION_SHA256: sha ?? crypto.createHash('sha256').update(fs.readFileSync(crx)).digest('hex'),
    },
  });
  return { r, out };
}

function readXpi(out) {
  return JSON.parse(py(`
import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
print(json.dumps({"names": sorted(z.namelist()), "manifest": json.loads(z.read("manifest.json"))}))
`, out));
}

test('repackages the extension for Firefox/Zen', (t) => {
  const { r, out } = run(t, MANIFEST);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const { names, manifest } = readXpi(out);
  assert.deepEqual(names, ['background.js', 'manifest.json']);
  assert.deepEqual(manifest.background, { scripts: ['background.js'] });
  assert.equal(manifest.browser_specific_settings.gecko.id, 'granola-companion@granola-linux');
  assert.equal(manifest.key, undefined);
  assert.equal(manifest.update_url, undefined);
  assert.deepEqual(manifest.permissions, ['nativeMessaging']);
});

test('refuses a download that does not match the pinned SHA-256', (t) => {
  const { r, out } = run(t, MANIFEST, { sha: '0'.repeat(64) });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /not the pinned/);
  assert.equal(fs.existsSync(out), false);
});

test('refuses an extension whose version is not the pinned one', (t) => {
  const { r, out } = run(t, MANIFEST, { version: '9.9.8' });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /not the pinned 9\.9\.8/);
  assert.equal(fs.existsSync(out), false);
});

test('the add-on id matches the one granola-linux.sh allows', () => {
  const id = fs.readFileSync(SCRIPT, 'utf8').match(/^GECKO_ID="([^"]+)"/m)[1];
  const sh = fs.readFileSync(path.join(ROOT, 'granola-linux.sh'), 'utf8');
  assert.ok(sh.includes(`"allowed_extensions": ["${id}"]`), id);
});
