# Native Windows Web App Framework

Build Windows desktop apps out of **Windows PowerShell 5.1 + plain HTML/CSS/JS**, each one shown in **its own WebView2
window** with its own icon and taskbar entry.

Nothing to install. No Node, no build step, no runtime to ship: PowerShell 5.1 and the WebView2 runtime are already on
every Windows 10/11 machine. Copy the folder anywhere and double-click the launcher.

> In code the framework keeps the short name **NativeApp** and the prefix **Nw** (`NativeApp.cmd`, `Register-NwRoute`,
> `$NwState`, the JS global `nw`). Those are the placeholder names that `New-NativeApp.ps1` swaps for your app's own
> name and prefix, so leave them alone in the template.

```
NativeApp.cmd ──► hidden powershell.exe 5.1 ──► app\Start-NativeApp.ps1
                                                   │  HttpListener on 127.0.0.1:<random port>, launch token
                                                   │  request runspace pool + background runspaces
                                                   ├──► window\Show-NwWindow.ps1 (WinForms + WebView2, own icon/taskbar)
                                                   │       └─ loads http://127.0.0.1:<port>/?t=<token>  (falls back to the default browser)
                                                   └──► stops when the window/page stops sending heartbeats
```

## Requirements

- Windows 10 or 11 with **Windows PowerShell 5.1** (`powershell.exe`). PowerShell 7 is not used.
- The **Microsoft Edge WebView2 runtime**, which Windows 11 includes. Without it the app opens in the default browser.
- **Pester 5** to run the tests (optional).

The WebView2 SDK assemblies (1.0.4314.35) ship in `app\window\lib\`.

## Try the demo

```powershell
.\NativeApp.cmd                  # the app in its own window
.\NativeApp.cmd -Window Browser  # the same app in the default browser
```

The demo has job cards (streamed output, cancel, approve/deny), a system view, a chat tab, settings and secrets. It
shuts down about 15 s after you close the window, or straight away when you click **Quit**.

## Start a new app

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File New-NativeApp.ps1 -Name DiskDoctor -Prefix Dd
```

