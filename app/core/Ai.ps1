# AI engines: one call, Invoke-NwAiTurn, over five engines (the same set as Knucklehead's Brains):
#   claude_code  the Claude Code CLI the user is signed in to  (claude -p --output-format stream-json)
#   codex        the Codex CLI the user is signed in to        (codex exec --json, read-only sandbox, no shell)
#   anthropic    Anthropic Messages API with an API key        (POST /v1/messages, SSE)
#   openai       OpenAI Chat Completions with an API key       (POST /v1/chat/completions, SSE)
#   openrouter   OpenRouter with an API key                    (POST /api/v1/chat/completions, SSE)
#
# Settings (declared in routes\ai.ps1): ai.engine (auto = first available, agents first), ai.<engine>_model,
# ai.claude_path / ai.codex_path ('' = find on PATH), ai.system_prompt, ai.max_tokens.
# API keys are Secrets (core\Secrets.ps1) named <provider>_api_key; Get-NwAiKey reads them. Never send one to the UI.
#
# Invoke-NwAiTurn -Engine <name> -Messages @(@{role='user'|'assistant'; content='...'}, ...) `
#     -OnText { param($Delta) ... }  -OnStart { param($Handle) ... }  -IsCancelled { $true|$false }
#   -> @{ text; model; usage = @{ input_tokens; output_tokens; cost_usd } }; throws a plain-English error.
#   $Handle is the child Process (agents) or the HttpWebRequest (providers): Stop-NwAiHandle $Handle cancels either.
# Agents keep no conversation of their own: every turn is a new, unpersisted CLI run whose prompt carries the history.
#
# For more (tool use, an MCP tool server for the agents, cost caps, model pickers) see Knucklehead's core\ProviderBrain.ps1,
# core\Agents.ps1, brains\*.ps1 and gateway\mcp-stdio.ps1.

$script:NwAiEngines = [ordered]@{
    claude_code = @{ Label = 'Claude Code'; Kind = 'agent' }
    codex       = @{ Label = 'Codex'; Kind = 'agent' }
    anthropic   = @{ Label = 'Anthropic API'; Kind = 'provider'; Base = 'https://api.anthropic.com'; TestPath = '/v1/models'; ChatPath = '/v1/messages' }
    openai      = @{ Label = 'OpenAI API'; Kind = 'provider'; Base = 'https://api.openai.com'; TestPath = '/v1/models'; ChatPath = '/v1/chat/completions' }
    openrouter  = @{ Label = 'OpenRouter'; Kind = 'provider'; Base = 'https://openrouter.ai'; TestPath = '/api/v1/key'; ChatPath = '/api/v1/chat/completions' }
}

function Get-NwAiEngineNames { @($script:NwAiEngines.Keys) }
function Get-NwAiProviderNames { @($script:NwAiEngines.Keys | Where-Object { $script:NwAiEngines[$_].Kind -eq 'provider' }) }
function Get-NwAiEngineDef([Parameter(Mandatory)][string]$Engine) {
    if (-not $script:NwAiEngines.Contains($Engine)) { throw [ArgumentException]"unknown AI engine '$Engine'" }
    $script:NwAiEngines[$Engine]
}

# ---- keys ------------------------------------------------------------------------------------------------------

function Get-NwAiKeyName([string]$Provider) { "${Provider}_api_key" }
function Get-NwAiKey([Parameter(Mandatory)][string]$Provider) { Get-NwSecret (Get-NwAiKeyName $Provider) }

function Get-NwAiBaseUrl([string]$Provider) {
    # -AiBaseUrl (tests) sends every provider call to one local fake, keeping each provider's path.
    if ($NwState.AiBaseUrl) { return $NwState.AiBaseUrl.TrimEnd('/') }
    (Get-NwAiEngineDef $Provider).Base
}

