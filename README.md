<p align="center">
  <img src="./assets/readme/hero.webp" width="100%" alt="Native Windows Web App Framework: agent-ready desktop apps for Windows automation, built from PowerShell 5.1, WebView2 and HTML/CSS/JS">
</p>

<p align="center">
  <a href="#built-for-agents-in-both-directions"><b>Built for agents</b></a> &nbsp;·&nbsp;
  <a href="#how-it-works"><b>How it works</b></a> &nbsp;·&nbsp;
  <a href="#tech-stack"><b>Tech stack</b></a> &nbsp;·&nbsp;
  <a href="#quick-start"><b>Quick start</b></a> &nbsp;·&nbsp;
  <a href="#start-a-new-app"><b>New app</b></a>
</p>

<p align="center">
  <img src="./assets/readme/showcase.webp" width="100%" alt="Two windows of the demo app: the Chat tab with a streamed Claude Code reply showing model, tokens and cost, and the Jobs tab with a failed job (exit 7) and a finished job that streamed ten lines">
  <br>
  <sub>The included demo app: a Claude Code reply in the chat, and PowerShell jobs streaming their output.</sub>
</p>

**Native Windows Web App Framework** is a framework for building real Windows desktop tools out of
**Windows PowerShell 5.1** and **plain HTML/CSS/JS**. Each app runs in its own WebView2 window with its own icon and
taskbar entry. PowerShell gives it full reach into the machine, and the web layer gives it any interface you can draw.
It's designed to be built by coding agents and to call coding agents. Claude Code and Codex are one function call away.

There's nothing to install. PowerShell 5.1 and the WebView2 runtime already ship with Windows 10/11. Copy the folder
anywhere and double-click `NativeApp.cmd`.

## Built for agents, in both directions

<p align="center">
  <img src="./assets/readme/agents.svg" width="100%" alt="Agents build the app (CLAUDE.md rules, recipes, one file per feature, 47 HTTP tests); the app calls agents through Invoke-NwAiTurn (Claude Code, Codex, Anthropic, OpenAI, OpenRouter)">
</p>

**Agents build it.** The framework is laid out so Claude Code or Codex can add a feature without breaking anything:

- `CLAUDE.md` holds the hard rules: PS 5.1 syntax only, data-only shared state, no inline script, no secret plaintext in the UI.
- [`docs/architecture.md`](docs/architecture.md) has a copy-ready recipe for every extension point: route, event, action,
  setting, secret, UI script.
- Each feature is one self-registering file: `routes\*.ps1`, `actions\*.ps1`, `ui\*.js`. An agent adds a file and
  doesn't have to edit a central list.
- 47 Pester tests drive the real server over HTTP with no window. An agent can check its own change in about 40 seconds.
- `New-NativeApp.ps1` creates a fully renamed new app in one command.

**Apps use agents.** `Invoke-NwAiTurn` is one call over five engines, with streamed text, cancellation, and tokens and
cost per reply:

| Engine | How it connects | Sign-in |
|---|---|---|
| **Claude Code** | `claude -p --output-format stream-json` | your existing CLI sign-in, detected automatically |
| **Codex** | `codex exec --json` (read-only sandbox, no shell) | your existing CLI sign-in, detected automatically |
| Anthropic API | `POST /v1/messages`, SSE | API key, DPAPI-encrypted |
| OpenAI API | `POST /v1/chat/completions`, SSE | API key, DPAPI-encrypted |
| OpenRouter | `POST /api/v1/chat/completions`, SSE | API key, DPAPI-encrypted |

```powershell
# app\actions\ai-prompt.ps1 (trimmed): stream an agent's reply into a job card
$r = Invoke-NwAiTurn -Engine (Resolve-NwAiEngine '') `
        -Messages @(@{ role = 'user'; content = $A.prompt }) `
        -OnText      { param($Delta) Write-NwJobOutput $Job $Delta } `
        -IsCancelled { [bool]$Job.cancel_requested }
