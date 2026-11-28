# Native Windows Web App Framework (NativeApp)

Native-window Windows web app: Windows PowerShell 5.1 local server + HTML/CSS/JS UI in its own WebView2 window.
Template derived from Knucklehead. Read `docs/architecture.md` before changing anything; recipes for routes, events,
actions, settings, secrets and UI scripts are there.

- Everything must run under **Windows PowerShell 5.1** (`powershell.exe`), not PS7: no `??`, ternaries or `&&`.
  Keep `.ps1` files ASCII; `.cmd` files CRLF.
- `$NwState` holds data only, never scriptblocks. New functions go in `app\core\` or `app\routes\` so every runspace loads them.
- The UI has a strict CSP: no inline script or `on*=` handlers. New UI code = a new `.js` file using the `nw` object (`ui\app.js`).
- Never send secret plaintext to the UI.
- Run the tests after changes: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1`
  (they drive the real server over HTTP; no window opens).
