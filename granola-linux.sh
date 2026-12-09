#!/usr/bin/env bash

set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications/granola}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_DIR="${CACHE_DIR:-$REPO_DIR/.cache}"
# granola.ai/download now serves a ~700 KB stub installer that fetches the app
# at install time. This endpoint redirects to the full disk image instead.
FULL_DMG_URL="https://api.granola.ai/v1/download-latest?full_dmg=true"
DESKTOP_FILE="${DESKTOP_FILE:-$HOME/.local/share/applications/granola.desktop}"
# The flags below can also be set through these variables (callers such as
# make-appimage.sh and granola-update use them).
NO_DESKTOP="${NO_DESKTOP:-0}"
FIREFOX_NATIVE_HOST="${FIREFOX_NATIVE_HOST:-0}"
XWAYLAND="${XWAYLAND:-0}"
CALL_DETECTION="${CALL_DETECTION:-1}"

die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
step() { printf '\n\033[1;36m==>\033[0m \033[1m%s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }

usage() {
  cat <<USAGE
usage: $0 [options] [granola.dmg | granola.zip]

Builds Granola for Linux from its macOS .dmg (or the .zip from its update feed)
and installs it. With no file, the latest full .dmg is downloaded.

  --install-dir DIR  install to DIR (default: ~/Applications/granola)
  --xwayland         on a Wayland session, run Granola through XWayland: the
                     meeting indicator docks to the screen edge (x64 only).
                     Default: native Wayland, the compositor places it.
  --firefox          also register the Chrome extension's native messaging host
                     for Firefox-based browsers (Zen, Firefox), for the add-on
                     make-zen-addon.sh builds
  --no-desktop       build the app only: no desktop entry, granola:// handler,
                     native messaging host or sandbox check
  --no-call-detection
                     leave Granola's Linux call detection off: no "Meeting
                     detected" notification and no auto-start toggle
  -h, --help         show this help

granola-update rebuilds with the same --xwayland, --firefox and
--no-call-detection choices.
USAGE
}

DMG=""
while (( $# )); do
  case "$1" in
    --install-dir) [[ $# -ge 2 ]] || die "--install-dir needs a directory"; INSTALL_DIR="$2"; shift ;;
    --install-dir=*) INSTALL_DIR="${1#*=}" ;;
    --xwayland) XWAYLAND=1 ;;
    --firefox) FIREFOX_NATIVE_HOST=1 ;;
    --no-desktop) NO_DESKTOP=1 ;;
    --no-call-detection) CALL_DETECTION=0 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) [[ -z "$DMG" ]] || die "only one .dmg or .zip, got $DMG and $1"; DMG="$1" ;;
  esac
  shift
done
[[ -n "$INSTALL_DIR" ]] || die "--install-dir needs a directory"

case "$(uname -m)" in
  x86_64)        EL_ARCH=x64 ;;
  aarch64|arm64) EL_ARCH=arm64 ;;   # untested; Electron and 7-Zip publish arm64 builds
  *) die "unsupported architecture $(uname -m) (need x86-64 or arm64)" ;;
esac

# No file given: download the latest full .dmg. It is kept in CACHE_DIR under
# its versioned name (from the redirect), so a rerun for the same version, for
# example after a failed build, does not download it again.
if [[ -z "$DMG" ]]; then
  step "Downloading the latest Granola .dmg"
  mkdir -p "$CACHE_DIR"
  url="$(curl -fsSLI --retry 3 -o /dev/null -w '%{url_effective}' "$FULL_DMG_URL")" \
    || die "could not reach $FULL_DMG_URL"
  url="${url%%\?*}"
  [[ "$url" == *.dmg ]] || die "$FULL_DMG_URL led to $url, not a .dmg"
  DMG="$CACHE_DIR/$(basename "$url")"
  if [[ -f "$DMG" ]]; then
    info "using cached $(basename "$DMG")"
  else
    info "downloading $url"
    curl -fL --retry 3 --progress-bar -o "$DMG.part" "$url" || die "download failed"
    mv "$DMG.part" "$DMG"
  fi
fi
[[ -f "$DMG" ]] || die "no such file: $DMG (see --help)"

# The .dmg holds Granola/Granola.app. The .zip from Granola's update feed
# (what granola-update downloads, since the feed publishes its checksum) holds
# Granola.app.
case "$DMG" in
  *.zip) APP="Granola.app" ;;
  *)     APP="Granola/Granola.app" ;;
esac
RES="$APP/Contents/Resources"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
mkdir -p "$CACHE_DIR"


step "Checking prerequisites"

for cmd in node npm python3 curl make patch; do
  command -v "$cmd" >/dev/null || die "'$cmd' not found. Please install it."
done


SEVENZZ="$(command -v 7zz || true)"
if [[ -z "$SEVENZZ" ]]; then
  SEVENZZ="$CACHE_DIR/7zz"
  if [[ ! -x "$SEVENZZ" ]]; then
    info "7zz not found, downloading the official static build (LZFSE support)"
    curl -fsSL -o "$WORK/7z.tar.xz" "https://www.7-zip.org/a/7z2501-linux-$EL_ARCH.tar.xz" \
      || die "could not download 7zz; install it manually and re-run"
    tar xf "$WORK/7z.tar.xz" -C "$CACHE_DIR" 7zz
    chmod +x "$SEVENZZ"
  fi
fi
info "7zz:  $SEVENZZ"


CXX=""
# Newest first. A fixed list goes stale every time GCC ships a major release,
# and the failure is confusing: a box with only g++-16 installed under a
# versioned name gets told it needs "g++ 11 or newer".
for v in $(seq 30 -1 11); do
  if command -v "g++-$v" >/dev/null; then CXX="g++-$v"; CC="gcc-$v"; break; fi