"$($r.model): $($r.usage.output_tokens) tokens, `$$($r.usage.cost_usd)"
```

## Why a web UI on top of PowerShell

PowerShell already reaches everything on a Windows machine: files, the registry, services, processes, scheduled tasks,
event logs, WMI/CIM, COM and the whole .NET Framework. What it lacks is a good interface. WinForms is dated and a
console isn't something you can hand to a colleague.

This framework keeps PowerShell as the engine and makes the interface a web page. You get layouts, tables, live logs,
forms, theming and anything else HTML can do. It runs in a real native window, it's served only on loopback behind a
launch token, and there's no Electron, Node or bundler involved.

## How it works

<p align="center">
  <img src="./assets/readme/how-it-works.webp" width="100%" alt="How it works in four steps: 1 Launch, NativeApp.cmd starts a hidden PowerShell 5.1; 2 Serve, a token-locked server on 127.0.0.1; 3 Show, a WebView2 window loads the HTML UI; 4 Think, Claude Code, Codex or an API streams in">
</p>

1. **Launch.** `NativeApp.cmd` starts a hidden Windows PowerShell 5.1 with no console window and unblocks downloaded files on the first run.
2. **Serve.** `Start-NativeApp.ps1` opens an `HttpListener` on a random `127.0.0.1` port with a 256-bit launch token.
   Requests run in a runspace pool, and long work runs in background runspaces.
3. **Show.** A WinForms host opens a WebView2 window on `http://127.0.0.1:<port>/?t=<token>`. The token becomes an
   HttpOnly cookie. Without WebView2 the app falls back to the default browser.
4. **Think.** Actions and the chat call `Invoke-NwAiTurn`. Replies, job output and state changes go back to the page as
   server-sent events that survive a reload.

The window and the page both send a heartbeat. About 15 s after the window closes, the server stops by itself and
cleans up.

## Tech stack

<p align="center">
  <img src="./assets/readme/tech-stack.svg" width="100%" alt="Tech stack from top to bottom: AI engines; HTML, CSS and JS UI; WinForms and WebView2 window; HTTP and SSE bridge on 127.0.0.1; Windows PowerShell 5.1 server; Windows with .NET Framework and DPAPI">
</p>

| Layer | Built on | Where |
|---|---|---|
| AI engines | Claude Code CLI, Codex CLI, Anthropic / OpenAI / OpenRouter over SSE | `core\Ai.ps1`, `core\Chat.ps1` |
| UI | HTML, CSS tokens (dark/light), vanilla JS around one `nw` object | `app\ui\` |
| Window | WinForms + WebView2 SDK 1.0.4314.35 (x86, x64, arm64 loaders shipped) | `app\window\` |
| Bridge | HTTP routes + server-sent events with `Last-Event-ID` replay | `core\Http.ps1`, `core\Events.ps1` |
| Server | Windows PowerShell 5.1, `HttpListener`, runspace pool, synchronized state | `core\Server.ps1`, `Start-NativeApp.ps1` |
| Platform | .NET Framework, DPAPI for secrets, child processes with whole-tree cancel | `core\Secrets.ps1`, `core\Jobs.ps1` |

## Quick start

```powershell
.\NativeApp.cmd                  # the demo, in its own window
.\NativeApp.cmd -Window Browser  # the same app in the default browser
```

**Requirements:** Windows 10 or 11 with Windows PowerShell 5.1 (`powershell.exe`; PowerShell 7 is not used) and the
WebView2 runtime, which Windows 11 includes. You need Pester 5 only to run the tests. Claude Code or Codex is optional:
the app finds them on `PATH`.

## Start a new app

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File New-NativeApp.ps1 -Name DiskDoctor -Prefix Dd
```

This copies the framework to `..\..\DiskDoctor` (or `-Destination`) and renames everything:

- `NativeApp` becomes `DiskDoctor`.
- The `Nw` prefix becomes `Dd`: `Register-DdRoute`, `$DdState`, `Show-DdWindow.ps1`.
- `X-NW-Token` becomes `X-DD-Token`, and the JS global `nw` becomes `dd`.
- It draws a new icon (`-IconText`, `-IconColor`).

```powershell
DiskDoctor\DiskDoctor.cmd                                                              # run it
powershell -NoProfile -ExecutionPolicy Bypass -File DiskDoctor\tests\Run-Tests.ps1     # test it
powershell -NoProfile -File DiskDoctor\build\Build-DiskDoctor.ps1 -Zip                 # portable folder + zip in dist\
```

Delete the demo (`app\actions\*.ps1`, `ui\jobs.js`, `ui\system.js`, `routes\system.ps1`) once you have your own
features. Keep the AI layer.

> In the template itself the code names stay **NativeApp** and **Nw**. They're the placeholders the scaffolder
> replaces, so don't rename them by hand.

## Security model

- **Loopback only.** The server listens on a random `127.0.0.1` port, and the `Host` header must match exactly, which blocks DNS rebinding.
- **Launch token.** A 256-bit token becomes an HttpOnly SameSite=Strict cookie. Every non-GET request also needs the `X-NW-Token` header, which blocks CSRF.
- **Strict CSP.** `default-src 'self'`: no inline script, no `on*=` handlers. Static files are served path-traversal-safe.
- **Secrets.** Secrets are DPAPI-encrypted per user, and the UI only ever sees masked values.
- **Portable.** Settings, logs, the WebView2 profile and children's `%TEMP%` all stay under `data\`.

