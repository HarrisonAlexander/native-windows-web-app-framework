# A stand-in for the Claude Code CLI (set as ai.claude_path). `auth status` -> signed in. Otherwise reads the prompt
# from stdin and streams stream-json like `claude -p --output-format stream-json --include-partial-messages`.
# The reply is "claude: <last line of the prompt>" plus " [flags ok]" when the safety flags were passed.
# A prompt containing "slow" streams for ~20 s (to test Stop); "fail" exits 1 with an error on stderr.
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ($args[0] -eq 'auth') { '{"loggedIn": true, "authMethod": "fake"}'; exit 0 }
$prompt = [Console]::In.ReadToEnd()
if ($prompt -match 'fail') { [Console]::Error.WriteLine('fake claude: something broke'); exit 1 }
$all = @($args)
$flags = ($all -contains '--no-session-persistence') -and ($all -contains '--strict-mcp-config') -and ($all[([array]::IndexOf($all, '--tools')) + 1] -eq '')
$last = (($prompt -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
$history = if ($prompt -match 'Conversation so far') { ' [history]' } else { '' }
function Out-Json($o) { [Console]::Out.WriteLine((ConvertTo-Json -InputObject $o -Compress -Depth 10)); [Console]::Out.Flush() }
Out-Json @{ type = 'system'; subtype = 'init'; tools = @() }
$parts = @('claude: ', $last, $history, $(if ($flags) { ' [flags ok]' } else { '' }))
if ($prompt -match 'slow') { $parts = 1..40 | ForEach-Object { "tick $_ " } }
foreach ($p in $parts) {
    if (-not $p) { continue }
    Out-Json @{ type = 'stream_event'; event = @{ type = 'content_block_delta'; index = 0; delta = @{ type = 'text_delta'; text = $p } } }
    if ($prompt -match 'slow') { Start-Sleep -Milliseconds 500 }
}
Out-Json @{ type = 'assistant'; message = @{ model = 'fake-claude-model'; content = @(@{ type = 'text'; text = ($parts -join '') }) } }
Out-Json @{ type = 'result'; subtype = 'success'; is_error = $false; result = ($parts -join ''); total_cost_usd = 0.0123; usage = @{ input_tokens = 7; output_tokens = 3 } }
exit 0
