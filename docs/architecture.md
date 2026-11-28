# Native Windows Web App Framework: architecture

Everything runs under **Windows PowerShell 5.1** (present on every Windows 10/11; no PS7, no Node). The UI is plain
HTML/CSS/JS with no build step. Derived from Knucklehead (`M:\VAULT-X\Projects\knuckleHead`, see its
`docs\architecture.md` and ADR-0001 / ADR-0006 for why this stack and why WebView2 over Edge app mode).

## Layout

```
NativeApp.cmd                launcher: unblocks app\ on first run from a zip, starts the server hidden
                             (conhost --headless, -ExecutionPolicy RemoteSigned). Extra args pass through.
New-NativeApp.ps1            scaffold a new app from this template (rename + icon); not copied into the new app
build\Build-NativeApp.ps1    portable folder (+ -Zip) in dist\
build\New-AppIcon.ps1        draws app\ui\icon.ico (letters + colour, 16-256 px)
app\
  Start-NativeApp.ps1        entry: $NwState, single-instance lock, listener, token, window, server loop.
                             Params: -Window App|Browser|None, -DataDir, -HeartbeatSec, -ReadyFile (+ test injections)
  core\                      the framework; change rarely
    NativeApp.psm1           module loader: core\*.ps1, then routes\*.ps1, then actions\*.ps1 (each self-registers)
    Server.ps1               listener, request runspace pool, Start-NwBackground, reaping, heartbeat stop, log, scratch
    Http.ps1                 security checks, Register-NwRoute, Send-NwJson / Read-NwJsonBody, static UI files + CSP
    Events.ps1               Add-NwEvent, SSE writer with Last-Event-ID replay
    Window.ps1               Open-NwWindow / Close-NwWindow, WebView2 runtime detection, browser fallback
    Settings.ps1             Register-NwSetting (declare here), Get-NwSetting, Set-NwSettings, schema for the UI
    Secrets.ps1              Get-/Set-/Remove-NwSecret (DPAPI), Get-NwSecretList (masked)
    Jobs.ps1                 Register-NwAction, jobs: background run, process streaming, approve/deny, cancel
    Ai.ps1                   AI engines: detection/sign-in status, API keys, Invoke-NwAiTurn (CLI agents + SSE providers)
    Chat.ps1                 the chat conversation: Start-/Stop-NwChatTurn, Clear-NwChat
  routes\*.ps1               HTTP API, one file per area
  actions\*.ps1              one file per action the UI can run (demo)
  window\Show-NwWindow.ps1   the window host (WinForms + WebView2); lib\ = WebView2 SDK assemblies + loaders
  ui\                        index.html, app.css (tokens), theme.js, app.js (nw core), tabs.js, jobs.js, ai.js, chat.js,
                             system.js, settings.js, icon.ico
data\                        runtime (git-ignored): settings.json, secrets.json, nativeapp.log, nativeapp.lock,
                             webview-<port>\ (WebView2 profile, deleted on exit), t\ (scratch, emptied at launch; t\tmp = %TEMP%)
tests\                       Pester 5 under 5.1: TestHelpers.ps1 + *.Tests.ps1
```

## Runtime model

- **One process.** The main runspace runs the accept loop (`Invoke-NwServerLoop`). Each HTTP request runs
  `Invoke-NwRequest` in a runspace pool (max 48; an SSE connection holds its runspace for its lifetime). Long work goes
  to `Start-NwBackground -Command <function> -Parameters @{..} -Key <id>`: its own runspace, reaped by the loop, errors
  logged.
- **Shared state** is `$NwState`, a synchronized hashtable visible in every runspace. **Data only**: scriptblocks are
  bound to the runspace that created them, which is why routes, actions and settings re-register in every runspace
  through the module loader. Nested records shared across runspaces should be `[hashtable]::Synchronized(@{})`.
  Use `[Threading.Monitor]::Enter($NwState.Lock)` around read-modify-write of files.
