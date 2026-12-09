# Granola on Linux

**Current Granola**
- Builds Granola 7.925.0 (Electron 45.5, better-sqlite3-multiple-ciphers 13.2). Since 7.925 Granola's main process is an ES module (`"type": "module"`), its bundle is no longer minified, and its UI images sit in `resources/ui-media` outside `app.asar`; the build handles all three.
- Builds 7.891 (Electron 45, better-sqlite3-multiple-ciphers 13.x). [#23](https://github.com/tirtha4/Granola-for-Linux/pull/23)
- Builds 7.749+, which no longer ships the source of its SQLite fork, from a patched npm release. [#22](https://github.com/tirtha4/Granola-for-Linux/pull/22)
- Clear error for the stub installer `.dmg`, with the link to the full one. [#14](https://github.com/tirtha4/Granola-for-Linux/pull/14)

**App fixes**
- Runs as a packaged app, so sign-in uses `granola://`. [#16](https://github.com/tirtha4/Granola-for-Linux/pull/16)
- System audio capture through Chromium's loopback. [#19](https://github.com/tirtha4/Granola-for-Linux/pull/19)
- Clicking the meeting indicator no longer quits the app on Wayland. [#17](https://github.com/tirtha4/Granola-for-Linux/pull/17)
- "Open Granola when you log in" works, through `~/.config/autostart/granola.desktop`.
- White tray icon that shows on dark panels (GNOME needs the AppIndicator extension).
- Granola's real app icon in the launcher. [#8](https://github.com/tirtha4/Granola-for-Linux/pull/8)

**Install and security**
- AppArmor profile for Ubuntu 23.10+. [#15](https://github.com/tirtha4/Granola-for-Linux/pull/15)
- Electron download checked against its published SHA-256. [#1](https://github.com/tirtha4/Granola-for-Linux/pull/1)
- npm build tools must be at least 7 days old. [#18](https://github.com/tirtha4/Granola-for-Linux/pull/18)
- `npm exec` instead of `npx`, finds g++ 16+, valid desktop entry. [#12](https://github.com/tirtha4/Granola-for-Linux/pull/12), [#2](https://github.com/tirtha4/Granola-for-Linux/pull/2)
- arm64 builds (untested). [#10](https://github.com/tirtha4/Granola-for-Linux/pull/10), [#11](https://github.com/tirtha4/Granola-for-Linux/pull/11)

[Granola](https://www.granola.ai) only ships for macOS and Windows. It is an Electron app though, so the macOS `.dmg` already holds all of the app's JavaScript, which runs anywhere. It is just attached to a macOS runtime. This repo swaps in the Linux runtime and fixes what breaks. You get a real Linux app. No Wine, no VM, no emulation.

![Granola running on Linux](docs/screenshot.png)

## Run it

1. Install what you need:
   - Debian/Ubuntu: `sudo apt install g++-11 nodejs npm python3 curl make patch`
   - Arch: `sudo pacman -S 7zip base-devel nodejs npm python curl`
   - Fedora: `sudo dnf install p7zip gcc-c++ make nodejs npm python3 curl patch`
2. Run `./granola-linux.sh`. It downloads the latest full `.dmg` (`https://api.granola.ai/v1/download-latest?full_dmg=true`) into `.cache/`. To use a `.dmg` or `.zip` you already have, pass it: `./granola-linux.sh Granola.dmg`. The button on [granola.ai/download](https://www.granola.ai/download) gives a ~700 KB stub installer that only works on macOS, not the full `.dmg`.
3. On Ubuntu 23.10 or newer (anywhere `kernel.apparmor_restrict_unprivileged_userns` is `1`), install the AppArmor profile once. The script prints this command if the profile is missing: `sudo install -m 644 apparmor/granola /etc/apparmor.d/granola && sudo apparmor_parser -r /etc/apparmor.d/granola`
4. Open Granola from your app menu and sign in

That is it. The script installs to `~/Applications/granola`, adds a desktop entry, registers the `granola://` sign-in handler and the Chrome extension's native messaging host, and tests the build before it tells you it worked. Run `./uninstall.sh` to undo it.

`./granola-linux.sh --help` lists the options: `--install-dir DIR` to install somewhere else, `--xwayland` (see the meeting indicator below), `--firefox` (see Zen below), `--no-call-detection` (see detecting calls below), `--no-desktop`. You need x86-64 or arm64 (arm64 is untested) and g++ 11 or newer.

If your distro packages a modern `7zz` (Arch's `7zip`, for example), the script uses it and skips the download from 7-zip.org entirely. Only `p7zip`-era builds are too old — see step 1 under *Build it yourself*.

Tested on:

| Distro | Granola | Electron |
|---|---|---|
| Pop!\_OS (Ubuntu 20.04 base, glibc 2.32) | 7.452.1 | 42.7.0 |
| Arch (Omarchy, glibc 2.42, gcc 16) | 7.522.2 | 42.7.0 |
| Ubuntu 26.04 (glibc 2.43, gcc 15) | 7.821.0 | 45.2.3 |
| Ubuntu 26.10 (glibc 2.44, gcc 15) | 7.891.3 | 45.5.0 |
| Ubuntu 26.10 (glibc 2.44, gcc 15) | 7.925.0 | 45.5.0 |

## AppImage

`./make-appimage.sh Granola.dmg [output.AppImage]` builds the same app and packages it as a local AppImage (default `./Granola-<version>-<arch>.AppImage`). It downloads appimagetool 1.9.1 and the AppImage runtime from their GitHub releases, checks both against pinned SHA-256 sums, and uploads nothing. The AppImage adds no desktop entry or `granola://` handler; use your AppImage integration tool for that.

- Granola's own updater stays off inside it: Granola publishes no Linux feed.
- "Open Granola when you log in" starts the AppImage file.
- The Chromium sandbox stays on. On Ubuntu 23.10+ (user namespaces restricted) it cannot start, because an AppImage mounts at a new `/tmp/.mount_*` path each run and no path-based AppArmor profile fits. Use `granola-linux.sh` and its profile there rather than `--no-sandbox`, which would turn the sandbox off for an app that renders remote content.

## Updates

`./granola-update` checks Granola's macOS update feed (`https://api.granola.ai/v1/check-for-update/latest-mac.yml`, the one Granola's own updater reads). When it lists a newer version than the one installed, it downloads that release's universal `.zip` (the feed now also lists x64 and arm64 ones), checks it against the SHA-512 the feed gives for it (and stops if it does not match), and runs `granola-linux.sh` on it. `granola-linux.sh` accepts that `.zip` as well as the `.dmg`. No sudo.

- `./granola-update --check` only prints the installed and latest versions.
- `./granola-update --appimage ~/Apps/Granola.AppImage` updates an AppImage from `make-appimage.sh` instead. It builds the new one next to it and renames it over the old file.
- It does not touch a normal install while Granola is running, since the rebuild replaces the install folder. It says so (and sends a desktop notification) and exits; quit Granola and run it again.
- It rebuilds with the `--xwayland`, `--firefox` and `--no-call-detection` choices the install was built with (saved in `install-flags` in the install folder). Set `INSTALL_DIR=` if you installed with `--install-dir`. Running it again when up to date does nothing.

To check daily, install the systemd user timer (off unless you do this):

```sh
mkdir -p ~/.config/systemd/user
sed "s|@REPO_DIR@|$PWD|" systemd/granola-update.service > ~/.config/systemd/user/granola-update.service
cp systemd/granola-update.timer ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now granola-update.timer
```

The service runs with systemd's `PATH`. If `node` comes from nvm or a similar tool, add an `Environment=PATH=...` line to the service (the file shows how). For an AppImage, add `--appimage <file>` to `ExecStart`. Logs: `journalctl --user -u granola-update`. Remove it with `systemctl --user disable --now granola-update.timer`.

## Zen

Opt-in and best effort: Granola publishes no Firefox add-on and does not support this. Chrome, Chromium, Brave, Edge or Vivaldi work without any of it.

1. `./make-zen-addon.sh` downloads Granola's Chrome extension ("Granola Companion") from Google's update service on your machine, checks it against the version and SHA-256 pinned in the script (it stops if either differs, for example after a new release), and writes `./granola-companion-<version>.xpi`: the same extension with a Firefox add-on id, `background.scripts` instead of Chrome's service worker, and no Chrome-only keys. Nothing is uploaded, and the repo holds none of Granola's code.
2. In Zen, set `xpinstall.signatures.required` to `false` in `about:config`. This lets every unsigned add-on install, not only this one.
3. Install the `.xpi` from `about:addons` (gear menu, *Install Add-on From File*).
4. Run `./granola-linux.sh --firefox`. That also writes `~/.mozilla/native-messaging-hosts/com.granola.app.json` (Zen reads the Mozilla folder on Linux), allowing only the add-on id from step 1. `./uninstall.sh` removes it.

The add-on does not update itself: when Granola releases a new extension, the pinned checksum stops matching; check the new version, update `VERSION` and `SHA256` in the script, and build and install again. A Flatpak or Snap Zen cannot start the host from its sandbox; the AppImage or tarball can.

## CI

`.github/workflows/check.yml` runs on pushes and pull requests to `main`, daily, and on demand. It reads Granola's update feed, downloads that version's full `.dmg`, runs `granola-linux.sh` with its self-test and `make-appimage.sh`, plus `shellcheck`, the unit tests, and `granola-update --check` against the feed. The job name shows the Granola version. It uploads no artifacts and caches nothing, since the `.dmg` and the built app are Granola's code. A failed daily run opens (or comments on) one issue.

## What works

| | |
|---|---|
| ✅ | Notes, editor, sync, AI features, and search. The core app. |
| ✅ | Sign-in with Google, Microsoft, or SSO |
| ⚠️ | Adding a second account. Granola only accepts the `granola://login-complete` link from the browser on its "login in progress" screen, so a second account could stay on the sign-in screen (upstream [#6](https://github.com/tirtha4/Granola-for-Linux/pull/6)). The script drops that screen check and `app-shim/login-guard.js` accepts the link only within 10 minutes of Granola opening its own sign-in page (once per sign-in). Tested with a stand-in link on Granola 7.891.3; a real second-account sign-in is not yet verified. |
| ✅ | Encrypted local database that survives restarts |
| ✅ | Microphone recording |
| ✅ | Open Granola when you log in. The setting writes or removes `~/.config/autostart/granola.desktop`. On a fresh install Granola turns it on at first launch, as on macOS and Windows. |
| ✅ | Closing the window hides Granola to the tray. The script turns Granola's black macOS tray icon white so it shows on dark panels. Quit from the tray menu. On GNOME the tray needs the AppIndicator extension (Ubuntu enables it by default); without it no tray icon shows, and a closed window comes back by launching Granola again. |
| ⚠️ | System audio capture through Chromium's output loopback, so the other side of a call is transcribed too. Tested by the author of [#19](https://github.com/tirtha4/Granola-for-Linux/pull/19) on Electron 44. With Granola 7.891.3 the capture opens a live "System audio" track on PipeWire; transcribing a real call is not yet verified. |
| ✅ | Meeting indicator. Wayland does not let an app place its own windows, so on a Wayland session the indicator sat in the middle of the screen and could not be moved. By default Granola runs as a native Wayland app: the compositor places the indicator (GNOME centers it) and you can drag it, since `app-shim/nub-drag.js` hands the move to the compositor; native Wayland never calls the drag addon, which used to quit the app on click. Install with `./granola-linux.sh --xwayland` (or set `GRANOLA_OZONE_PLATFORM=x11` for one run) to run Granola through XWayland instead, so the indicator docks to the screen edge and Granola's own drag addon moves it (x64 only: Granola ships no arm64 build of the drag addon). |
| ❌ | Apple Calendar (EventKit). Google and Microsoft calendars still work, since those run on the server. |
| ⚠️ | Global hotkeys. On Linux Granola registers only Alt+Space (Quick Chat), and only when its server-side `quick_chat` flag is on. Not verified to fire, on X11 or Wayland. |
| ⚠️ | Speaker detection through Granola's Chrome extension. Granola ships its native messaging host (`com.granola.app`) only for macOS and Windows, so it logged "Native host not found" and never opened its extension socket. The script installs a small relay in its place (`native-host/`, run by Granola's own Electron binary; ported from upstream [#5](https://github.com/tirtha4/Granola-for-Linux/pull/5)) and registers it for Chrome, Chromium, Brave, Edge and Vivaldi profiles in `~/.config`, allowing only Granola's published extension. Snap and Flatpak browsers are not covered, nor is the AppImage. With Granola 7.891.3 the app opens its socket and answers through the relay; speaker labels in a real Google Meet call are not yet verified. |
| ⚠️ | Speaker detection in Zen (or Firefox), opt-in and best effort. Granola publishes no Firefox add-on, so `./make-zen-addon.sh` repackages its Chrome extension (see *Zen*). Caveats: Zen must allow unsigned add-ons (`xpinstall.signatures.required=false`), which applies to every add-on, not only this one; the add-on never updates itself; the extension reads its own id (`runtime.id`) and was only checked to need no Chrome id for its native connection; Zen has an open native-messaging handshake bug ([zen-browser/desktop#16985](https://github.com/zen-browser/desktop/issues/16985)). Tested: a headless Zen 1.22.3b loaded the add-on and it connected to Granola 7.891.3; a real Google Meet call is not yet verified. |
| ⚠️ | Detecting calls and starting automatically. Granola notices a call when an app starts using the mic, but on Linux it never saw one. `app-shim/mic-observer.js` reads which apps record from the mic from PipeWire (`pw-dump --monitor`, in `pipewire-bin` on Debian/Ubuntu) and reports them as Granola's macOS app ids: Zoom, Slack, Teams (`teams-for-linux`), Discord, Webex, and the Firefox, Zen, Chrome/Chromium, Brave, Edge, Vivaldi and Opera browsers, Flatpaks included. A call then shows Granola's "Meeting detected" notification. The build also shows the beta toggle **Settings → Preferences → "Start Granola automatically for online meetings"**, which Granola offers only to some accounts (flag `auto_start_opt_in_flow`); turn it on and detected calls start transcribing after Granola's countdown. As on macOS, any mic use in a browser counts, not only calls. Install with `--no-call-detection` to leave all of this off. Tested with a stand-in capture on Granola 7.925; a real call is not yet verified. |
| ✅ | Updates. Granola's own updater does nothing on Linux; `./granola-update` (or its optional daily timer) rebuilds from the newest release instead. See *Updates*. |

## Build it yourself

If you would rather not run the script, the conversion takes six steps:

1. Extract the `.dmg` with a modern `7zz`. The `p7zip` in most distros cannot read its LZFSE compression.
2. Read the Electron version out of `Electron Framework.framework/.../Info.plist`, then download that exact Linux build.
3. Unzip the Linux runtime into your install folder and delete `resources/default_app.asar`.
4. Copy `app.asar`, `app.asar.unpacked`, `icons/` and (7.925 and later) `ui-media/` from the bundle into the runtime's `resources/`. Skip every Mac binary, since they all sit behind `darwin` checks.
5. Patch `app.asar`: make the platform string report `Windows` (Granola's API returns a 500 error for `platform=linux`, so sign-in fails without this) and switch the Linux display-media fallback from a silent fake loopback source to Chromium's real `loopback` capture.
6. Rebuild `better-sqlite3-multiple-ciphers` for Linux using g++ 11 or newer. Granola's version adds an `updateHook()` that no public build has. Granola 7.452 ships the C++ source inside `app.asar.unpacked`. Granola 7.821 and later ship only the macOS binary, so the script builds the npm release with `patches/better-sqlite3-multiple-ciphers-<version>.patch`. The patch adds `updateHook()` and turns on `SQLITE_ENABLE_BYTECODE_VTAB` (Granola's query cache calls `tables_used()`). The 12.x patch (Granola 7.821) also makes the code build against V8 15 in Electron 45; 13.x (Granola 7.891) is a Node-API addon and needs no such fix, but needs `node-addon-api` and a forced build so its bundled prebuilts are not used.

The script also points `app.asar`'s entry point at a small `linux-shim.mjs`, which runs `app-shim/main.js` (as `linux-setup.cjs`) and then Granola's own main. `app-shim/main.js` backs Electron's login-item API with an XDG autostart entry, gates `granola://login-complete` links (`app-shim/login-guard.js`) and starts the Linux call detector (`app-shim/mic-observer.js`); `node --test tests/*.test.js` tests them. The shims are `.cjs` because Granola's `package.json` says `"type": "module"` since 7.925. Four of those six fail with errors that do not point at the real cause. `granola-linux.sh` has the exact commands, with comments explaining each one.

## Notes

- Nothing here gets around licensing or sign-in. You use your own account and the app talks to Granola's real servers. The only patches are a platform label their API refuses to accept and a Linux audio source selection that Granola gets wrong.
- Granola's code belongs to Granola. Do not commit `app.asar` or the `.dmg`. The `.gitignore` covers both.
- System audio uses Chromium's loopback of the default output. Chromium lowers that monitor's capture volume on PipeWire, so the launcher watches for new capture streams and restores it while Granola runs (using `pactl`, or `wpctl`/`pw-cli` when `pactl` is not installed). Without `pactl` (Debian/Ubuntu package `pulseaudio-utils`), it polls once a second.
- Running the script again is safe. It keeps the current install (as `INSTALL_DIR.old`) until the new build passes its self-test, puts it back if the build fails, and leaves your notes in `~/.config/Granola` alone.
- `./uninstall.sh --purge` also removes the local notes cache and login.

## Credits

This project builds on other people's work:

- [Tirtha Sarker (tirtha4)](https://github.com/tirtha4) wrote the original [Granola-for-Linux](https://github.com/tirtha4/Granola-for-Linux) and its approach: run the JavaScript from Granola's macOS app on the Linux Electron runtime.
- [Santiago Castro (bryant1410)](https://github.com/bryant1410/Granola-for-Linux) kept it building with newer Granola releases (7.821 and Electron 45), stopped the meeting indicator from quitting the app on Wayland, and brought together the upstream fixes below.
- The authors of the upstream pull requests linked above:
  - [jason-c-dev](https://github.com/jason-c-dev): Electron checksum verification ([#1](https://github.com/tirtha4/Granola-for-Linux/pull/1)), newer GCC detection and desktop entry fixes ([#2](https://github.com/tirtha4/Granola-for-Linux/pull/2))
  - [TigerWolf](https://github.com/TigerWolf) (Kieran): the Chrome extension's native messaging host that `native-host/bridge.js` is ported from ([#5](https://github.com/tirtha4/Granola-for-Linux/pull/5))
  - [webscience2](https://github.com/webscience2): second-account sign-in ([#6](https://github.com/tirtha4/Granola-for-Linux/pull/6))
  - [shawnyeager](https://github.com/shawnyeager): the Arch/Omarchy port ([#8](https://github.com/tirtha4/Granola-for-Linux/pull/8)) and the meeting indicator click fix ([#17](https://github.com/tirtha4/Granola-for-Linux/pull/17))
  - [BigRedS](https://github.com/BigRedS): arm64 support ([#10](https://github.com/tirtha4/Granola-for-Linux/pull/10), [#11](https://github.com/tirtha4/Granola-for-Linux/pull/11))
  - [sieg-i](https://github.com/sieg-i): `npm exec` instead of `npx` ([#12](https://github.com/tirtha4/Granola-for-Linux/pull/12))
  - [regrog](https://github.com/regrog): stub installer detection ([#14](https://github.com/tirtha4/Granola-for-Linux/pull/14)), the AppArmor profile ([#15](https://github.com/tirtha4/Granola-for-Linux/pull/15)) and running as a packaged app ([#16](https://github.com/tirtha4/Granola-for-Linux/pull/16))
  - [bcbernardo](https://github.com/bcbernardo): security hardening ([#18](https://github.com/tirtha4/Granola-for-Linux/pull/18))
  - [marcelofrayha](https://github.com/marcelofrayha): system audio capture ([#19](https://github.com/tirtha4/Granola-for-Linux/pull/19))
  - [blitz-robert](https://github.com/blitz-robert): building Granola 7.749+'s SQLite fork from patched npm source ([#22](https://github.com/tirtha4/Granola-for-Linux/pull/22))
  - [moafred](https://github.com/moafred): Granola 7.891 support and daily updates ([#23](https://github.com/tirtha4/Granola-for-Linux/pull/23))