done
if [[ -z "$CXX" ]] && command -v g++ >/dev/null; then
  if [[ "$(g++ -dumpversion | cut -d. -f1)" -ge 11 ]]; then CXX=g++; CC=gcc; fi
fi
[[ -n "$CXX" ]] || die "need g++ 11 or newer (Electron 42 headers require C++20). Try: sudo apt install g++-11"
info "compiler: $CXX ($($CXX -dumpversion))"


step "Reading Electron version from the .dmg"

if "$SEVENZZ" l "$DMG" 2>/dev/null | grep -q 'Install Granola\.app'; then
  die "$DMG is Granola's stub installer (it downloads the app on macOS), not the app itself.
       Download the full .dmg instead: curl -fL -o Granola.dmg '$FULL_DMG_URL'"
fi

"$SEVENZZ" e "$DMG" \
  "$APP/Contents/Frameworks/Electron Framework.framework/Versions/A/Resources/Info.plist" \
  -o"$WORK/fw" -y >/dev/null || die "could not read the .dmg (is it a Granola disk image?)"
EL_VER="$(grep -A1 CFBundleVersion "$WORK/fw/Info.plist" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
[[ -n "$EL_VER" ]] || die "could not determine the Electron version"
info "Electron $EL_VER"

step "Fetching the Linux Electron runtime"

REL="https://github.com/electron/electron/releases/download/v$EL_VER"
ZIP="$CACHE_DIR/electron-v$EL_VER-linux-$EL_ARCH.zip"
SUMS="$CACHE_DIR/SHASUMS256-$EL_VER.txt"

if [[ ! -f "$SUMS" ]]; then
  curl -fsSL -o "$SUMS.part" "$REL/SHASUMS256.txt" \
    || die "could not fetch Electron's checksum file"
  mv "$SUMS.part" "$SUMS"
fi

if [[ ! -f "$ZIP" ]]; then
  info "downloading $REL/$(basename "$ZIP")"
  curl -fL --progress-bar -o "$ZIP.part" "$REL/$(basename "$ZIP")" || die "download failed"
  mv "$ZIP.part" "$ZIP"
else
  info "using cached $(basename "$ZIP")"
fi

# Electron publishes SHASUMS256.txt with every release. Check it before we
# unpack 100+ MB of unsigned binary into the install directory. This also
# catches a cache entry left truncated by an interrupted earlier run.
( cd "$CACHE_DIR" && awk -v f="*$(basename "$ZIP")" '$2==f' "$SUMS" | sha256sum -c --status - ) \
  || { rm -f "$ZIP"; die "Electron runtime failed checksum verification (deleted; re-run to retry)"; }
info "sha256 verified against electron/electron SHASUMS256.txt"

# Keep the current install until the new one passes every check below: move it
# to INSTALL_DIR.old now, put it back if anything fails, delete it only once the
# build succeeds. A leftover .old means an earlier run was killed mid-build
# (SIGKILL, power loss): it is the last working install, so restore it first.
OLD="$INSTALL_DIR.old"
if [[ -d "$OLD" ]]; then rm -rf "$INSTALL_DIR"; mv "$OLD" "$INSTALL_DIR"; fi
if [[ -e "$INSTALL_DIR" ]]; then mv "$INSTALL_DIR" "$OLD"; fi
finish() {
  local rc=$?
  rm -rf "$WORK"
  [[ -d "$OLD" ]] || return 0
  if (( rc == 0 )); then
    # Rename first: a half-deleted .old would be "restored" by the next run.
    mv "$OLD" "$OLD.del" && rm -rf "$OLD.del"
  else
    rm -rf "$INSTALL_DIR" && mv "$OLD" "$INSTALL_DIR" \
      && printf 'kept the previous install in %s\n' "$INSTALL_DIR" >&2
  fi
}
trap finish EXIT
mkdir -p "$INSTALL_DIR"
"$SEVENZZ" x "$ZIP" -o"$INSTALL_DIR" -y >/dev/null
# Electron reports app.isPackaged=false when its binary is named "electron".
# Granola then runs as a dev build: it registers granola-dev:// instead of
# granola://, downloads React devtools, and changes updater and crash-report
# behaviour. Any other name makes it a packaged app.
mv "$INSTALL_DIR/electron" "$INSTALL_DIR/granola"
chmod +x "$INSTALL_DIR/granola"
rm -f "$INSTALL_DIR/resources/default_app.asar"   # the "welcome to Electron" demo


step "Extracting the app payload"


# ui-media holds the UI's images (the meeting indicator's settings icon among
# them). Granola serves app://ui/media/ from resources/ui-media, outside
# app.asar. Older releases have no such folder.
"$SEVENZZ" x "$DMG" "$RES/app.asar" "$RES/app.asar.unpacked" "$RES/icons" "$RES/ui-media" \
  -o"$WORK/dmg" -y >/dev/null
cp -r "$WORK/dmg/$RES/app.asar" "$WORK/dmg/$RES/app.asar.unpacked" \
      "$WORK/dmg/$RES/icons" "$INSTALL_DIR/resources/"
if [[ -d "$WORK/dmg/$RES/ui-media" ]]; then
  cp -r "$WORK/dmg/$RES/ui-media" "$INSTALL_DIR/resources/"
