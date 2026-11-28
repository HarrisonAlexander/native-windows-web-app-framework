# AI engines, keys, chat and the test-prompt action, against fakes only: fake Claude Code / Codex CLIs
# (tests\fixtures\fake-*.ps1, set as ai.claude_path / ai.codex_path) and a fake provider API (-AiBaseUrl).
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $fx = Join-Path $PSScriptRoot 'fixtures'
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $fakePort = $probe.LocalEndpoint.Port; $probe.Stop()
    $fakeReady = Join-Path $env:TEMP "nw-fake-$fakePort.txt"
    $script:fake = Start-Process $NwPowerShell -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$fx\FakeProvider.ps1`"", '-Port', $fakePort, '-ReadyFile', "`"$fakeReady`"")
    $sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path $fakeReady) -and $sw.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
    Remove-Item $fakeReady -ErrorAction SilentlyContinue

    $script:srv = Start-NwTTestServer -Arguments @('-AiBaseUrl', "http://127.0.0.1:$fakePort")
    [void](Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ai = @{ claude_path = "$fx\fake-claude.ps1"; codex_path = "$fx\fake-codex.ps1" } })

    function Invoke-NwTChat($Server, [string]$Text, [string]$Engine = '') {
        <# Posts a message and returns the events of that turn (chat_user .. chat_done). #>
        $r = Invoke-NwTApi $Server '/api/chat' -Method POST -Body @{ text = $Text; engine = $Engine }
        if ($r.Status -ne 202) { throw "chat -> $($r.Status) $($r.Body)" }
        $state = @{ seen = $false }
        $all = Read-NwTEvents $Server -TimeoutSec 60 -Until { param($e)
            if ($e.type -eq 'chat_user' -and $e.data.text -eq $Text) { $state.seen = $true }
            $state.seen -and $e.type -eq 'chat_done' }
        $start = 0
        for ($i = 0; $i -lt $all.Count; $i++) { if ($all[$i].type -eq 'chat_user' -and $all[$i].data.text -eq $Text) { $start = $i } }
        @($all[$start..($all.Count - 1)])
    }
    function Get-NwTReply($Events) { -join @($Events | Where-Object type -eq 'chat_text' | ForEach-Object { $_.data.text }) }
}
AfterAll {
    Stop-NwTTestServer $script:srv
    if ($script:fake) { Stop-Process -Id $script:fake.Id -Force -ErrorAction SilentlyContinue }
}

Describe 'AI engines' {
    It 'lists all five engines; signed-in agents are ready, providers wait for a key' {
        $ai = (Invoke-NwTApi $srv '/api/ai?refresh=1').Json
        $ai.engines.engine | Should -Be @('claude_code', 'codex', 'anthropic', 'openai', 'openrouter')
        ($ai.engines | Where-Object engine -eq 'claude_code').status | Should -Be 'ready'
        ($ai.engines | Where-Object engine -eq 'codex').detail | Should -Match 'ChatGPT'
        ($ai.engines | Where-Object engine -eq 'anthropic').status | Should -Be 'no_key'
        $ai.setting | Should -Be 'auto'
        $ai.engine | Should -Be 'claude_code'
    }

    It 'declares the AI settings for the Settings dialog' {
        $s = (Invoke-NwTApi $srv '/api/settings').Json
        $s.schema.ai.engine.allowed | Should -Contain 'openrouter'
        $s.values.ai.anthropic_model | Should -Not -BeNullOrEmpty
    }

    It 'saves, tests and deletes an API key without ever returning it' {
        $r = Invoke-NwTApi $srv '/api/ai/keys/anthropic' -Method POST -Body @{ key = 'sk-good-1234567890' }
        $r.Status | Should -Be 200
        $r.Body | Should -Not -Match '1234567890'
        ($r.Json.providers | Where-Object provider -eq 'anthropic').masked | Should -Be 'sk-goo...7890'
        (Invoke-NwTApi $srv '/api/ai/keys/anthropic/test' -Method POST).Json.ok | Should -BeTrue
        $bad = (Invoke-NwTApi $srv '/api/ai/keys/anthropic/test' -Method POST -Body @{ key = 'sk-nope' }).Json
        $bad.ok | Should -BeFalse
        $bad.error | Should -Match '401'
        ((Invoke-NwTApi $srv '/api/ai').Json.engines | Where-Object engine -eq 'anthropic').available | Should -BeTrue
        (Invoke-NwTApi $srv '/api/ai/keys/anthropic/delete' -Method POST).Status | Should -Be 200
        ((Invoke-NwTApi $srv '/api/ai').Json.engines | Where-Object engine -eq 'anthropic').status | Should -Be 'no_key'
    }
}

