'use strict';
// Linux fixes added by granola-linux.sh, installed as linux-setup.cjs. The
// app's entry point, linux-shim.mjs, imports this first and Granola's own main
// process second. The .cjs name keeps this CommonJS even when Granola's
// package.json says "type": "module" (7.925 and later).

if (process.platform === 'linux') {
  const { app } = require('electron');
  const appImage = process.env.APPIMAGE;

  if (appImage) {
    // Inside an AppImage built by make-appimage.sh. Granola's updater
    // (electron-updater) switches to AppImage mode when APPIMAGE is set, but
    // Granola publishes no Linux feed. Hide the variable from it, so it logs
    // "APPIMAGE env is not defined" and does nothing, as in a normal install.
    delete process.env.APPIMAGE;
    console.log("granola-linux: running from an AppImage, Granola's auto-updater is off");

    // app.relaunch() would start the binary inside the AppImage mount, which
    // goes away when this process exits. Relaunch the AppImage file instead.
    const relaunch = app.relaunch.bind(app);
    app.relaunch = (opts = {}) => relaunch({
      ...opts,
      execPath: appImage,
      args: opts.args ?? process.argv.slice(1),
    });
  }

  require('./linux-autostart.cjs').install(app, appImage ? { launcher: appImage } : {});
  require('./linux-login-guard.cjs').install(require('electron'));
  require('./linux-nub-drag.cjs').install(app);
  require('./linux-mic-observer.cjs').install();
}