fi
# icon.png is a black "g|" wordmark on a transparent canvas: invisible on a
# dark launcher and not the app icon. mac-icon.png is the lime squircle Granola
# ships on macOS.
ICON_SRC="$INSTALL_DIR/resources/icons/mac-icon.png"
[[ -f "$ICON_SRC" ]] || ICON_SRC="$INSTALL_DIR/resources/icons/icon.png"
cp "$ICON_SRC" "$INSTALL_DIR/granola-icon.png"
# The tray loads iconTemplate.png. On macOS that is a "template" image the
# menu bar recolours; Linux shows it as is, black. Chromium also picks the
# @2x/@3x copies for the tray (the panel asks for 48 px), so all three are
# turned white, keeping their alpha. White, not theme-dependent: GNOME's top
# bar is dark in both light and dark mode, and the panel colour is not
# something the app can query.
python3 - "$INSTALL_DIR/resources/icons" <<'PYEOF'
import pathlib, struct, sys, zlib

def chunks(data):
    pos = 8
    while pos < len(data):
        n, kind = struct.unpack_from(">I4s", data, pos)
        yield kind, data[pos + 8:pos + 8 + n]
        pos += 12 + n

def decode(data):
    ihdr = dict(chunks(data))[b"IHDR"]
    w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", ihdr)
    if (depth, ctype, interlace) != (8, 6, 0):
        sys.exit(f"unexpected PNG format {depth}/{ctype}/{interlace}; Granola's tray icon changed")
    raw = zlib.decompress(b"".join(c for k, c in chunks(data) if k == b"IDAT"))
    stride, bpp, rows, prev = w * 4, 4, [], bytearray(w * 4)
    for y in range(h):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b, c = prev[i], prev[i - bpp] if i >= bpp else 0
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c; pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line); prev = line
    return w, h, rows

def encode(w, h, rows):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    raw = b"".join(b"\0" + bytes(r) for r in rows)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

icons = sorted(pathlib.Path(sys.argv[1]).glob("iconTemplate*.png"))
if not icons:
    sys.exit("no iconTemplate*.png; Granola's tray icon changed")
for path in icons:
    w, h, rows = decode(path.read_bytes())
    alpha = [r[3::4] for r in rows]
    for r in rows:
        for i in range(0, len(r), 4):
            r[i:i + 3] = bytes(255 - v for v in r[i:i + 3])
    path.write_bytes(encode(w, h, rows))
    # Read it back: same alpha, and every visible pixel is now light.
    _, _, check = decode(path.read_bytes())
    assert [r[3::4] for r in check] == alpha, path
    assert all(min(r[i:i + 3]) >= 128 for r in check for i in range(0, len(r), 4) if r[i + 3]), path
print(f"    tray icon turned white: {', '.join(p.name for p in icons)}")
PYEOF
"$SEVENZZ" e "$DMG" "$APP/Contents/Info.plist" -o"$WORK/appinfo" -y >/dev/null 2>&1 || true
APP_VER="$(grep -A1 CFBundleShortVersionString "$WORK/appinfo/Info.plist" 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1)"
info "Granola ${APP_VER:-?} payload installed"


step "Patching the platform string"

# api.granola.ai answers 500 Internal Server Error to any request carrying
# platform=linux, including the sign-in URL, so login is impossible without
# this. The app maps darwin->macOS and win32->Windows and passes anything else
# through verbatim; rewrite that fallback so Linux reports Windows.
#
# The replacement is byte-for-byte the same length (padded with spaces) because
# an .asar has a header that records file offsets. Stock Electron does not
# verify asar integrity on Linux, so an in-place edit is safe.
python3 - "$INSTALL_DIR/resources/app.asar" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1]); data = p.read_bytes(); total = 0
for pat in (b'?`Windows`:window.electron.platform', b'?`Windows`:process.platform'):
    rep = b'?`Windows`:`Windows`'.ljust(len(pat))
    total += data.count(pat)
    data = data.replace(pat, rep)
if total == 0:
    sys.exit("no platform fallback found. Granola's bundler output may have changed")
p.write_bytes(data)
print(f"    rewrote {total} platform fallback(s)")
PYEOF


step "Patching system audio capture"

# On Linux Granola's setDisplayMediaRequestHandler asks Electron for a fake
# source called "All loopback devices". Chromium accepts it and hands back a
# live track, but the track is silent: the id does not point at any capture
# device. Asking for "loopback" instead makes Chromium tap the default output
# monitor, so the far side of the call is captured too.
#
# The same fake-source string is also used in the Windows branch above this
# one; matching the leading colon keeps that branch untouched. The replacement
# is padded to the same length because .asar stores file offsets.
#
# Granola 7.925 ships this bundle pretty-printed (double quotes, newlines)
# rather than minified, so match either form and keep the callback's name.
python3 - "$INSTALL_DIR/resources/app.asar" <<'PYEOF'
import re, sys, pathlib
p = pathlib.Path(sys.argv[1]); data = p.read_bytes()
q = rb'[`"\']'
old = re.compile(rb':\s*([\w$]+)\(\{\s*audio:\s*\{\s*name:\s*' + q + rb'All loopback devices' + q +
                 rb',\s*id:\s*' + q + rb'loopbackAllDevices' + q + rb'\s*\}\s*\}\)')
found = old.findall(data)
if len(found) != 1:
    sys.exit(f"expected one Linux loopback fallback, found {len(found)}. Granola's bundler output may have changed")
data = old.sub(lambda m: (b':' + m.group(1) + b'({audio:"loopback"})').ljust(len(m.group(0))), data)
p.write_bytes(data)
print("    routed system audio through Chromium's loopback capture")
PYEOF


step "Detecting calls on Linux"