function Get-NwAiHeaders([string]$Provider, [string]$Key) {
    switch ($Provider) {
        'anthropic' { @{ 'x-api-key' = $Key; 'anthropic-version' = '2023-06-01' } }
        'openrouter' { @{ 'Authorization' = "Bearer $Key"; 'X-Title' = $NwState.Title } }
        default { @{ 'Authorization' = "Bearer $Key" } }
    }
}

function Initialize-NwNet {
    # Windows PowerShell 5.1 may default to TLS 1.0/1.1.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    [Net.ServicePointManager]::Expect100Continue = $false
}

function Get-NwAiErrorText([string]$Body, [string]$Fallback, [string]$Key) {
    $msg = try { $j = $Body | ConvertFrom-Json; if ($j.error.message) { $j.error.message } elseif ($j.error -is [string]) { $j.error } else { $null } } catch { $null }
    if (-not $msg) { $msg = $Fallback }
    if ($Key -and $msg) { $msg = $msg.Replace($Key, '***') }
    $msg
}

function Test-NwAiKey {
    <# The cheapest authenticated call. @{ ok; status; error }; never throws, never returns the key. #>
    param([Parameter(Mandatory)][string]$Provider, [Parameter(Mandatory)][string]$Key, [int]$TimeoutMs = 15000)
    Initialize-NwNet
    $r = [Net.HttpWebRequest]::Create((Get-NwAiBaseUrl $Provider) + (Get-NwAiEngineDef $Provider).TestPath)
    $r.Method = 'GET'; $r.Timeout = $TimeoutMs; $r.ReadWriteTimeout = $TimeoutMs; $r.Accept = 'application/json'
    $h = Get-NwAiHeaders $Provider $Key
    foreach ($k in $h.Keys) { $r.Headers[$k] = $h[$k] }
    try { $resp = $r.GetResponse(); $status = [int]$resp.StatusCode; $resp.Close(); @{ ok = $true; status = $status; error = $null } }
    catch [Net.WebException] {
        $er = $_.Exception.Response
        if (-not $er) { return @{ ok = $false; status = 0; error = "Could not reach $Provider`: $($_.Exception.Message)" } }
        $status = [int]$er.StatusCode
        $text = try { [IO.StreamReader]::new($er.GetResponseStream()).ReadToEnd() } catch { '' } finally { $er.Close() }
        @{ ok = $false; status = $status; error = "HTTP ${status}: $(Get-NwAiErrorText $text $er.StatusDescription $Key)" }
    } catch { @{ ok = $false; status = 0; error = $_.Exception.Message.Replace($Key, '***') } }
}

# ---- agents: find, sign-in status, run ---------------------------------------------------------------------------

