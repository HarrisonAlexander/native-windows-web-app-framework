# A stand-in for the Codex CLI (set as ai.codex_path). `login status` -> signed in with ChatGPT. `exec` reads the prompt
# from stdin and prints `codex exec --json` lines. The reply is "codex: <last line of the prompt>" plus " [sandbox ok]"
# when it was started read-only with the shell disabled, and " [history]" when the prompt carried earlier turns.
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ($args[0] -eq 'login') { 'Logged in using ChatGPT'; exit 0 }
$prompt = [Console]::In.ReadToEnd()
$all = @($args)
$safe = ($all -contains 'sandbox_mode="read-only"') -and ($all -contains 'shell_tool') -and ($all -contains '--ephemeral')
$last = (($prompt -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 1)
$text = "codex: $last" + $(if ($prompt -match 'Conversation so far') { ' [history]' } else { '' }) + $(if ($safe) { ' [sandbox ok]' } else { '' })
function Out-Json($o) { [Console]::Out.WriteLine((ConvertTo-Json -InputObject $o -Compress -Depth 10)); [Console]::Out.Flush() }
Out-Json @{ type = 'thread.started'; thread_id = 'fake' }
Out-Json @{ type = 'turn.started' }
Out-Json @{ type = 'item.completed'; item = @{ id = 'item_0'; type = 'error'; message = 'a warning that is not fatal' } }
Out-Json @{ type = 'item.completed'; item = @{ id = 'item_1'; type = 'agent_message'; text = $text } }
Out-Json @{ type = 'turn.completed'; usage = @{ input_tokens = 20; output_tokens = 4 } }
exit 0
