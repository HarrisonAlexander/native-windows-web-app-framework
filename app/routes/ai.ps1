# AI engines (core\Ai.ps1), their keys, and the chat (core\Chat.ps1).
# The ai.* settings are declared here (core\ loads before Settings.ps1 would let core\Ai.ps1 declare them); the Settings
# dialog shows them automatically. Model '' for an agent = the CLI's own default.

Register-NwSetting -Section ai -Name engine -Default 'auto' -Allowed (@('auto') + (Get-NwAiEngineNames))
Register-NwSetting -Section ai -Name system_prompt -Default 'You are a helpful assistant inside a Windows desktop app. Answer concisely.'
Register-NwSetting -Section ai -Name claude_code_model -Default ''
Register-NwSetting -Section ai -Name claude_path -Default ''
Register-NwSetting -Section ai -Name codex_model -Default ''
Register-NwSetting -Section ai -Name codex_path -Default ''
Register-NwSetting -Section ai -Name anthropic_model -Default 'claude-sonnet-5-5'
Register-NwSetting -Section ai -Name openai_model -Default 'gpt-5'
Register-NwSetting -Section ai -Name openrouter_model -Default 'anthropic/claude-sonnet-4.5'
Register-NwSetting -Section ai -Name max_tokens -Default 4096   # Anthropic requires a cap; others use their default

function Get-NwAiView([switch]$Refresh) {
    $rows = Get-NwAiStatus -Refresh:$Refresh
    $setting = [string](Get-NwSetting ai engine)
    $resolved = Resolve-NwAiEngine ''
    @{ setting = $setting; engine = $resolved; engines = $rows; busy = [bool]$NwState.Chat.Busy }
}

function Get-NwAiKeysView {
    @{ providers = @(Get-NwAiProviderNames | ForEach-Object {
        $k = Get-NwAiKey $_
        $masked = if (-not $k) { $null } elseif ($k.Length -le 10) { '********' } else { $k.Substring(0, 6) + '...' + $k.Substring($k.Length - 4) }
        @{ provider = $_; label = (Get-NwAiEngineDef $_).Label; has_key = [bool]$k; masked = $masked } }) }
}

Register-NwRoute GET '^/api/ai$' {
    param($Http)
    Send-NwJson $Http 200 (Get-NwAiView -Refresh:($Http.Request.QueryString['refresh'] -eq '1'))
}

Register-NwRoute GET '^/api/ai/keys$' { param($Http) Send-NwJson $Http 200 (Get-NwAiKeysView) }

Register-NwRoute POST '^/api/ai/keys/(anthropic|openai|openrouter)/delete$' {
    param($Http)
    [void](Remove-NwSecret (Get-NwAiKeyName $Http.Match[1]))
    Send-NwJson $Http 200 (Get-NwAiKeysView)
}

# Test the given key, or the saved one when none is given. Never echoes the key.
Register-NwRoute POST '^/api/ai/keys/(anthropic|openai|openrouter)/test$' {
    param($Http)
    $p = $Http.Match[1]; $body = Read-NwJsonBody $Http
    $key = if ($body.key -is [string] -and $body.key.Trim()) { $body.key.Trim() } else { Get-NwAiKey $p }
    if (-not $key) { return Send-NwJson $Http 400 @{ error = 'no key to test' } }
    Send-NwJson $Http 200 (Test-NwAiKey -Provider $p -Key $key)
}

Register-NwRoute POST '^/api/ai/keys/(anthropic|openai|openrouter)$' {
    param($Http)
    $body = Read-NwJsonBody $Http
    if (-not ($body.key -is [string]) -or -not $body.key.Trim()) { return Send-NwJson $Http 400 @{ error = 'key must be a non-empty string' } }
    Set-NwSecret (Get-NwAiKeyName $Http.Match[1]) $body.key.Trim()
    Send-NwJson $Http 200 (Get-NwAiKeysView)
}

Register-NwRoute GET '^/api/chat$' {
    param($Http)
    Send-NwJson $Http 200 @{ busy = [bool]$NwState.Chat.Busy; messages = @($NwState.Chat.Messages) }
}

# 202: the reply streams as chat_text events and ends with chat_done.
Register-NwRoute POST '^/api/chat$' {
    param($Http)
    $body = Read-NwJsonBody $Http
    try { $r = Start-NwChatTurn -Text ([string]$body.text) -Engine ([string]$body.engine) }
    catch [ArgumentException] { return Send-NwJson $Http 400 @{ error = $_.Exception.Message } }
    catch [InvalidOperationException] { return Send-NwJson $Http 409 @{ error = $_.Exception.Message } }
    Send-NwJson $Http 202 $r
}

Register-NwRoute POST '^/api/chat/stop$' {
    param($Http)
    if (Stop-NwChatTurn) { Send-NwJson $Http 200 @{ stopping = $true } } else { Send-NwJson $Http 409 @{ error = 'no reply is running' } }
}

Register-NwRoute POST '^/api/chat/clear$' {
    param($Http)
    if (Clear-NwChat) { Send-NwJson $Http 200 @{ cleared = $true } } else { Send-NwJson $Http 409 @{ error = 'wait for the reply to finish (or Stop it)' } }
}