This copies the framework to `M:\VAULT-X\Projects\DiskDoctor` (or `-Destination`) and renames everything:
`NativeApp` → `DiskDoctor`, the `Nw` prefix → `Dd` (`Register-DdRoute`, `$DdState`, `Show-DdWindow.ps1`), the header
`X-NW-Token` → `X-DD-Token` and the JS global `nw` → `dd`. It then draws a new icon (`-IconText`, `-IconColor`).
`data\`, `dist\`, `.git\` and the scaffolder itself are not copied. Then:

```powershell
DiskDoctor\DiskDoctor.cmd                                                              # run it
powershell -NoProfile -ExecutionPolicy Bypass -File DiskDoctor\tests\Run-Tests.ps1     # tests
powershell -NoProfile -File DiskDoctor\build\Build-DiskDoctor.ps1 -Zip                 # portable folder + zip in dist\
```

Delete the demo (`app\actions\*.ps1`, `ui\jobs.js`, `ui\system.js`, `routes\system.ps1`) once you have your own
features. Keep the AI layer (`core\Ai.ps1`, `core\Chat.ps1`, `routes\ai.ps1`, `ui\ai.js`, `ui\chat.js`) and call
`Invoke-NwAiTurn` from your own code.

## What's in it

| Capability | Where | Demo |
|---|---|---|
| Launcher: hidden server, no console window, mark-of-the-web unblock on first run | `NativeApp.cmd` | double-click |
| Own window: WebView2 in WinForms, icon, taskbar identity, dark title bar, DPI-aware, no password/autofill prompts, `target=_blank` links open the real browser | `app\window\Show-NwWindow.ps1`, `core\Window.ps1` | – |
| Default-browser fallback when WebView2 is missing (or `-Window Browser`) | `core\Window.ps1` | `NativeApp.cmd -Window Browser` |
| Local server: random loopback port, 256-bit token → HttpOnly cookie, Host check (DNS rebinding), header required on POST (CSRF), strict CSP, path-traversal-safe static files | `core\Http.ps1`, `core\Server.ps1` | – |
| Route table (`Register-NwRoute GET '^/api/x/(\w+)$' { param($Http) ... }`) | `core\Http.ps1`, `routes\*.ps1` | `routes\system.ps1` |
| Server → UI events over SSE, replay on reconnect (`Last-Event-ID`) | `core\Events.ps1`, `ui\app.js` | job cards survive a reload |
| Background work in its own runspace; HTTP returns 202 at once | `Start-NwBackground` in `core\Server.ps1` | every job |
| Child process with live stdout/stderr streaming, exit codes, UTF-8 | `Invoke-NwJobProcess` in `core\Jobs.ps1` | Count slowly, Fail on purpose |
| Cancel = kill the whole process tree | `Stop-NwProcessTree` | Cancel on Count slowly |
| Approve / Deny: a runspace blocks until the user decides | `Invoke-NwJob` | Clean scratch folder |
| Settings: declared, typed, validated, atomic JSON file, auto-generated UI | `core\Settings.ps1`, `ui\settings.js` | Settings dialog |
| Secrets: DPAPI-encrypted, only masked values reach the UI | `core\Secrets.ps1` | Settings → Secrets |
| Lifetime: heartbeat from window + page; quits ~15 s after the window closes; Quit button | `Invoke-NwServerLoop`, `routes\core.ps1` | Quit |
| Single instance per data folder (lock file, message box) | `Start-NativeApp.ps1` | launch twice |
| Portable: all writes (settings, log, WebView2 profile, `%TEMP%` of children) stay under `data\` | `Start-NativeApp.ps1` | – |
| AI engines: Claude Code or Codex (your own sign-in, detected automatically), or an Anthropic / OpenAI / OpenRouter API key; per-engine model, system prompt, default engine | `core\Ai.ps1`, `routes\ai.ps1`, `ui\ai.js` | Settings → AI engines |
| Chat screen: streamed replies, any engine per message, whole history sent each turn, Stop, Clear, tokens/cost per reply | `core\Chat.ps1`, `ui\chat.js` | Chat tab |
| One-off AI call from code, streamed into a job card | `actions\ai-prompt.ps1` | Test AI prompt |
| Dark/light theme tokens, per-viewer choice in `localStorage` | `ui\app.css`, `ui\theme.js` | theme button |
| Portable build + zip; icon generator | `build\` | – |
| Tests that drive the real server over HTTP (no window opens) | `tests\` | `tests\Run-Tests.ps1` |

## Layout

```
NativeApp.cmd          launcher (CRLF)
New-NativeApp.ps1      scaffolds a new app from the framework
app\
  Start-NativeApp.ps1  entry point: state, single-instance lock, listener, token, window, server loop
  core\                the framework itself; change rarely
  routes\              HTTP API, one file per area
  actions\             one file per action the UI can run (demo)
  window\              WinForms + WebView2 window host and the WebView2 SDK
  ui\                  index.html, app.css, app.js (the `nw` object) and one .js file per feature
build\                 portable build + zip, icon generator
docs\architecture.md   runtime model, HTTP API, recipes, PS 5.1 rules, known limits
tests\                 Pester 5 tests that drive the real server over HTTP
data\                  runtime only, git-ignored
```

## Rules that keep it working

- Everything runs under **Windows PowerShell 5.1**: no `??`, ternaries or `&&`. Keep `.ps1` files ASCII and `.cmd`
  files CRLF.
- `$NwState` holds data only, never scriptblocks. New functions go in `app\core\` or `app\routes\` so every runspace
  loads them.
- The UI runs under a strict CSP: no inline script and no `on*=` handlers. New UI code is a new `.js` file that uses
  the `nw` object from `ui\app.js`.
- Secret plaintext never goes to the UI.

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```

The tests start the real server in a hidden PowerShell 5.1 process with a temporary data folder and drive it over
HTTP. No window opens.

## Further reading

Read [`docs/architecture.md`](docs/architecture.md) before extending the framework. It covers the runtime model, the
event stream, the HTTP API, recipes for routes, events, actions, settings, secrets and UI scripts, and where to look in
Knucklehead (`M:\VAULT-X\Projects\knuckleHead`) for bigger features. The framework is Knucklehead's with the
troubleshooting features taken out and a small demo in their place that uses every mechanism once.