# Granola starts a meeting (a "Meeting detected" notification, or transcribing
# on its own with "Start Granola automatically for online meetings") when an
# app starts using the mic. It learns which apps do from a per-platform
# observer; Linux gets a stub that never reports one. Point the stub at
# globalThis.__linuxMic, which app-shim/mic-observer.js sets (from PipeWire).
#
# The auto-start toggle is a beta Granola shows only to accounts with the
# auto_start_opt_in_flow flag. A flag's value is the server's for its id, else
# its default; renaming the id (same length) and defaulting it to on shows the
# toggle. Both edits keep the bundle's length, as .asar stores file offsets.
# --no-call-detection skips both: Granola keeps its stub and never sees a call.
if [[ "$CALL_DETECTION" != 1 ]]; then
  info "skipped (--no-call-detection)"
else
python3 - "$INSTALL_DIR/resources/app.asar" <<'PYEOF'
import re, sys, pathlib
p = pathlib.Path(sys.argv[1]); data = p.read_bytes()
q = rb'[`"\']'
stub = re.compile(rb'process\.platform\s*===\s*' + q + rb'win32' + q + rb'\s*\?\s*([\w$]+)\s*:\s*'
                  rb'\(?\s*([\w$]+)\s*\)?\s*=>\s*\(\s*\2\(\s*\[\s*\]\s*\)\s*,\s*\(\s*\)\s*=>\s*\{\s*\}\s*\)')
found = stub.findall(data)
if len(found) != 1:
    sys.exit(f"expected one Linux meeting observer stub, found {len(found)}. Granola's bundler output may have changed")
def observer(m):
    new = b'process.platform==="win32"?' + m.group(1) + b':globalThis.__linuxMic'
    if len(new) > len(m.group(0)):
        sys.exit("the Linux meeting observer patch does not fit in place")
    return new.ljust(len(m.group(0)))
data = stub.sub(observer, data)
flag = re.compile(rb'\{\s*id:\s*' + q + rb'auto_start_opt_in_flow' + q + rb'\s*,\s*defaultValue:\s*!1\s*\}')
flags = len(flag.findall(data))
data = flag.sub(lambda m: m.group(0).replace(b'auto_start_opt_in_flow', b'auto_start_linux_force').replace(b'!1', b'!0'), data)
p.write_bytes(data)
print("    Granola's meeting observer reads PipeWire's mic users")
if flags:
    print('    "Start Granola automatically for online meetings" is in Settings > Preferences')
else:
    print("    \033[33mauto_start_opt_in_flow not found: the auto-start toggle stays as Granola decides\033[0m")
PYEOF
fi


step "Letting a second account finish signing in"

# The browser hands sign-in back with granola://login-complete. Granola's
# renderer drops that link unless it is on its /login-in-progress screen, and
# adding a second account can leave it elsewhere, so the app stays on the
# sign-in screen (upstream PR 6). Upstream's fix accepts the link at any time,
# which lets any web page or app complete a sign-in. Here the renderer check is
# turned off (same-length edit, as above), and app-shim/login-guard.js (wired up
# in the next steps) passes a login-complete link to the app only within 10
# minutes of the app opening Granola's own sign-in page.
python3 - "$INSTALL_DIR/resources/app.asar" <<'PYEOF'
import re, sys, pathlib
p = pathlib.Path(sys.argv[1]); data = p.read_bytes()
guard = re.compile(rb"isLoginInProgressRoute:([A-Za-z_$][\w$]*)(?=,calendarError:[\w$]+\}\)\)\{[\w$]+\(`info`,`login-complete-ignored-not-on-login-in-progress`)")
found = guard.findall(data)
if len(found) != 1:
    sys.exit(f"expected one login-complete route check, found {len(found)}. Granola's bundler output may have changed")
p.write_bytes(guard.sub(lambda m: b"isLoginInProgressRoute:" + b"1".ljust(len(m.group(1))), data))
print("    login-complete no longer depends on the current screen (app-shim/login-guard.js gates it)")
PYEOF


step "Keeping the meeting indicator from quitting the app on Wayland"

# Clicking or dragging the live meeting indicator calls startDrag() from
# electron-click-drag-plugin, whose Linux build moves the window with Xlib. On
# Wayland the handle from getNativeWindowHandle() is not an X11 window, so
# XQueryPointer fails with BadWindow and Xlib's default error handler exits the
# whole app mid-meeting. Replace the plugin's entry point (it is unpacked, so
# this is a plain file) so the native code only runs on a positively X11
# session. The cause was found in upstream issue 4 and PR 17. Granola only
# ships a linux-x64 build of the addon; elsewhere (arm64) the original entry
# point throws at require time, so startDrag becomes a no-op there (upstream
# PR 11).
DRAG="$INSTALL_DIR/resources/app.asar.unpacked/node_modules/electron-click-drag-plugin"
if [[ -f "$DRAG/index.js" && -d "$DRAG/build/Release" ]]; then
  cat > "$DRAG/index.js" <<'JSEOF'
// Replaced by Granola-for-Linux (granola-linux.sh). The Linux build of this
// addon moves the window with Xlib. On Wayland the window handle is not an X11
// window, so XQueryPointer fails with BadWindow and Xlib exits the whole app.
// Only call the native code on a positively X11 session, and only when there
// is a Linux build for this CPU. Elsewhere startDrag does nothing: the meeting
// indicator cannot be dragged, but clicking it no longer quits Granola.
const fs = require('fs');
const path = require('path');
const bin = path.join(__dirname, `build/Release/linux-${process.arch}/drag.node`);
const useNative = fs.existsSync(bin) && (process.argv.includes('--ozone-platform=x11') ||
  (!process.env.WAYLAND_DISPLAY && !!process.env.DISPLAY &&
   process.env.XDG_SESSION_TYPE !== 'wayland'));
let native = null;
module.exports = {
  startDrag(handle) {
    if (!useNative) return;
    native = native || require(bin);
    return native.startDrag(handle);
  },
};
JSEOF
  if [[ -f "$DRAG/build/Release/linux-$EL_ARCH/drag.node" ]]; then
    info "startDrag only calls Xlib on X11 sessions"
  else
    info "no linux-$EL_ARCH build of the drag addon: the meeting indicator cannot be dragged"
  fi
