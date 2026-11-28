# Server host: listener, request runspace pool, background-runspace reaping, heartbeat shutdown, log, scratch.

function New-NwToken {
    $bytes = [byte[]]::new(32); [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    ([BitConverter]::ToString($bytes) -replace '-').ToLower()
}

function Start-NwListener {
    <# Binds http://127.0.0.1:<random free port>/ ; retries if the port is taken between probe and bind. #>
    for ($i = 0; $i -lt 10; $i++) {
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $l = [Net.HttpListener]::new()
        $l.Prefixes.Add("http://127.0.0.1:$port/")
        $l.IgnoreWriteExceptions = $true
        try { $l.Start(); return @{ Listener = $l; Port = $port } } catch { $l.Close() }
    }
    throw 'Could not bind a loopback port'
}

function New-NwSessionState {
    <# The InitialSessionState every pool/background runspace uses: core module + $NwState. #>
    $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::RemoteSigned
    $iss.ImportPSModule(@(Join-Path $script:NwAppRoot 'core\NativeApp.psm1'))
    $iss.Variables.Add([Management.Automation.Runspaces.SessionStateVariableEntry]::new('NwState', $NwState, 'NativeApp shared state'))
    $iss
}

function Start-NwBackground {
    <# Runs a command in its own runspace (long work must not hold a request runspace). Reaped by the main loop.
       -Key registers it in $NwState.Work so it can be found again (e.g. by job id). #>
    param([Parameter(Mandatory)][string]$Command, [hashtable]$Parameters = @{}, [string]$Key)
    $rs = [RunspaceFactory]::CreateRunspace($NwState.Iss); $rs.Open()
    $ps = [PowerShell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddCommand($Command).AddParameters($Parameters)
    $h = @{ PowerShell = $ps; Runspace = $rs; Async = $ps.BeginInvoke(); Key = $Key }
    [void]$NwState.Background.Add($h)
    if ($Key) { $NwState.Work[$Key] = $h }
    $h
}

function Invoke-NwServerLoop {
    param([Parameter(Mandatory)]$Listener, [int]$HeartbeatSec = 15, [scriptblock]$OnTick)
    # Max 48: every open SSE connection holds one pool runspace for its lifetime.
    $pool = [RunspaceFactory]::CreateRunspacePool(2, 48, $NwState.Iss, $Host)
    $pool.Open()
    $inflight = [Collections.Generic.List[object]]::new()
    try {
        $pending = $Listener.GetContextAsync()
        while (-not $NwState.Stop) {
            if ($pending.Wait(250)) {
                $ps = [PowerShell]::Create(); $ps.RunspacePool = $pool
                [void]$ps.AddCommand('Invoke-NwRequest').AddParameter('Context', $pending.Result)
                $inflight.Add(@{ ps = $ps; ar = $ps.BeginInvoke() })
                $pending = $Listener.GetContextAsync()
            }
            for ($i = $inflight.Count - 1; $i -ge 0; $i--) {
                if ($inflight[$i].ar.IsCompleted) { $inflight[$i].ps.Dispose(); $inflight.RemoveAt($i) }
            }
            for ($i = $NwState.Background.Count - 1; $i -ge 0; $i--) {
                $h = $NwState.Background[$i]
                if ($h.Async.IsCompleted) {
                    if ($h.PowerShell.HadErrors) { foreach ($e in $h.PowerShell.Streams.Error) { Write-NwLog "background error: $e" } }
                    $h.PowerShell.Dispose(); $h.Runspace.Dispose(); $NwState.Background.RemoveAt($i)
                    if ($h.Key -and $NwState.Work[$h.Key] -eq $h) { $NwState.Work.Remove($h.Key) }
                }
            }
            if (([DateTime]::UtcNow - $NwState.LastBeat).TotalSeconds -gt $HeartbeatSec) {
                Write-NwLog 'Heartbeat lost - stopping'; $NwState.Stop = $true
            }
            if ($OnTick) { & $OnTick }
        }
    } finally {
        $NwState.Stop = $true
        foreach ($h in @($NwState.Background)) { try { $h.PowerShell.Stop() } catch {} }
        Start-Sleep -Milliseconds 300   # let SSE loops notice Stop
        try { $Listener.Stop(); $Listener.Close() } catch {}
        try { $pool.Close() } catch {}
    }
}

function Write-NwLog([string]$Message) {
    if (-not $NwState.LogFile) { return }
    try { [IO.File]::AppendAllText($NwState.LogFile, ("{0:s} {1}`r`n" -f (Get-Date), $Message)) } catch {}
}

function Get-NwScratchDir([Parameter(Mandatory)][string]$Name) {
    <# Short-lived scratch inside the app folder: <DataDir>\t\<Name>. Callers delete it; launch empties t\. #>
    Join-Path $NwState.DataDir "t\$Name"
}

function Clear-NwScratch {
    <# At launch (this instance holds the data folder lock): scratch left by a crash or a kill. #>
    $t = Join-Path $NwState.DataDir 't'
    if (Test-Path -LiteralPath $t) { Get-ChildItem -LiteralPath $t -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
}

function Write-NwFileAtomic([string]$Path, [string]$Text) {
    <# Temp file then swap, so a crash mid-write never leaves a half-written file. UTF-8, no BOM. #>
    [IO.File]::WriteAllText("$Path.tmp", $Text, [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace("$Path.tmp", $Path, [NullString]::Value) } else { [IO.File]::Move("$Path.tmp", $Path) }
}
