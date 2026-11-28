# Core routes: heartbeat (keeps the server alive), event stream, bootstrap info for the UI, quit.

Register-NwRoute GET '^/api/heartbeat$' {
    param($Http)
    $NwState.LastBeat = [DateTime]::UtcNow
    Send-NwJson $Http 200 @{ ok = $true }
}

Register-NwRoute GET '^/api/events$' {
    param($Http)
    $from = 0
    $last = $Http.Request.Headers['Last-Event-ID']
    if ($last -match '^\d+$') { $from = [int]$last + 1 }
    Write-NwEventStream $Http $from
}

# The UI cannot read the HttpOnly cookie, but needs the token for the X-NW-Token header on POSTs.
Register-NwRoute GET '^/api/bootstrap$' {
    param($Http)
    $mode = if ($NwState.WindowInfo) { $NwState.WindowInfo.Mode } else { 'None' }
    Send-NwJson $Http 200 @{ token = $NwState.Token; title = $NwState.Title; version = $NwState.Version; window = $mode }
}

# Quit from the UI: the server loop ends, then the window host is stopped (Start-NativeApp.ps1 finally block).
Register-NwRoute POST '^/api/quit$' {
    param($Http)
    Send-NwJson $Http 200 @{ ok = $true }
    Write-NwLog 'Quit requested by the UI'
    $NwState.Stop = $true
}