elif grep -qaF 'electron-click-drag-plugin' "$INSTALL_DIR/resources/app.asar"; then
  printf '    \033[33mwarning: electron-click-drag-plugin changed layout; on Wayland, clicking the meeting indicator may quit Granola\033[0m\n'
fi


step "Making \"Open Granola when you log in\" work on Linux"

# Electron's app.setLoginItemSettings() is a no-op on Linux and
# getLoginItemSettings() always reports false, so the setting flips back off.
# app-shim/main.js replaces both with an XDG autostart entry
# (~/.config/autostart/granola.desktop).
#
# To run it first, app.asar's package.json points "main" at linux-shim.mjs,
# which imports it (as linux-setup.cjs), then Granola's own main script. ES
# modules run their static imports in order, and the entry is an ES module
# because Granola's main is one since 7.925 (a CommonJS main imports fine too).
# The shims are .cjs because Granola's package.json now says "type": "module". A file can
# not grow in place inside an .asar, but the header can mark an entry as
# "unpacked", which makes Electron read it from app.asar.unpacked. So the
# modified package.json and the shim go there, and only the header (whose
# length is free to change: file offsets are relative to its end) is rewritten.
python3 - "$INSTALL_DIR/resources/app.asar" "$REPO_DIR/app-shim" <<'PYEOF'
import json, pathlib, struct, sys
asar, shim = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
unpacked = asar.with_name(asar.name + ".unpacked")
data = asar.read_bytes()
_, pickle_size, _, json_len = struct.unpack_from("<4I", data)
header = json.loads(data[16:16 + json_len])
body = data[8 + pickle_size:]
files = header["files"]

def read(name):
    entry = files[name]
    if entry.get("unpacked"):
        return (unpacked / name).read_bytes()
    start = int(entry["offset"])
    return body[start:start + entry["size"]]

pkg = json.loads(read("package.json"))
main = pkg.get("granolaLinuxMain", pkg["main"])
if main.startswith("linux-shim."):
    sys.exit("package.json already points at linux-shim.js but does not record Granola's main")
pkg["granolaLinuxMain"] = main
pkg["main"] = "linux-shim.mjs"
out = {
    "package.json": json.dumps(pkg, indent=2).encode() + b"\n",
    "linux-shim.mjs": f'import "./linux-setup.cjs";\nimport {json.dumps("./" + main)};\n'.encode(),
    "linux-setup.cjs": (shim / "main.js").read_bytes(),
    "linux-autostart.cjs": (shim / "autostart.js").read_bytes(),
    "linux-login-guard.cjs": (shim / "login-guard.js").read_bytes(),
    "linux-nub-drag.cjs": (shim / "nub-drag.js").read_bytes(),
    "linux-mic-observer.cjs": (shim / "mic-observer.js").read_bytes(),
}
for name, content in out.items():
    (unpacked / name).write_bytes(content)
    files[name] = {"size": len(content), "unpacked": True}

raw = json.dumps(header, separators=(",", ":")).encode()
padded = raw + b"\0" * (-len(raw) % 4)
pickle = struct.pack("<2I", 4 + len(padded), len(raw)) + padded
asar.write_bytes(struct.pack("<2I", 4, len(pickle)) + pickle + body)
print(f"    app.asar now starts linux-shim.mjs, then {main}")
PYEOF


step "Rebuilding better-sqlite3-multiple-ciphers for Linux"

# Granola ships a *patched* fork of better-sqlite3-multiple-ciphers: it adds an
# updateHook() method that the renderer's cache layer calls on startup. Upstream
# npm builds do not have it, so dropping in a stock prebuilt binary gets you a
# window that dies with "r.updateHook is not a function".
BS3="$INSTALL_DIR/resources/app.asar.unpacked/node_modules/better-sqlite3-multiple-ciphers"
BS3_VER="$(node -p "require('$BS3/package.json').version")"

( cd "$WORK" && npm pack "better-sqlite3-multiple-ciphers@$BS3_VER" --silent >/dev/null \
    && tar xzf better-sqlite3-multiple-ciphers-*.tgz ) || die "could not fetch v$BS3_VER from npm"
if [[ -d "$BS3/src" ]]; then
  # Older Granola builds (7.452) ship the fork's full C++ source inside
  # app.asar.unpacked, so build *that*. Only binding.gyp is missing from the
  # bundle; take it from the matching npm release.
  info "building Granola's fork of v$BS3_VER from its bundled source"
  cp -r "$BS3" "$WORK/bs3"
  cp "$WORK/package/binding.gyp" "$WORK/bs3/"
else
  # Newer builds (7.821+) ship only the macOS binary. Build the npm release with
  # a patch that adds updateHook() (the fork's only native change); the 12.x
  # patch also adapts the code to the V8 15 API in Electron 45. Granola's own
  # lib/ stays in place.
  PATCH="$REPO_DIR/patches/better-sqlite3-multiple-ciphers-$BS3_VER.patch"
  [[ -f "$PATCH" ]] || die "Granola ships no source for better-sqlite3-multiple-ciphers v$BS3_VER and patches/ has no patch for that version"
  info "building npm v$BS3_VER + $(basename "$PATCH") (Granola ships no source)"
  cp -r "$WORK/package" "$WORK/bs3"
  # Some of the npm sources use CRLF line endings and the patch uses LF, so
  # normalize the files it touches first. The compiler does not care.
  find "$WORK/bs3/src" -type f -exec sed -i 's/\r$//' {} +
  sed -i 's/\r$//' "$WORK/bs3/deps/"*.gypi
  patch -d "$WORK/bs3" -p1 --forward --quiet < "$PATCH" || die "could not apply $(basename "$PATCH")"
