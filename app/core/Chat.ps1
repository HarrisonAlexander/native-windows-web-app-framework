# Chat: one conversation for this launch, kept in memory ($NwState.Chat), answered by any AI engine (core\Ai.ps1).
# A turn runs in its own runspace and streams over the event log, so a page reload replays the conversation:
#   chat_user {text, engine, label} -> chat_text {text}* -> chat_done {status ok|error|cancelled, engine, label, model, usage, error}
#   chat_cleared {}
# Switching engines mid-conversation works: every engine gets the whole history.
# To keep conversations across launches, save $NwState.Chat.Messages (e.g. as JSON in data\) - see Knucklehead's
# core\Sessions.ps1 for sessions on disk, encrypted.

function Start-NwChatTurn {
    <# Throws [ArgumentException] (no engine / empty text) or [InvalidOperationException] (a turn is running). #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [string]$Engine)
    if (-not $Text.Trim()) { throw [ArgumentException]'empty message' }
    $resolved = Resolve-NwAiEngine $Engine
    if (-not $resolved) { throw [ArgumentException]'No AI engine is available. Sign in to Claude Code or Codex, or add an API key in Settings.' }
    $chat = $NwState.Chat
    [Threading.Monitor]::Enter($NwState.Lock)
    try {
        if ($chat.Busy) { throw [InvalidOperationException]'a reply is still being written' }
        $chat.Busy = $true; $chat.Cancel = $false; $chat.Handle = $null
    } finally { [Threading.Monitor]::Exit($NwState.Lock) }
    [void]$chat.Messages.Add(@{ role = 'user'; content = $Text })
    $label = (Get-NwAiEngineDef $resolved).Label
    Add-NwEvent 'chat_user' @{ text = $Text; engine = $resolved; label = $label }
    [void](Start-NwBackground -Command 'Invoke-NwChatTurn' -Parameters @{ Engine = $resolved } -Key 'chat')
    @{ engine = $resolved; label = $label }
}

function Invoke-NwChatTurn {
    param([Parameter(Mandatory)][string]$Engine)
    $chat = $NwState.Chat
    $label = (Get-NwAiEngineDef $Engine).Label
    $partial = [Text.StringBuilder]::new()
    try {
        $r = Invoke-NwAiTurn -Engine $Engine -Messages @($chat.Messages) `
            -OnText { param($d) [void]$partial.Append($d); Add-NwEvent 'chat_text' @{ text = $d } } `
            -OnStart { param($h) $chat.Handle = $h } `
            -IsCancelled { [bool]$chat.Cancel }
        [void]$chat.Messages.Add(@{ role = 'assistant'; content = $r.text })
        Add-NwEvent 'chat_done' @{ status = 'ok'; engine = $Engine; label = $label; model = $r.model; usage = $r.usage }
    } catch {
        $cancelled = [bool]$chat.Cancel
        # Keep what was written so far so the history stays a user/assistant alternation.
        $kept = $partial.ToString()
        if ($cancelled -and $kept) { $kept += "`n[stopped]" }
        if ($kept) { [void]$chat.Messages.Add(@{ role = 'assistant'; content = $kept }) } else { $chat.Messages.RemoveAt($chat.Messages.Count - 1) }
        $msg = if ($cancelled) { $null } else { $_.Exception.Message }
        if ($msg) { Write-NwLog "chat ($Engine) failed: $msg" }
        Add-NwEvent 'chat_done' @{ status = $(if ($cancelled) { 'cancelled' } else { 'error' }); engine = $Engine; label = $label; error = $msg }
    } finally { $chat.Handle = $null; $chat.Busy = $false }
}

function Stop-NwChatTurn {
    $chat = $NwState.Chat
    if (-not $chat.Busy) { return $false }
    $chat.Cancel = $true
    Stop-NwAiHandle $chat.Handle
    $true
}

function Clear-NwChat {
    if ($NwState.Chat.Busy) { return $false }
    $NwState.Chat.Messages.Clear()
    Add-NwEvent 'chat_cleared' @{}
    $true
}