<details>
<summary><b>Everything in the box</b></summary>

| Capability | Where | Demo |
|---|---|---|
| Launcher: hidden server, no console window, mark-of-the-web unblock on first run | `NativeApp.cmd` | double-click |
| Own window: WebView2 in WinForms, icon, taskbar identity, dark title bar, DPI-aware, no password/autofill prompts, `target=_blank` links open the real browser | `app\window\Show-NwWindow.ps1`, `core\Window.ps1` | – |
| Default-browser fallback when WebView2 is missing (or `-Window Browser`) | `core\Window.ps1` | `NativeApp.cmd -Window Browser` |
| Route table (`Register-NwRoute GET '^/api/x/(\w+)$' { param($Http) ... }`) | `core\Http.ps1`, `routes\*.ps1` | `routes\system.ps1` |
| Server → UI events over SSE, replay on reconnect | `core\Events.ps1`, `ui\app.js` | job cards survive a reload |
| Background work in its own runspace; HTTP returns 202 at once | `Start-NwBackground` | every job |
| Child process with live stdout/stderr streaming, exit codes, UTF-8 | `Invoke-NwJobProcess` | Count slowly, Fail on purpose |
| Cancel = kill the whole process tree | `Stop-NwProcessTree` | Cancel on Count slowly |
| Approve / Deny: a runspace blocks until the user decides | `Invoke-NwJob` | Clean scratch folder |
| Settings: declared, typed, validated, atomic JSON file, auto-generated UI | `core\Settings.ps1`, `ui\settings.js` | Settings dialog |
| Secrets: DPAPI-encrypted, masked in the UI | `core\Secrets.ps1` | Settings → Secrets |
| Lifetime: heartbeat from window + page; Quit button | `Invoke-NwServerLoop`, `routes\core.ps1` | Quit |
| Single instance per data folder | `Start-NativeApp.ps1` | launch twice |
| AI engines: per-engine model, system prompt, default engine | `core\Ai.ps1`, `routes\ai.ps1`, `ui\ai.js` | Settings → AI engines |
| Chat: streamed replies, any engine per message, Stop, Clear, tokens/cost | `core\Chat.ps1`, `ui\chat.js` | Chat tab |
| One-off AI call streamed into a job card | `actions\ai-prompt.ps1` | Test AI prompt |
| Dark/light theme tokens | `ui\app.css`, `ui\theme.js` | theme button |
| Portable build + zip; icon generator | `build\` | – |

</details>

<details>
<summary><b>Repository layout</b></summary>

```
NativeApp.cmd          launcher (CRLF)
New-NativeApp.ps1      scaffolds a new app from the framework
app\
  Start-NativeApp.ps1  entry point: state, single-instance lock, listener, token, window, server loop
  core\                the framework itself; change rarely
  routes\              HTTP API, one file per area
  actions\             one file per action the UI can run (demo)
  window\              WinForms + WebView2 window host and the WebView2 SDK
  ui\                  index.html, app.css, app.js (the nw object) and one .js file per feature
build\                 portable build + zip, icon generator
docs\architecture.md   runtime model, HTTP API, recipes, PS 5.1 rules, known limits
tests\                 Pester 5 tests that drive the real server over HTTP
assets\readme\         README visuals (sources in source\)
data\                  runtime only, git-ignored
```

</details>

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```

The tests start the real server in a hidden PowerShell 5.1 process with a temporary data folder and drive it over
HTTP. They cover the server, jobs, AI engines (with fake CLIs and a fake provider), the window, and the build. No
window opens.

## Known limits

- `NativeApp.cmd` flashes a console for a few hundred milliseconds on double-click. That's inherent to `.cmd`.
- Secrets use DPAPI, so they don't move with the folder to another user or PC. That's by design.
- The chat is kept in memory. It survives a page reload but not a restart.
- If the server is killed hard, `data\webview-<port>\` stays behind until you delete it.

## Further reading

[`docs/architecture.md`](docs/architecture.md) covers the runtime model, the event stream, the full HTTP API, a
recipe for each extension point, and where to look in Knucklehead for bigger features. Those include elevated runs, an
MCP tool server for the agents, encrypted sessions and cost caps. The framework is Knucklehead's core with the
troubleshooting features removed and a small demo in their place that uses every mechanism once.