fi

# Supply-chain guard for the packages npm resolves by range (node-gyp,
# node-addon-api): only take versions published at least 7 days ago, so a
# freshly hijacked release is not pulled in. --before works on every npm, unlike
# --min-release-age (npm 11.10+). The better-sqlite3 version itself is pinned
# by Granola's bundle, so it is fetched as is.
NPM_BEFORE="$(date -u -d '7 days ago' +%Y-%m-%d)"

# 13.x (Granola 7.891) is a Node-API addon: binding.gyp needs node-addon-api's
# headers, and it skips the native build when the package ships a prebuilt
# binary for the host. Prebuilts lack updateHook, so delete them and force the
# build.
rm -rf "$WORK/bs3/prebuilds"
if grep -q node-addon-api "$WORK/bs3/binding.gyp"; then
  ( cd "$WORK/bs3" && npm install --omit=dev --ignore-scripts --no-audit --no-fund \
      --no-package-lock --before="$NPM_BEFORE" --silent >/dev/null ) || die "could not install node-addon-api from npm"
fi

# Use npm exec, not npx: pnpm's npx shim mis-parses "node-gyp rebuild" and fails with
# "You forgot to tell me what to run when the files changes!"
( cd "$WORK/bs3" && CC="$CC" CXX="$CXX" npm exec --yes --before="$NPM_BEFORE" node-gyp -- rebuild --release \
    --runtime=electron --target="$EL_VER" --arch="$EL_ARCH" --force_build=1 \
    --dist-url=https://electronjs.org/headers ) >"$WORK/build.log" 2>&1 \
  || { tail -30 "$WORK/build.log"; die "native build failed (full log: $WORK/build.log)"; }

cp "$WORK/bs3/build/Release/better_sqlite3.node" \
   "$WORK/bs3/build/Release/test_extension.node" "$BS3/build/Release/"


step "Installing launcher and desktop entry"

cat > "$INSTALL_DIR/granola.sh" <<EOF
#!/usr/bin/env bash
DIR="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"

# Chromium's loopback capture lowers the default sink's monitor volume on
# PipeWire, which makes the far side of a call nearly silent. Restore it while
# Granola is running, using event-driven pactl when available and a light
# wpctl/pw-cli poll otherwise.
WATCHER_PID=""
if command -v pactl >/dev/null 2>&1; then
  (
    pactl subscribe 2>/dev/null | while IFS= read -r event; do
      case "\$event" in
        *"on source-output"*)
          sleep 0.5
          sink="\$(pactl info 2>/dev/null | sed -n 's/^Default Sink: //p')"
          [[ -n "\$sink" ]] && pactl set-source-volume "\$sink.monitor" 65536 >/dev/null 2>&1
          ;;
      esac
    done
  ) &
  WATCHER_PID=\$!
elif command -v wpctl >/dev/null 2>&1 && command -v pw-cli >/dev/null 2>&1; then
  (
    while sleep 1; do
      id="\$(wpctl inspect @DEFAULT_AUDIO_SINK@ 2>/dev/null | sed -n 's/^ *id \([0-9][0-9]*\),.*/\1/p' | head -1)"
      [[ -n "\$id" ]] && pw-cli set-param "\$id" Props '{ monitorVolumes: [ 1.0, 1.0 ] }' >/dev/null 2>&1
    done
  ) &
  WATCHER_PID=\$!
fi

# By default Granola picks its platform itself: native Wayland on a Wayland
# session. Wayland does not let an app place its own windows, so the compositor
# places the meeting indicator (GNOME centers it); app-shim/nub-drag.js lets
# you drag it. Built with --xwayland (XWAYLAND=1 below), a Wayland session with
# XWayland runs Granola as an X11 client instead, so the indicator docks to the
# screen edge and Granola's own drag addon moves it (x64 only).
# GRANOLA_OZONE_PLATFORM=x11 or =wayland overrides either default at run time.
XWAYLAND="$XWAYLAND"
case "\${GRANOLA_OZONE_PLATFORM:-}" in
  x11|wayland) OZONE="--ozone-platform=\$GRANOLA_OZONE_PLATFORM" ;;
  *) if [[ "\$XWAYLAND" == 1 && -n "\${WAYLAND_DISPLAY:-}" && -n "\${DISPLAY:-}" ]]; then
       OZONE="--ozone-platform=x11"
     else
       OZONE="--ozone-platform-hint=auto"
     fi ;;
esac

"\$DIR/granola" "\$OZONE" "\$@" &
APP_PID=\$!

cleanup() {
  kill "\$APP_PID" 2>/dev/null
  if [[ -n "\$WATCHER_PID" ]]; then
    pkill -TERM -P "\$WATCHER_PID" 2>/dev/null
    kill "\$WATCHER_PID" 2>/dev/null
  fi
}
trap cleanup EXIT INT TERM

wait "\$APP_PID"
EOF
chmod +x "$INSTALL_DIR/granola.sh"
# granola-update reads this to rebuild with the same choices.
{ [[ "$XWAYLAND" == 1 ]] && echo --xwayland
  [[ "$FIREFOX_NATIVE_HOST" == 1 ]] && echo --firefox
  [[ "$CALL_DETECTION" != 1 ]] && echo --no-call-detection
  true; } > "$INSTALL_DIR/install-flags"

