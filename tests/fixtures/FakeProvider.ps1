# A local stand-in for the Anthropic, OpenAI and OpenRouter APIs (the server is started with -AiBaseUrl pointing here).
# A key containing "good" is accepted. Replies stream like the real APIs and echo: "<provider>(<n> msgs, sys): <last message>".
# Model "bad-model" -> 404 with an API-style error.
param([Parameter(Mandatory)][int]$Port, [Parameter(Mandatory)][string]$ReadyFile)
$l = [Net.HttpListener]::new(); $l.Prefixes.Add("http://127.0.0.1:$Port/"); $l.Start()
Set-Content -Path $ReadyFile -Value 'ready'

function Send($ctx, [int]$Status, [string]$Body, [string]$Type = 'application/json') {
    $b = [Text.Encoding]::UTF8.GetBytes($Body)
    $ctx.Response.StatusCode = $Status; $ctx.Response.ContentType = $Type; $ctx.Response.ContentLength64 = $b.Length
    $ctx.Response.OutputStream.Write($b, 0, $b.Length); $ctx.Response.Close()
}
function J($o) { ConvertTo-Json -InputObject $o -Compress -Depth 10 }

while ($l.IsListening) {
    $ctx = $l.GetContext(); $req = $ctx.Request; $path = $req.Url.AbsolutePath
    $key = "$($req.Headers['x-api-key'])$($req.Headers['Authorization'])"
    if ($key -notmatch 'good') { Send $ctx 401 (J @{ error = @{ type = 'authentication_error'; message = 'invalid api key' } }); continue }
    if ($req.HttpMethod -eq 'GET') { Send $ctx 200 '{"data":[]}'; continue }
    $body = [IO.StreamReader]::new($req.InputStream, [Text.Encoding]::UTF8).ReadToEnd() | ConvertFrom-Json
    if ($body.model -eq 'bad-model') { Send $ctx 404 (J @{ error = @{ message = 'model not found' } }); continue }
    $msgs = @($body.messages | Where-Object { $_.role -ne 'system' })
    $sys = if ($body.system -or @($body.messages | Where-Object { $_.role -eq 'system' }).Count) { ', sys' } else { '' }
    $name = if ($path -eq '/v1/messages') { 'anthropic' } elseif ($path -like '/api/*') { 'openrouter' } else { 'openai' }
    $parts = @("$name($($msgs.Count) msgs$sys): ", [string]$msgs[-1].content)
    $sb = [Text.StringBuilder]::new()
    if ($name -eq 'anthropic') {
        [void]$sb.Append("event: message_start`ndata: $(J @{ type = 'message_start'; message = @{ model = $body.model; usage = @{ input_tokens = 11 } } })`n`n")
        foreach ($p in $parts) { [void]$sb.Append("event: content_block_delta`ndata: $(J @{ type = 'content_block_delta'; index = 0; delta = @{ type = 'text_delta'; text = $p } })`n`n") }
        [void]$sb.Append("event: message_delta`ndata: $(J @{ type = 'message_delta'; delta = @{ stop_reason = 'end_turn' }; usage = @{ output_tokens = 5 } })`n`n")
        [void]$sb.Append("event: message_stop`ndata: {`"type`":`"message_stop`"}`n`n")
    } else {
        foreach ($p in $parts) { [void]$sb.Append("data: $(J @{ model = $body.model; choices = @(@{ index = 0; delta = @{ content = $p } }) })`n`n") }
        $usage = @{ prompt_tokens = 12; completion_tokens = 6 }
        if ($name -eq 'openrouter') { $usage.cost = 0.0007 }
        [void]$sb.Append("data: $(J @{ model = $body.model; choices = @(); usage = $usage })`n`ndata: [DONE]`n`n")
    }
    Send $ctx 200 $sb.ToString() 'text/event-stream'
}