- **Security** (`Test-NwRequestAllowed`): source must be loopback; Host must be exactly `127.0.0.1:<port>`; token via the
  `nw<port>` HttpOnly SameSite=Strict cookie (set by `/?t=<token>`) or the `X-NW-Token` header; non-GET requires the
  header (a cross-origin page can't send it without a CORS preflight we never answer). The page gets the token from
  `GET /api/bootstrap`. CSP `default-src 'self'` → **no inline `<script>` or `on*=` attributes**; ship JS as files.
- **Lifetime**: the window host *and* the page call `GET /api/heartbeat` every 3 s (the host does it so a minimized
  window, whose timers Chromium throttles, can't time out). After `-HeartbeatSec` (15) of silence the server stops,
  stops the window host and deletes the WebView2 profile. `POST /api/quit` stops it at once.
- **Portable**: nothing is written outside the app folder. `%TEMP%`/`%TMP%` are pointed at `data\t\tmp` so child
  processes and `Add-Type` compiles inherit it.

## Event stream

`GET /api/events` (SSE). Each event: `id: <n>` / `event: <type>` / `data: {"type", "data", "time"}`; ids are the index
in `$NwState.Events`, so reconnects resume with `Last-Event-ID` and a page reload replays everything (the log lives
for the launch; trim it if your app emits a lot).

| type | data | emitted by |
|---|---|---|
| `job_started` | `id, action, label, command, confirm` | `New-NwJob` |
| `job_confirm` | `id` (waiting for Approve / Deny) | `Invoke-NwJob` |
| `job_decided` | `id, decision (approved/denied/cancelled)` | `Invoke-NwJob` |
| `job_output` | `id, line` | `Write-NwJobOutput` |
| `job_done` | `id, status (ok/failed/error/denied/cancelled), exit_code, message` | `Invoke-NwJob` |
| `settings_changed` | `values` | `POST /api/settings` |
| `chat_user` | `text, engine, label` | `Start-NwChatTurn` |
| `chat_text` | `text` (a delta; append) | `Invoke-NwChatTurn` |
| `chat_done` | `status (ok/error/cancelled), engine, label, model, usage {input_tokens, output_tokens, cost_usd}, error` | `Invoke-NwChatTurn` |
| `chat_cleared` | `{}` | `Clear-NwChat` |

## HTTP API

| | |
|---|---|
| `GET /?t=<token>` | sets the cookie, 302 to `/` |
| `GET /api/heartbeat` | keep-alive |
| `GET /api/bootstrap` | `{ token, title, version, window }` |
| `GET /api/events` | SSE |
| `POST /api/quit` | stop the app |
| `GET /api/settings` | `{ values, schema }` |
| `POST /api/settings {section:{name:value}}` | 200 `{ values, schema }`; 400 unknown setting or wrong type |
| `GET /api/secrets` | `{ secrets: [{name, masked}] }` |
| `POST /api/secrets/<name> {value}` / `POST /api/secrets/<name>/delete` | 200 list; 400 / 404 |
| `GET /api/actions` | `{ actions: [{name, label, description, confirm, parameters}] }` |
| `POST /api/jobs {action, arguments}` | 202 job; 400 unknown action / bad argument |
| `GET /api/jobs` | `{ jobs: [...] }` |
| `POST /api/jobs/<id>/approve` \| `deny` \| `cancel` | 200; 409 wrong state; 404 unknown |
| `GET /api/system` | machine facts (demo) |
| `GET /api/ai[?refresh=1]` | `{ setting, engine (resolved default or null), engines: [{engine, label, kind agent\|provider, available, status, status_label, detail, path, model}], busy }` |
| `GET /api/ai/keys` | `{ providers: [{provider, label, has_key, masked}] }` |
| `POST /api/ai/keys/<anthropic\|openai\|openrouter> {key}` / `.../delete` | 200 keys view; 400 empty key |
| `POST /api/ai/keys/<provider>/test {key?}` | `{ ok, status, error }` (saved key when none given) |
| `GET /api/chat` | `{ busy, messages: [{role, content}] }` |
| `POST /api/chat {text, engine?}` | 202 `{ engine, label }`; 400 empty / no engine available; 409 a reply is running |
| `POST /api/chat/stop` \| `clear` | 200; 409 nothing to stop / reply still running |
| `GET /<file>` | static file from `app\ui` |

## Recipes

**API route** — new file `app\routes\<area>.ps1` (first match wins; files load in name order; security already ran):
```powershell
Register-NwRoute POST '^/api/notes/(\w+)$' {
    param($Http)
    $body = Read-NwJsonBody $Http              # parsed JSON (pscustomobject)
    $id = $Http.Match[1]
    Send-NwJson $Http 200 @{ id = $id; ok = $true }
}
```

**Push something to the UI** — from any runspace: `Add-NwEvent 'note_saved' @{ id = $id }`; in a UI script:
`nw.on('note_saved', d => ...)`. The UI subscribes to every type that has a handler when the stream connects.

**Long work** — return 202 from the route and do the work in `Start-NwBackground -Command 'Invoke-MyThing' -Parameters
@{ Id = $id } -Key $id`; report progress with events. The function must live in the module (core\ or routes\) so the
background runspace has it.

**Action (run a command with streamed output)** — new file `app\actions\<name>.ps1`:
```powershell
Register-NwAction -Name flush-dns -Label 'Flush DNS cache' -Confirm `
    -Parameters @(@{ name = 'verbose'; label = 'Verbose'; type = 'string'; default = 'no' }) `
    -Plan { param($A) @{ FilePath = 'ipconfig.exe'; ArgumentList = @('/flushdns') } }   # or @{ Script = '...' }
```
`-Run { param($Job, $A) Write-NwJobOutput $Job 'line'; 0 }` runs in-process instead (check `$Job.cancel_requested`).
The action appears in the UI with a form for its parameters.

**Setting** — add `Register-NwSetting -Section x -Name y -Default <bool|number|string> [-Allowed a, b]` to the
declared block in `core\Settings.ps1` (or any routes\/actions\ file). Read with `Get-NwSetting x y`. It appears in the
Settings dialog automatically.

**Call an AI engine from your code** — anywhere in a background runspace (a job's `-Run`, a `Start-NwBackground`
function):
```powershell
$engine = Resolve-NwAiEngine ''          # '' = the default (Settings > AI > engine; auto = first available)
$r = Invoke-NwAiTurn -Engine $engine -Messages @(@{ role = 'user'; content = 'Summarise: ...' }) `
    -OnText { param($d) Add-NwEvent 'my_text' @{ text = $d } }       # optional streaming
$r.text; $r.model; $r.usage.output_tokens
```
How each engine runs (all from `core\Ai.ps1`):
- **Claude Code**: `claude -p --output-format stream-json --verbose --include-partial-messages --no-session-persistence
  --strict-mcp-config --tools ""` (+ `--append-system-prompt`, `--model`), prompt on stdin, cwd = a scratch folder.
  No tools and no MCP servers, so it can only answer; nothing is saved under `~\.claude\projects`. Your own
  `~\.claude` settings and hooks still load (Knucklehead adds `--restricted` to ignore them).
- **Codex**: `codex exec --ephemeral --json --skip-git-repo-check --ignore-user-config -c sandbox_mode="read-only"
  -c approval_policy="never" --disable shell_tool --disable unified_exec` (+ `-m`), prompt on stdin. Answers only.
  It sends whole messages, not deltas, so its replies appear at once.
- **Anthropic / OpenAI / OpenRouter**: streamed HTTP (`Invoke-NwSseRequest`), key from the Secret `<provider>_api_key`,
  model from `ai.<provider>_model`. OpenRouter reports the cost; Claude Code reports `total_cost_usd`.
- Agents keep no conversation: each turn's prompt carries the history ("Conversation so far: ..."), so you can switch
  engines mid-chat. Detection mirrors Knucklehead: PATH (real `.exe` preferred, npm shims parsed), then the usual install
  folders, or `ai.claude_path` / `ai.codex_path`. Sign-in is `claude auth status` / `codex login status`, cached until
  "Re-check engines" or a path change.
- Tool use (letting the model call your app's functions with approval) is the big step up: Knucklehead's
  `core\ProviderBrain.ps1` (API tool loop) and `gateway\mcp-stdio.ps1` (your tools as an MCP server for Claude Code/Codex).

**Secret** — `Set-NwSecret 'api_key' $value` / `Get-NwSecret 'api_key'`. Never send plaintext to the UI.

**UI feature** — new `app\ui\<feature>.js` (+ `.css`), linked in `index.html` after `app.js`. Use `nw.get`, `nw.api`,
`nw.on`, `nw.el`, `nw.toast`, and `nw.ready.then(boot => ...)` for anything that needs the token. Colours come from the
tokens in `app.css` (define both themes). Append streamed text with `el.append(text)`, never `textContent +=`.

## PowerShell 5.1 rules of thumb

- No `??`, `?:`, `&&`/`||` pipeline chains, `-Parallel`, or `ForEach-Object -Parallel`. Test with `powershell.exe`, not `pwsh`.
- Keep `.ps1` files ASCII (5.1 reads BOM-less files as ANSI). `.cmd` files must be CRLF (`.gitattributes`).
- Run child PowerShell with `-File` (not `-Command`: stderr comes back as CLIXML) and `-NonInteractive`.
- `ConvertTo-Json -Depth 10`; wrap single-item arrays with `@(...)` before serialising.
- Return arrays from functions with `, $array` to stop unrolling; and remember a caller that pipes it gets the whole
  array as one object - wrap the call in `( )` first.
- With `$ErrorActionPreference = 'Stop'`, `2>&1` on a native command turns stderr into a terminating error.

## Tests

The seam is the real server driven over HTTP (`tests\TestHelpers.ps1`): `Start-NwTTestServer` launches
`Start-NativeApp.ps1 -Window None -ReadyFile ...` hidden with a temp data folder and returns `{ Base; Token; Port; ... }`;
`Invoke-NwTApi`, `Read-NwTEvents -Until {...}`, `Start-NwTJob`, `Wait-NwTJobEvent`. AI tests never touch a real account: `tests\fixtures\fake-claude.ps1` / `fake-codex.ps1` are set as `ai.claude_path` /
`ai.codex_path` (a `.ps1` CLI runs under Windows PowerShell), and `fixtures\FakeProvider.ps1` serves the three provider
APIs locally for a server started with `-AiBaseUrl`. Window tests pass stub programs
via `-WebView2Version`, `-WindowHostPath`, `-BrowserPath`, so no window ever opens. Helpers are named `Verb-NwT*` so
they can't shadow app functions.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1 -Path tests\Jobs.Tests.ps1
```

## Bigger features: where to look in Knucklehead

The template keeps the generic core. When an app needs more, copy the pattern from `M:\VAULT-X\Projects\knuckleHead\app`:

| Need | Knucklehead file(s) |
|---|---|
| Portable passphrase vault (PBKDF2 → KEK, AES-CBC + HMAC, data key, re-wrap on passphrase change) | `core\Vault.ps1`, `routes\vault.ps1`, `ui\settings.js` (unlock dialog) |
| Encrypting files at rest with that key (append-only encrypted records, encrypted output folders) | `core\SessionStore.ps1` |
| Persistent sessions/projects on disk (folder per session, transcript, reopen) | `core\Sessions.ps1`, `routes\sessions.ps1`, `ui\sessions.js` |
| Running something **elevated** (UAC `runas`) and still streaming/cancelling it (flag files + tailed log) | `core\Collections.ps1` (`Invoke-KhElevatedRun`), `elevated\*.ps1` |
| Classifying commands into risk tiers / hard stops before running them | `core\Safety.ps1`, `core\Gateway.ps1` |
| Calling an LLM API with streaming (SSE client), tool loop, cost tracking and caps | `core\Sse.ps1`, `core\ProviderBrain.ps1`, `brains\Anthropic.ps1`, `core\CostGuard.ps1` |
| Driving Claude Code / Codex CLIs as the engine, exposing your tools over MCP (stdio server in PS 5.1) | `core\Agents.ps1`, `brains\ClaudeCode.ps1`, `gateway\mcp-stdio.ps1` |
| Self-update of a bundled dependency with hash + signature checks | `core\Tss.ps1` (ADR-0004/0005) |
| Redacting PII from exported reports | `core\Report.ps1` |
| File upload by drag-and-drop | `routes\collections.ps1` (`/api/uploads`), `ui\collections.js` |

## Known limits

- `NativeApp.cmd` flashes a console for ~150-400 ms on double-click (inherent to `.cmd`). Don't add a `.vbs`
  launcher: VBScript is being removed from Windows and Smart App Control blocks downloaded scripts.
- If the server is killed hard, `data\webview-<port>\` stays behind until deleted by hand.
- Secrets use DPAPI: they don't travel with the folder to another user or PC (by design). Use the Knucklehead vault
  pattern if they must.
- The chat lives in memory: it survives a page reload (event replay) but not a restart. Persist
  `$NwState.Chat.Messages` if you need that (Knucklehead's `core\Sessions.ps1` for encrypted sessions).
- Codex loads your `~\.agents` skills into every prompt (~27k input tokens per message here); with a ChatGPT sign-in
  that costs nothing per token, but it is slower.
- The event log grows for the life of the launch. Fine for a desktop tool; cap it for chatty apps.