if [[ "$NO_DESKTOP" != 1 ]]; then
mkdir -p "$(dirname "$DESKTOP_FILE")"
cat > "$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Name=Granola
Comment=AI Notepad for meetings
Exec=$INSTALL_DIR/granola.sh %U
Icon=$INSTALL_DIR/granola-icon.png
Terminal=false
Categories=Office;
StartupWMClass=granola
MimeType=x-scheme-handler/granola;
EOF

command -v update-desktop-database >/dev/null && update-desktop-database "$(dirname "$DESKTOP_FILE")" 2>/dev/null || true

command -v xdg-mime >/dev/null && xdg-mime default "$(basename "$DESKTOP_FILE")" x-scheme-handler/granola 2>/dev/null || true
fi


step "Installing the Chrome extension's native messaging host"

# Granola's Chrome extension (speaker detection in Google Meet) reaches the app
# through a native messaging host named com.granola.app. Granola only starts
# its side (a Unix socket) after it finds the host at
# resources/native-host/chrome-extension-host, a macOS binary that is not
# copied, so on Linux it logs "Native host not found" and the extension never
# connects. native-host/ holds a small relay in its place (ported from upstream
# PR 5), run by Granola's own Electron binary.
#
# Granola registers the host only in macOS and Windows browser folders, so the
# manifest is written here, for each Chromium-based browser Granola supports
# whose Linux profile folder exists. Only Granola's published extension may
# start the host.
NATIVE_DIR="$INSTALL_DIR/resources/native-host"
mkdir -p "$NATIVE_DIR"
install -m 755 "$REPO_DIR/native-host/chrome-extension-host" "$NATIVE_DIR/chrome-extension-host"
install -m 644 "$REPO_DIR/native-host/bridge.js" "$NATIVE_DIR/bridge.js"
if [[ "$NO_DESKTOP" != 1 ]]; then
  registered=0
  for browser in google-chrome chromium BraveSoftware/Brave-Browser microsoft-edge vivaldi; do
    dir="${XDG_CONFIG_HOME:-$HOME/.config}/$browser"
    [[ -d "$dir" ]] || continue
    mkdir -p "$dir/NativeMessagingHosts"
    cat > "$dir/NativeMessagingHosts/com.granola.app.json" <<EOF
{
  "name": "com.granola.app",
  "description": "Granola meeting notes - consent messaging",
  "path": "$NATIVE_DIR/chrome-extension-host",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://opaadbjlebbbnmjjgdmdllingedoleml/"]
}
EOF
    info "registered for $browser"
    registered=1
  done
  (( registered )) || info "no Chrome, Chromium, Brave, Edge or Vivaldi profile found; re-run after installing one"
  # Opt-in, best effort: Granola publishes no Firefox add-on. Firefox and Zen
  # read user hosts from ~/.mozilla/native-messaging-hosts (Zen uses the
  # Mozilla path too) and name the allowed add-on by id, not by origin. The id
  # is the one make-zen-addon.sh gives the repackaged extension.
  if [[ "$FIREFOX_NATIVE_HOST" == 1 ]]; then
    dir="$HOME/.mozilla/native-messaging-hosts"
    mkdir -p "$dir"
    cat > "$dir/com.granola.app.json" <<EOF
{
  "name": "com.granola.app",
  "description": "Granola meeting notes - consent messaging",
  "path": "$NATIVE_DIR/chrome-extension-host",
  "type": "stdio",
  "allowed_extensions": ["granola-companion@granola-linux"]
}
EOF
    info "registered for Firefox-based browsers (Zen): $dir/com.granola.app.json"
  fi
else
  info "host installed; an AppImage registers no browser manifest (its path changes every run)"
fi


step "Smoke-testing the native module"

NEED_TABLES_USED=0
grep -qaF 'tables_used(' "$INSTALL_DIR/resources/app.asar" && NEED_TABLES_USED=1