Describe 'Chat' {
    BeforeAll {
        foreach ($p in 'anthropic', 'openai', 'openrouter') { [void](Invoke-NwTApi $srv "/api/ai/keys/$p" -Method POST -Body @{ key = "$p-good-key" }) }
    }

    It 'streams a reply from the Anthropic API, with the system prompt and token usage' {
        $ev = Invoke-NwTChat $srv 'hello anthropic' 'anthropic'
        Get-NwTReply $ev | Should -Be 'anthropic(1 msgs, sys): hello anthropic'
        @($ev | Where-Object type -eq 'chat_text').Count | Should -BeGreaterThan 1
        $ev[-1].data.status | Should -Be 'ok'
        $ev[-1].data.usage.input_tokens | Should -Be 11
    }

    It 'sends the whole conversation on the next turn' {
        Get-NwTReply (Invoke-NwTChat $srv 'second message' 'anthropic') | Should -Be 'anthropic(3 msgs, sys): second message'
    }

    It 'streams from OpenAI and OpenRouter (with OpenRouter''s reported cost)' {
        Get-NwTReply (Invoke-NwTChat $srv 'hi openai' 'openai') | Should -Match '^openai\(5 msgs, sys\): hi openai$'
        $ev = Invoke-NwTChat $srv 'hi openrouter' 'openrouter'
        Get-NwTReply $ev | Should -Match '^openrouter\(7 msgs, sys\)'
        $ev[-1].data.usage.cost_usd | Should -Be 0.0007
    }

    It 'chats through Claude Code with no tools, no MCP and no saved transcript, carrying the history' {
        $ev = Invoke-NwTChat $srv 'hi claude' 'claude_code'
        Get-NwTReply $ev | Should -Be 'claude: hi claude [history] [flags ok]'
        $ev[-1].data.usage.cost_usd | Should -Be 0.0123
    }

    It 'chats through Codex in a read-only sandbox, ignoring its non-fatal warnings' {
        $ev = Invoke-NwTChat $srv 'hi codex' 'codex'
        Get-NwTReply $ev | Should -Be 'codex: hi codex [history] [sandbox ok]'
        $ev[-1].data.status | Should -Be 'ok'
    }

    It 'reports an engine failure plainly and keeps the history consistent' {
        $before = @((Invoke-NwTApi $srv '/api/chat').Json.messages).Count
        $ev = Invoke-NwTChat $srv 'please fail' 'claude_code'
        $ev[-1].data.status | Should -Be 'error'
        $ev[-1].data.error | Should -Match 'something broke'
        @((Invoke-NwTApi $srv '/api/chat').Json.messages).Count | Should -Be $before
    }

    It 'turns a provider error into a readable message with a hint' {
        [void](Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ai = @{ openai_model = 'bad-model' } })
        try {
            $ev = Invoke-NwTChat $srv 'which model' 'openai'
            $ev[-1].data.error | Should -Match 'model not found'
            $ev[-1].data.error | Should -Match 'Check the model name'
        } finally { [void](Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ai = @{ openai_model = 'gpt-5' } }) }
    }

    It 'allows one reply at a time, and Stop cancels it' {
        (Invoke-NwTApi $srv '/api/chat' -Method POST -Body @{ text = 'be slow'; engine = 'claude_code' }).Status | Should -Be 202
        (Invoke-NwTApi $srv '/api/chat' -Method POST -Body @{ text = 'me too' }).Status | Should -Be 409
        $state = @{ seen = $false }
        [void](Read-NwTEvents $srv -Until { param($e) if ($e.type -eq 'chat_user' -and $e.data.text -eq 'be slow') { $state.seen = $true }; $state.seen -and $e.type -eq 'chat_text' })
        (Invoke-NwTApi $srv '/api/chat/stop' -Method POST).Status | Should -Be 200
        $state.seen = $false
        $ev = Read-NwTEvents $srv -TimeoutSec 30 -Until { param($e) if ($e.type -eq 'chat_user' -and $e.data.text -eq 'be slow') { $state.seen = $true }; $state.seen -and $e.type -eq 'chat_done' }
        $ev[-1].data.status | Should -Be 'cancelled'
        (Invoke-NwTApi $srv '/api/chat/stop' -Method POST).Status | Should -Be 409
        (Invoke-NwTApi $srv '/api/chat').Json.messages[-1].content | Should -Match '\[stopped\]$'
    }

    It 'uses the default engine from Settings when none is picked' {
        [void](Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ai = @{ engine = 'codex' } })
        try { (Invoke-NwTChat $srv 'who answers' '')[0].data.engine | Should -Be 'codex' }
        finally { [void](Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ai = @{ engine = 'auto' } }) }
    }

    It 'clears the conversation' {
        (Invoke-NwTApi $srv '/api/chat/clear' -Method POST).Status | Should -Be 200
        @((Invoke-NwTApi $srv '/api/chat').Json.messages).Count | Should -Be 0
        Get-NwTReply (Invoke-NwTChat $srv 'fresh start' 'openai') | Should -Match '^openai\(1 msgs'
    }
}

Describe 'Test AI prompt action' {
    It 'streams the reply into a job card with a usage line' {
        $id = Start-NwTJob $srv ai-prompt @{ prompt = 'ping'; engine = 'openrouter' }
        $ev = Wait-NwTJobEvent $srv $id 'job_done'
        $lines = @($ev | Where-Object type -eq 'job_output').data.line
        $lines[0] | Should -Be '[OpenRouter]'
        $lines | Should -Contain 'openrouter(1 msgs, sys): ping'
        $lines[-1] | Should -Match '12 in / 6 out tokens, \$0\.0007'
        $ev[-1].data.status | Should -Be 'ok'
    }
}

Describe 'No engine available' {
    It 'says so instead of failing obscurely' {
        $s = Start-NwTTestServer
        try {
            [void](Invoke-NwTApi $s '/api/settings' -Method POST -Body @{ ai = @{ claude_path = 'C:\nope\claude.exe'; codex_path = 'C:\nope\codex.exe' } })
            (Invoke-NwTApi $s '/api/ai').Json.engine | Should -BeNullOrEmpty
            $r = Invoke-NwTApi $s '/api/chat' -Method POST -Body @{ text = 'hello' }
            $r.Status | Should -Be 400
            $r.Json.error | Should -Match 'No AI engine'
        } finally { Stop-NwTTestServer $s }
    }
}