function Find-NwCliExecutable {
    <# -Override (a setting) is used alone. Else PATH, preferring a real .exe; an npm .cmd/.ps1 shim is read for the quoted
       path matching -ShimPattern; then -Candidates. Returns the full path or $null. A .ps1 runs under Windows PowerShell
       (that is how tests inject a fake CLI). #>
    param([string]$Override, [Parameter(Mandatory)][string]$Command, [string]$ShimPattern, [string[]]$Candidates = @())
    if ($Override) { if ([IO.File]::Exists($Override)) { return [IO.Path]::GetFullPath($Override) } else { return $null } }
    $found = @(Get-Command $Command -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object Source)
    $exe = $found | Where-Object { $_ -like '*.exe' } | Select-Object -First 1
    if ($exe) { return $exe }
    if ($ShimPattern) {
        foreach ($shim in ($found | Where-Object { $_ -match '\.(cmd|bat|ps1)$' })) {
            $dir = Split-Path $shim -Parent
            foreach ($m in [regex]::Matches([IO.File]::ReadAllText($shim), '"([^"]*' + $ShimPattern + ')"')) {
                $p = $m.Groups[1].Value -replace '%~?dp0%?\\?', ($dir + '\') -replace '\$basedir[/\\]?', ($dir + '\')
                $p = [Environment]::ExpandEnvironmentVariables(($p -replace '/', '\'))
                if ([IO.File]::Exists($p)) { return [IO.Path]::GetFullPath($p) }
            }
        }
    }
    foreach ($c in $Candidates) { if ($c -and [IO.File]::Exists($c)) { return $c } }
    $null
}

function Find-NwClaudeExecutable {
    Find-NwCliExecutable -Override ([string](Get-NwSetting ai claude_path)) -Command 'claude' -ShimPattern 'claude\.exe' -Candidates @(
        (Join-Path $env:USERPROFILE '.local\bin\claude.exe')
        $(if ($env:APPDATA) { Join-Path $env:APPDATA 'npm\node_modules\@anthropic-ai\claude-code\bin\claude.exe' }))
}

function Find-NwCodexExecutable {
    <# The real codex.exe: npm's shim runs `node codex.js`, which starts this bundled native exe. #>
    $vendor = 'node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe',
        'node_modules\@openai\codex\node_modules\@openai\codex-win32-arm64\vendor\aarch64-pc-windows-msvc\bin\codex.exe'
    $dirs = @(Get-Command codex -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object { Split-Path $_.Source -Parent })
    if ($env:APPDATA) { $dirs += Join-Path $env:APPDATA 'npm' }
    $candidates = foreach ($d in ($dirs | Select-Object -Unique)) { foreach ($v in $vendor) { Join-Path $d $v } }
    Find-NwCliExecutable -Override ([string](Get-NwSetting ai codex_path)) -Command 'codex' -Candidates @($candidates)
}

function Start-NwCliProcess {
    <# Starts a CLI hidden with UTF-8 stdin/stdout, writes -Stdin and closes it. Drops the variables that make Claude
       Code think it is nested inside another Claude Code session. Returns { Process; ErrTask }. #>
    param([Parameter(Mandatory)][string]$Path, [string[]]$ArgumentList = @(), [Parameter(Mandatory)][string]$WorkingDirectory,
        [AllowEmptyString()][string]$Stdin = '')
    if ($Path -like '*.ps1') {
        $file = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $ArgumentList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned', '-File', $Path) + $ArgumentList
    } else { $file = $Path }
    $psi = [Diagnostics.ProcessStartInfo]::new($file, (ConvertTo-NwArgumentString $ArgumentList))
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.WorkingDirectory = $WorkingDirectory
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.UTF8Encoding]::new($false); $psi.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($k in 'CLAUDECODE', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_SSE_PORT', 'CLAUDE_PID') {
        if ($psi.EnvironmentVariables.ContainsKey($k)) { $psi.EnvironmentVariables.Remove($k) }
    }
    $p = [Diagnostics.Process]::Start($psi)
    $h = [pscustomobject]@{ Process = $p; ErrTask = $p.StandardError.ReadToEndAsync() }
    try { $b = [Text.UTF8Encoding]::new($false).GetBytes($Stdin); $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.Close() } catch {}
    $h
}

function Invoke-NwCliQuick([string]$Path, [string[]]$ArgumentList, [int]$TimeoutSec = 30) {
    <# Runs a CLI briefly (status checks). @{ ExitCode; StdOut; StdErr; TimedOut } #>
    $h = Start-NwCliProcess -Path $Path -ArgumentList $ArgumentList -WorkingDirectory $NwState.DataDir
    $out = $h.Process.StandardOutput.ReadToEndAsync()
    if (-not $h.Process.WaitForExit($TimeoutSec * 1000)) { Stop-NwProcessTree $h.Process.Id; return @{ ExitCode = -1; StdOut = ''; StdErr = ''; TimedOut = $true } }
    $h.Process.WaitForExit()
    @{ ExitCode = $h.Process.ExitCode; StdOut = $(if ($out.Wait(2000)) { $out.Result } else { '' }); StdErr = $(if ($h.ErrTask.Wait(2000)) { $h.ErrTask.Result } else { '' }); TimedOut = $false }
}

function Test-NwAgent([string]$Engine) {
    <# @{ status ready|not_signed_in|not_found; path; detail }. Starts the CLI's own status command (no model call). #>
    $path = if ($Engine -eq 'claude_code') { Find-NwClaudeExecutable } else { Find-NwCodexExecutable }
    if (-not $path) { return @{ status = 'not_found'; path = $null; detail = 'Not installed (or set its path below).' } }
    if ($Engine -eq 'claude_code') {
        $r = Invoke-NwCliQuick $path @('auth', 'status')
        $o = try { $r.StdOut | ConvertFrom-Json } catch { $null }
        if (-not $r.TimedOut -and $r.ExitCode -eq 0) { return @{ status = 'ready'; path = $path; detail = $(if ($o.authMethod) { "Signed in ($($o.authMethod))" } else { 'Signed in' }) } }
        return @{ status = 'not_signed_in'; path = $path; detail = 'Run `claude` once in a terminal and sign in.' }
    }
    $r = Invoke-NwCliQuick $path @('login', 'status')
    $said = [string](("$($r.StdOut)`n$($r.StdErr)" -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
    if (-not $r.TimedOut -and $r.ExitCode -eq 0) {
        $note = if ($said -match 'ChatGPT') { $said.Trim() } else { 'Signed in with an API key (billed per token)' }
        return @{ status = 'ready'; path = $path; detail = $note }
    }
    @{ status = 'not_signed_in'; path = $path; detail = 'Run `codex login` once in a terminal.' }
}

function Get-NwAiStatus {
    <# One row per engine, in order: { engine; label; kind; available; status; status_label; detail; path }.
       Agent checks start their CLI (~1-3 s), so they are cached until -Refresh or their path setting changes. #>
    param([switch]$Refresh)
    if (-not $NwState.AiStatus) { $NwState.AiStatus = [hashtable]::Synchronized(@{}) }
    $labels = @{ ready = 'Ready'; not_signed_in = 'Installed, not signed in'; not_found = 'Not found'; no_key = 'No API key' }
    $rows = foreach ($e in (Get-NwAiEngineNames)) {
        $def = $script:NwAiEngines[$e]
        if ($def.Kind -eq 'agent') {
            $override = [string](Get-NwSetting ai $(if ($e -eq 'claude_code') { 'claude_path' } else { 'codex_path' }))
            $c = $NwState.AiStatus[$e]
            if ($Refresh -or -not $c -or $c.override -ne $override) { $c = Test-NwAgent $e; $c.override = $override; $NwState.AiStatus[$e] = $c }
            $status = $c.status; $detail = $c.detail; $path = $c.path
        } else {
            $status = if (Get-NwAiKey $e) { 'ready' } else { 'no_key' }
            $detail = if ($status -eq 'ready') { 'API key saved' } else { 'Add an API key below.' }; $path = $null
        }
        [ordered]@{ engine = $e; label = $def.Label; kind = $def.Kind; available = ($status -eq 'ready'); status = $status
            status_label = $labels[$status]; detail = $detail; path = $path; model = [string](Get-NwSetting ai "$($e)_model") }
    }
    , @($rows)
}

function Resolve-NwAiEngine([string]$Engine) {
    <# '' or 'auto' -> setting ai.engine -> (auto) the first available engine. Returns the name, or $null when none. #>
    if (-not $Engine -or $Engine -eq 'auto') { $Engine = [string](Get-NwSetting ai engine) }
    if ($Engine -and $Engine -ne 'auto') { [void](Get-NwAiEngineDef $Engine); return $Engine }
    $first = (Get-NwAiStatus) | Where-Object available | Select-Object -First 1
    if ($first) { $first.engine } else { $null }
}

function Get-NwAiPrompt($Messages) {
    <# Agents get one prompt: the history (if any) plus the last user message. #>
    $msgs = @($Messages)
    $last = $msgs[-1].content
    if ($msgs.Count -eq 1) { return $last }
    $sb = [Text.StringBuilder]::new("Conversation so far:`n`n")
    foreach ($m in $msgs[0..($msgs.Count - 2)]) { [void]$sb.Append($(if ($m.role -eq 'user') { 'User' } else { 'Assistant' })).Append(': ').Append($m.content).Append("`n`n") }
    [void]$sb.Append("Reply to the user's latest message:`n`n").Append($last)
    $sb.ToString()
}

function Invoke-NwAgentTurn {
    param([string]$Engine, $Messages, [scriptblock]$OnText, [scriptblock]$OnStart, [scriptblock]$IsCancelled)
    $system = [string](Get-NwSetting ai system_prompt)
    $model = [string](Get-NwSetting ai "$($Engine)_model")
    $prompt = Get-NwAiPrompt $Messages
    $dir = (New-Item -ItemType Directory -Force (Get-NwScratchDir ('ai-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
    $result = @{ text = ''; model = $model; usage = @{ input_tokens = $null; output_tokens = $null; cost_usd = $null } }
    $text = [Text.StringBuilder]::new(); $failure = $null
    try {
        if ($Engine -eq 'claude_code') {
            $path = Find-NwClaudeExecutable
            if (-not $path) { throw 'Claude Code was not found. Install it, or set Settings > AI > Claude path.' }
            # No tools, no MCP servers, no transcript written under ~\.claude\projects.
            $argv = @('-p', '--output-format', 'stream-json', '--verbose', '--include-partial-messages', '--no-session-persistence',
                '--strict-mcp-config', '--tools', '')
            if ($system) { $argv += @('--append-system-prompt', $system) }
            if ($model) { $argv += @('--model', $model) }
        } else {
            $path = Find-NwCodexExecutable
            if (-not $path) { throw 'Codex was not found. Install it, or set Settings > AI > Codex path.' }
            # Read-only sandbox and no shell: Codex can only answer. --ignore-user-config skips ~\.codex\config.toml.
            $argv = @('exec', '--ephemeral', '--json', '--skip-git-repo-check', '--ignore-user-config',
                '-c', 'sandbox_mode="read-only"', '-c', 'approval_policy="never"', '--disable', 'shell_tool', '--disable', 'unified_exec')
            if ($model) { $argv += @('-m', $model) }
            if ($system) { $prompt = "$system`n`n$prompt" }
        }
        $h = Start-NwCliProcess -Path $path -ArgumentList $argv -WorkingDirectory $dir -Stdin $prompt
        if ($OnStart) { & $OnStart $h.Process }
        $sawDelta = $false
        while ($null -ne ($line = $h.Process.StandardOutput.ReadLine())) {
            if (-not $line.StartsWith('{')) { continue }
            $o = try { $line | ConvertFrom-Json } catch { $null }
            if (-not $o) { continue }
            if ($Engine -eq 'claude_code') {
                if ($o.type -eq 'stream_event' -and $o.event.type -eq 'content_block_delta' -and $o.event.delta.type -eq 'text_delta') {
                    $sawDelta = $true; [void]$text.Append($o.event.delta.text); if ($OnText) { & $OnText ([string]$o.event.delta.text) }
                } elseif ($o.type -eq 'assistant' -and -not $sawDelta) {
                    foreach ($c in @($o.message.content | Where-Object { $_.type -eq 'text' })) { [void]$text.Append($c.text); if ($OnText) { & $OnText ([string]$c.text) } }
                } elseif ($o.type -eq 'assistant' -and $o.message.model) { $result.model = $o.message.model }
                elseif ($o.type -eq 'result') {
                    if ($o.is_error) { $failure = [string]$o.result }
                    $result.usage = @{ input_tokens = $o.usage.input_tokens; output_tokens = $o.usage.output_tokens; cost_usd = $o.total_cost_usd }
                }
            } else {
                if ($o.type -eq 'item.completed' -and $o.item.type -eq 'agent_message') {
                    $t = [string]$o.item.text
                    if ($text.Length) { $t = "`n`n$t" }   # Codex sends whole messages, not deltas
                    [void]$text.Append($t); if ($OnText) { & $OnText $t }
                } elseif ($o.type -eq 'turn.completed') {
                    $result.usage = @{ input_tokens = $o.usage.input_tokens; output_tokens = $o.usage.output_tokens; cost_usd = $null }
                } elseif ($o.type -eq 'turn.failed') { $failure = [string]$o.error.message }
                elseif ($o.type -eq 'error') { $failure = [string]$o.message }
            }
        }
        $h.Process.WaitForExit()
        if ($IsCancelled -and (& $IsCancelled)) { throw 'cancelled' }
        if ($failure) { throw $failure }
        if ($h.Process.ExitCode -ne 0) {
            $err = if ($h.ErrTask.Wait(2000)) { ([string]$h.ErrTask.Result).Trim() } else { '' }
            if ($err.Length -gt 600) { $err = $err.Substring($err.Length - 600) }
            throw "$((Get-NwAiEngineDef $Engine).Label) exited with code $($h.Process.ExitCode). $err"
        }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    $result.text = $text.ToString()
    $result
}

# ---- providers: streamed HTTP --------------------------------------------------------------------------------------

function Invoke-NwSseRequest {
    <# POST JSON, read the Server-Sent Events reply as it arrives. -OnEvent { param($EventName, $Data) }.
       HTTP errors throw with the provider's own message (key redacted). #>
    param([string]$Url, [hashtable]$Headers, [string]$Body, [scriptblock]$OnEvent, [scriptblock]$OnStart, [string]$Key)
    Initialize-NwNet
    $r = [Net.HttpWebRequest]::Create($Url)
    $r.Method = 'POST'; $r.ContentType = 'application/json'; $r.Accept = 'text/event-stream'; $r.Timeout = 30000; $r.ReadWriteTimeout = 300000
    foreach ($k in $Headers.Keys) { $r.Headers[$k] = $Headers[$k] }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Body); $r.ContentLength = $bytes.Length
    if ($OnStart) { & $OnStart $r }
    try { $s = $r.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close(); $resp = $r.GetResponse() }
    catch [Net.WebException] {
        $er = $_.Exception.Response
        if (-not $er) { throw "Could not reach the provider: $($_.Exception.Message)" }
        $text = try { [IO.StreamReader]::new($er.GetResponseStream(), [Text.Encoding]::UTF8).ReadToEnd() } catch { '' }
        $status = [int]$er.StatusCode; $er.Close()
        $hint = @{ 401 = ' Check the API key.'; 403 = ' The key may not have access to this model.'; 404 = ' Check the model name in Settings.'; 429 = ' Rate limited: try again shortly.' }[$status]
        throw "HTTP ${status}: $(Get-NwAiErrorText $text 'request failed' $Key)$hint"
    }
    $sr = [IO.StreamReader]::new($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    $evt = $null; $data = [Text.StringBuilder]::new()
    try {
        while ($null -ne ($line = $sr.ReadLine())) {
            if ($line -eq '') { if ($data.Length) { & $OnEvent $evt $data.ToString() }; $evt = $null; [void]$data.Clear(); continue }
            if ($line.StartsWith(':')) { continue }
            if ($line.StartsWith('event:')) { $evt = $line.Substring(6).Trim() }
            elseif ($line.StartsWith('data:')) { if ($data.Length) { [void]$data.Append("`n") }; [void]$data.Append($line.Substring(5).TrimStart()) }
        }
        if ($data.Length) { & $OnEvent $evt $data.ToString() }
    } finally { $sr.Dispose(); $resp.Close() }
}

function Invoke-NwProviderTurn {
    param([string]$Engine, $Messages, [scriptblock]$OnText, [scriptblock]$OnStart, [scriptblock]$IsCancelled)
    $key = Get-NwAiKey $Engine
    if (-not $key) { throw "No API key for $((Get-NwAiEngineDef $Engine).Label). Add one in Settings > AI engines." }
    $model = [string](Get-NwSetting ai "$($Engine)_model")
    if (-not $model) { throw "Set a model for $((Get-NwAiEngineDef $Engine).Label) in Settings > AI." }
    $system = [string](Get-NwSetting ai system_prompt)
    $msgs = @($Messages | ForEach-Object { @{ role = $_.role; content = $_.content } })
    $st = @{ Text = [Text.StringBuilder]::new(); Model = $model; In = $null; Out = $null; Cost = $null; Error = $null }
    if ($Engine -eq 'anthropic') {
        $body = @{ model = $model; max_tokens = [int](Get-NwSetting ai max_tokens); messages = $msgs; stream = $true }
        if ($system) { $body.system = $system }
        $onEvent = {
            param($Name, $Data)
            if ($IsCancelled -and (& $IsCancelled)) { throw 'cancelled' }
            $o = $Data | ConvertFrom-Json
            switch ($o.type) {
                'message_start' { $st.In = $o.message.usage.input_tokens; if ($o.message.model) { $st.Model = $o.message.model } }
                'content_block_delta' { if ($o.delta.type -eq 'text_delta') { [void]$st.Text.Append($o.delta.text); if ($OnText) { & $OnText ([string]$o.delta.text) } } }
                'message_delta' { if ($o.usage.output_tokens) { $st.Out = $o.usage.output_tokens } }
                'error' { $st.Error = [string]$o.error.message }
            }
        }
    } else {
        $all = @(); if ($system) { $all += @{ role = 'system'; content = $system } }
        $body = @{ model = $model; messages = @($all + $msgs); stream = $true; stream_options = @{ include_usage = $true } }
        if ($Engine -eq 'openrouter') { $body.usage = @{ include = $true } }
        $onEvent = {
            param($Name, $Data)
            if ($IsCancelled -and (& $IsCancelled)) { throw 'cancelled' }
            if ($Data -eq '[DONE]') { return }
            $o = $Data | ConvertFrom-Json
            if ($o.error) { $st.Error = [string]$o.error.message; return }
            if ($o.model) { $st.Model = $o.model }
            foreach ($ch in @($o.choices | Where-Object { $_ })) {
                $d = [string]$ch.delta.content
                if ($d) { [void]$st.Text.Append($d); if ($OnText) { & $OnText $d } }
            }
            if ($o.usage) { $st.In = $o.usage.prompt_tokens; $st.Out = $o.usage.completion_tokens; if ($null -ne $o.usage.cost) { $st.Cost = $o.usage.cost } }
        }
    }
    $url = (Get-NwAiBaseUrl $Engine) + (Get-NwAiEngineDef $Engine).ChatPath
    try { Invoke-NwSseRequest -Url $url -Headers (Get-NwAiHeaders $Engine $key) -Body (ConvertTo-Json -InputObject $body -Depth 10 -Compress) -OnEvent $onEvent -OnStart $OnStart -Key $key }
    catch { if ($IsCancelled -and (& $IsCancelled)) { throw 'cancelled' }; throw }
    if ($st.Error) { throw $st.Error.Replace($key, '***') }
    @{ text = $st.Text.ToString(); model = $st.Model; usage = @{ input_tokens = $st.In; output_tokens = $st.Out; cost_usd = $st.Cost } }
}

# ---- the one entry point ---------------------------------------------------------------------------------------------

function Invoke-NwAiTurn {
    param([Parameter(Mandatory)][string]$Engine, [Parameter(Mandatory)]$Messages, [scriptblock]$OnText, [scriptblock]$OnStart, [scriptblock]$IsCancelled)
    $def = Get-NwAiEngineDef $Engine
    if ($def.Kind -eq 'agent') { Invoke-NwAgentTurn -Engine $Engine -Messages $Messages -OnText $OnText -OnStart $OnStart -IsCancelled $IsCancelled }
    else { Invoke-NwProviderTurn -Engine $Engine -Messages $Messages -OnText $OnText -OnStart $OnStart -IsCancelled $IsCancelled }
}

function Stop-NwAiHandle($Handle) {
    if ($Handle -is [Diagnostics.Process]) { try { Stop-NwProcessTree $Handle.Id } catch {} }
    elseif ($Handle -is [Net.HttpWebRequest]) { try { $Handle.Abort() } catch {} }
}
