# Event stream: one ordered, append-only log of typed events that the UI reads over SSE (GET /api/events).
# The index in $NwState.Events is the SSE id, so a reconnecting EventSource resumes via Last-Event-ID.
# Emit from anywhere (any runspace): Add-NwEvent 'my_type' @{ ... }. The UI renders it with nw.on('my_type', fn).

function Add-NwEvent {
    param([Parameter(Mandatory)][string]$Type, [hashtable]$Data = @{})
    # Serialise once here so readers never see a half-built hashtable.
    $json = ConvertTo-Json -InputObject @{ type = $Type; data = $Data; time = [DateTime]::UtcNow.ToString('o') } -Compress -Depth 10
    [void]$NwState.Events.Add(@{ type = $Type; json = $json })
}

function Write-NwEventStream {
    <# Streams events from index $From until the server stops or the client goes away. Blocks its runspace. #>
    param($Http, [int]$From = 0)
    $res = $Http.Response
    $res.ContentType = 'text/event-stream; charset=utf-8'
    $res.Headers.Add('Cache-Control', 'no-cache')
    $res.SendChunked = $true
    $out = $res.OutputStream
    $next = $From; $lastWrite = [DateTime]::UtcNow
    try {
        # HttpListener sends the response headers only with the first body bytes; without this an empty log keeps the
        # browser's EventSource un-opened until the first keep-alive ping.
        $b = [Text.Encoding]::UTF8.GetBytes(": open`nretry: 2000`n`n"); $out.Write($b, 0, $b.Length); $out.Flush()
        while (-not $NwState.Stop) {
            $sent = $false
            while ($next -lt $NwState.Events.Count) {
                $e = $NwState.Events[$next]
                $b = [Text.Encoding]::UTF8.GetBytes("id: $next`nevent: $($e.type)`ndata: $($e.json)`n`n")
                $out.Write($b, 0, $b.Length); $next++; $sent = $true
            }
            if (-not $sent -and ([DateTime]::UtcNow - $lastWrite).TotalSeconds -ge 10) {
                $b = [Text.Encoding]::UTF8.GetBytes(": ping`n`n"); $out.Write($b, 0, $b.Length); $sent = $true
            }
            if ($sent) { $out.Flush(); $lastWrite = [DateTime]::UtcNow }
            Start-Sleep -Milliseconds 100
        }
    } catch {
        # client went away
    } finally { try { $res.Close() } catch {} }
}