ELECTRON_RUN_AS_NODE=1 NODE_PATH="$INSTALL_DIR/resources/app.asar/node_modules" \
  "$INSTALL_DIR/granola" -e "
    const Database = require('$BS3/lib/index.js');
    const db = new Database('$WORK/smoke.db');
    db.pragma(\"cipher='sqlcipher'\");
    db.pragma(\"key='smoketest'\");
    db.exec('CREATE TABLE t(a)');
    let fired = false;
    // Granola reads the table name from the third argument.
    db.updateHook((op, dbName, table, rowid) => {
      fired = op === 'insert' && dbName === 'main' && table === 't' && rowid === 1;
    });
    db.prepare('INSERT INTO t VALUES (1)').run();
    if (db.prepare('SELECT count(*) c FROM t').get().c !== 1) throw new Error('insert failed');
    if (!fired) throw new Error('updateHook did not fire');
    // Granola 7.821's query cache asks SQLite which tables each query reads.
    // tables_used() needs SQLITE_ENABLE_BYTECODE_VTAB.
    if ($NEED_TABLES_USED) {
      const used = db.prepare('SELECT name FROM tables_used(?)').all('SELECT a FROM t');
      if (!used.some(r => r.name === 't')) throw new Error('tables_used() is missing');
    }
    db.close();
  " || die "smoke test failed, the app would not start"
info "encrypted database, updateHook and tables_used() all work"

# Read the entry point and the autostart shim back through Electron's asar
# loader, which is how the app will see them, and toggle the setting once in
# a scratch config dir.
ELECTRON_RUN_AS_NODE=1 XDG_CONFIG_HOME="$WORK/xdg" "$INSTALL_DIR/granola" -e "
    const fs = require('fs');
    const asar = '$INSTALL_DIR/resources/app.asar';
    const pkg = JSON.parse(fs.readFileSync(asar + '/package.json', 'utf8'));
    if (pkg.main !== 'linux-shim.mjs') throw new Error('package.json main is ' + pkg.main);
    if (!fs.existsSync(asar + '/' + pkg.granolaLinuxMain)) throw new Error('missing ' + pkg.granolaLinuxMain);
    if (!fs.readFileSync(asar + '/linux-shim.mjs', 'utf8').includes(JSON.stringify('./' + pkg.granolaLinuxMain))) throw new Error('shim does not load Granola');
    const app = {};
    require(asar + '/linux-autostart.cjs').install(app);
    app.setLoginItemSettings({ openAtLogin: true });
    if (!app.getLoginItemSettings().openAtLogin) throw new Error('autostart entry not written');
    app.setLoginItemSettings({ openAtLogin: false });
    if (app.getLoginItemSettings().openAtLogin) throw new Error('autostart entry not removed');
    const guard = require(asar + '/linux-login-guard.cjs').createGuard();
    if (!guard.reject('granola://login-complete?code=x')) throw new Error('login guard accepts an unsolicited login-complete');
    guard.noteExternalOpen('https://api.granola.ai/v1/auth?sign_in_click_id=a');
    if (guard.reject('granola://login-complete?code=x&signInClickId=a')) throw new Error('login guard rejects a pending sign-in');
    const nub = require(asar + '/linux-nub-drag.cjs');
    if (nub.isNativeWayland(['--ozone-platform=x11'], { WAYLAND_DISPLAY: 'wayland-0' })) throw new Error('indicator drag region would fight the X11 drag addon');
    const mic = require(asar + '/linux-mic-observer.cjs');
    mic.install();
    if (typeof globalThis.__linuxMic !== 'function') throw new Error('meeting observer not installed');
    const st = mic.newState();
    mic.applyBatch(st, [{ id: 1, type: 'PipeWire:Interface:Node', info: { props: { 'media.class': 'Stream/Input/Audio', 'application.process.binary': 'zoom' } } }]);
    if (mic.micApps(st)[0]?.bundleId !== 'us.zoom.xos') throw new Error('meeting observer does not map apps');
  " || die "the login-item shim is broken"
info "app.asar starts the Linux shim, the login item toggles an autostart entry, the login guard and the indicator drag shim load"

# Stand in for Granola's socket (one JSON message per line), start the host as
# Chrome would, and pass one message each way. HOME picks the socket path.
mkdir -p "$WORK/host-home"
ELECTRON_RUN_AS_NODE=1 HOME="$WORK/host-home" "$INSTALL_DIR/granola" -e "
    const net = require('net'), { spawn } = require('child_process');
    const sock = require('$NATIVE_DIR/bridge.js').socketPath();
    const fail = (m) => { console.error(m); process.exit(1); };
    setTimeout(() => fail('no reply through the host within 20 s'), 20000).unref();
    require('fs').rmSync(sock, { force: true });
    const server = net.createServer((c) => {
      let buf = '';
      c.on('data', (d) => { buf += d; if (buf.endsWith('\n') && JSON.parse(buf).type === 'ping') c.write(JSON.stringify({ type: 'pong' }) + '\n'); });
    }).listen(sock, () => {
      require('fs').chmodSync(sock, 0o600);   // as Granola does; the host refuses a group/other-writable socket
      const host = spawn('$NATIVE_DIR/chrome-extension-host', ['chrome-extension://opaadbjlebbbnmjjgdmdllingedoleml/'], { stdio: ['pipe', 'pipe', 'inherit'] });
      host.stdout.on('data', (d) => {
        if (d.length < 4 || JSON.parse(d.subarray(4, 4 + d.readUInt32LE(0))).type !== 'pong') fail('unexpected reply ' + d);
        host.kill(); server.close(); require('fs').rmSync(sock, { force: true }); process.exit(0);
      });
      const body = Buffer.from(JSON.stringify({ type: 'ping' }));
      const len = Buffer.alloc(4); len.writeUInt32LE(body.length);
      host.stdin.write(Buffer.concat([len, body]));
    });
  " || die "the Chrome extension's native messaging host does not relay messages"
info "the Chrome extension host relays messages both ways"


if [[ "$NO_DESKTOP" == 1 ]]; then
  printf '\n\033[32m✓ Granola %s is built in %s.\033[0m\n' "$APP_VER" "$INSTALL_DIR"
  exit 0
fi

step "Checking the Chromium sandbox"

# Ubuntu 23.10+ blocks unprivileged user namespaces unless an AppArmor profile
# allows them. Without one, Electron falls back to the SUID chrome-sandbox and
# aborts at launch ("chrome-sandbox ... owned by root and has mode 4755").
SANDBOX_OK=1
if [[ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo 0)" == 1 ]]; then
  if [[ "$INSTALL_DIR" != "$HOME/Applications/granola" ]]; then
    SANDBOX_OK=0
    printf '    \033[33mapparmor/granola only covers ~/Applications/granola/granola. Change its path to %s/granola, then install it:\033[0m\n' "$INSTALL_DIR"
  elif ! grep -qsF 'Applications/granola/granola' /etc/apparmor.d/granola; then
    SANDBOX_OK=0
    printf '    \033[33mGranola will not start until this AppArmor profile is installed (needs sudo, once):\033[0m\n'
  fi
  (( SANDBOX_OK )) || printf '      sudo install -m 644 %q /etc/apparmor.d/granola && sudo apparmor_parser -r /etc/apparmor.d/granola\n' "$REPO_DIR/apparmor/granola"
fi
(( SANDBOX_OK )) && info "ok"

printf '\n\033[32m✓ Granola %s is installed.\033[0m\n' "$APP_VER"
(( SANDBOX_OK )) || printf '  Install the AppArmor profile above first.\n'
printf '  Launch it from your application menu, or run:\n    %s\n\n' "$INSTALL_DIR/granola.sh"
