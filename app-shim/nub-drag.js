'use strict';
// Native Wayland only: let the compositor move Granola's meeting indicator.
//
// Granola docks the indicator ("Nub" window) with setBounds and drags it with
// electron-click-drag-plugin (Xlib). Wayland ignores both, so the indicator
// opens where the compositor puts it and cannot be moved. A
// -webkit-app-region: drag area hands the move to the compositor instead.
// Real controls (buttons, links, inputs, tabs, resize handles) stay no-drag so
// they keep working. The pill's own click areas are plain divs and become part
// of the drag area: on native Wayland, pressing the pill moves it instead of
// opening Granola.
//
// Under X11 (including XWayland, GRANOLA_OZONE_PLATFORM=x11) nothing changes: the
// drag addon wrapper in granola-linux.sh uses the same X11 test, so exactly one
// of the two mechanisms is active.

const NUB_TITLE = 'Nub';

const CSS = `
body { -webkit-app-region: drag; }
button, a, input, textarea, select, [role="button"], [role="tab"],
[role="textbox"], [contenteditable], [data-nub-resize], .no-drag {
  -webkit-app-region: no-drag;
}`;

// Same test as the drag addon wrapper's useNative (granola-linux.sh).
function isX11(argv = process.argv, env = process.env) {
  return argv.includes('--ozone-platform=x11') ||
    (!env.WAYLAND_DISPLAY && !!env.DISPLAY && env.XDG_SESSION_TYPE !== 'wayland');
}

function isNativeWayland(argv = process.argv, env = process.env) {
  if (isX11(argv, env)) return false;
  return argv.includes('--ozone-platform=wayland') || !!env.WAYLAND_DISPLAY;
}

function attach(win) {
  if (win.getTitle() !== NUB_TITLE) return false;
  const wc = win.webContents;
  wc.on('dom-ready', () => {
    Promise.resolve(wc.insertCSS(CSS)).catch((e) =>
      console.error('granola-linux: could not add the indicator drag region', e));
  });
  return true;
}

function install(app, { argv = process.argv, env = process.env } = {}) {
  if (!isNativeWayland(argv, env)) return false;
  app.on('browser-window-created', (_event, win) => attach(win));
  return true;
}

module.exports = { CSS, NUB_TITLE, isX11, isNativeWayland, attach, install };
