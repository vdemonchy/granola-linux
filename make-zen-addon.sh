#!/usr/bin/env bash
# Build Granola's Chrome extension ("Granola Companion", speaker detection in
# Google Meet) as an unsigned Firefox add-on for Zen or Firefox. Best effort:
# Granola does not publish a Firefox add-on and does not support this.
#
#   ./make-zen-addon.sh [output.xpi]
#
# It downloads the extension from Google's update service on this machine,
# checks it against the version and SHA-256 pinned below (and stops if either
# differs), and repackages it: a Firefox add-on id, background.scripts in place
# of Chrome's service worker, and no Chrome-only keys. Nothing is uploaded and
# no Granola code is kept in this repo. The output defaults to
# ./granola-companion-<version>.xpi.
#
# Then, once:
#   - in Zen, set xpinstall.signatures.required=false in about:config (it lets
#     every unsigned add-on install, not only this one)
#   - install the .xpi from about:addons > gear > Install Add-on From File
#   - run FIREFOX_NATIVE_HOST=1 ./granola-linux.sh <dmg> so the add-on can reach
#     the app
set -euo pipefail

# Bump all three together after checking the new release. A new release on
# Google's side makes the download fail the checks until then.
VERSION="${GRANOLA_COMPANION_VERSION:-0.4.19}"
SHA256="${GRANOLA_COMPANION_SHA256:-68cbcec823ea24e10c5bb0b358989c05957b08dcc8e545c0261bcc8bf460caa1}"
URL="${GRANOLA_COMPANION_URL:-https://clients2.google.com/service/update2/crx?response=redirect&prodversion=131.0&acceptformat=crx3&x=id%3Dopaadbjlebbbnmjjgdmdllingedoleml%26uc}"
# Must match the allowed_extensions entry granola-linux.sh writes.
GECKO_ID="granola-companion@granola-linux"

die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
info() { printf '    %s\n' "$*"; }

OUT="${1:-$PWD/granola-companion-$VERSION.xpi}"
command -v python3 >/dev/null || die "'python3' not found. Please install it."
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

curl -fsSL --retry 3 -o "$WORK/ext.crx" "$URL" || die "could not download the extension"
got="$(sha256sum "$WORK/ext.crx" | cut -d' ' -f1)"
[[ "$got" == "$SHA256" ]] || die "the downloaded extension has SHA-256 $got, not the pinned $SHA256 (a new release? check it, then update VERSION and SHA256)"
info "sha256 verified ($SHA256)"

python3 -I - "$WORK/ext.crx" "$OUT" "$VERSION" "$GECKO_ID" <<'PYEOF'
import io, json, struct, sys, zipfile
crx, out, version, gecko_id = sys.argv[1:]
data = open(crx, "rb").read()
# CRX3: "Cr24", format version 3, header length, signed header, then a zip.
magic, fmt, hlen = struct.unpack_from("<4sII", data)
if magic != b"Cr24" or fmt != 3:
    sys.exit("not a CRX3 file")
src = zipfile.ZipFile(io.BytesIO(data[12 + hlen:]))
m = json.loads(src.read("manifest.json"))
if m.get("version") != version:
    sys.exit(f"the extension is version {m.get('version')}, not the pinned {version}")
if m.get("manifest_version") != 3 or "service_worker" not in m.get("background", {}):
    sys.exit("unexpected manifest layout; the extension changed")
# Firefox runs MV3 background code as a script, not a service worker. The
# extension's background.js is a plain script that uses no service-worker API.
m["background"] = {"scripts": [m["background"]["service_worker"]]}
# A fixed add-on id: native messaging (allowed_extensions) names it. MAIN-world
# content scripts need Firefox 128.
m["browser_specific_settings"] = {"gecko": {"id": gecko_id, "strict_min_version": "128.0"}}
for key in ("key", "update_url", "minimum_chrome_version"):
    m.pop(key, None)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
    dst.writestr("manifest.json", json.dumps(m, indent=2) + "\n")
    for item in src.infolist():
        # _metadata holds Chrome Web Store signatures, meaningless to Firefox.
        if item.filename == "manifest.json" or item.filename.startswith("_metadata/") or item.is_dir():
            continue
        dst.writestr(item.filename, src.read(item))
print(f"    built {out} (Granola Companion {version}, add-on id {gecko_id})")
PYEOF

printf '\n\033[32m✓ %s\033[0m\n' "$OUT"
printf '  Unsigned: in Zen set xpinstall.signatures.required=false, then install it from about:addons.\n'
printf '  Register the native host with: FIREFOX_NATIVE_HOST=1 ./granola-linux.sh <dmg>\n\n'
