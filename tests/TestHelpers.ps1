# Helpers for tests that drive the real server over its HTTP API. Tests never call the app's functions directly; helpers
# are named Verb-NwT* so they can't be mistaken for (or shadow) the app's Verb-Nw* functions.
# Dot-source from BeforeAll:  . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
[Net.ServicePointManager]::DefaultConnectionLimit = 64
[Net.ServicePointManager]::Expect100Continue = $false

$script:NwRepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$script:NwPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Start-NwTTestServer {
    <# Starts app\Start-NativeApp.ps1 in a hidden Windows PowerShell 5.1 process, no window (unless -Window), temp data
       dir. Returns { Base; Token; Port; Url; Process; DataDir }. Extra server parameters go in -Arguments. #>
    param(
        [int]$HeartbeatSec = 600,
        [string[]]$Arguments = @(),
        [string]$DataDir = (Join-Path $env:TEMP "nw-test-$([guid]::NewGuid().ToString('N').Substring(0,8))"),
        [string]$AppRoot = (Join-Path $NwRepoRoot 'app'),
        [ValidateSet('App', 'Browser', 'None')][string]$Window = 'None'
    )
    $ready = Join-Path $DataDir 'ready.json'
    New-Item -ItemType Directory -Force $DataDir | Out-Null
    Remove-Item -LiteralPath $ready -ErrorAction SilentlyContinue
    $argList = @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned', '-File', "`"$AppRoot\Start-NativeApp.ps1`"",
        '-Window', $Window, '-HeartbeatSec', $HeartbeatSec, '-DataDir', "`"$DataDir`"", '-ReadyFile', "`"$ready`"") + $Arguments
    $proc = Start-Process $NwPowerShell -PassThru -WindowStyle Hidden -ArgumentList $argList
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path $ready)) {
        if ($proc.HasExited) { throw "Server exited early with code $($proc.ExitCode)" }
        if ($sw.Elapsed.TotalSeconds -gt 30) { throw 'Server not ready after 30 s' }
        Start-Sleep -Milliseconds 100
    }
    Start-Sleep -Milliseconds 100   # let the writer finish
    $cfg = Get-Content $ready -Raw | ConvertFrom-Json
    [pscustomobject]@{ Base = "http://127.0.0.1:$($cfg.port)"; Token = $cfg.token; Port = [int]$cfg.port; Url = $cfg.url
        Process = $proc; DataDir = $DataDir }
}

function Stop-NwTTestServer($Server, [switch]$KeepData) {
    if (-not $Server) { return }
    if ($Server.Process -and -not $Server.Process.HasExited) { Stop-Process -Id $Server.Process.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 300
    if (-not $KeepData) { Remove-Item $Server.DataDir -Recurse -Force -ErrorAction SilentlyContinue }
}

function Invoke-NwTApi {
    <# Raw HTTP call. Returns { Status; Body; Json; Headers }; never throws on HTTP error codes.
       -NoToken omits the X-NW-Token header; -Cookie sends a cookie. #>
    param($Server, [string]$Path, [string]$Method = 'GET', $Body, [switch]$NoToken, [string]$Cookie, [hashtable]$Headers = @{})
    $r = [Net.HttpWebRequest]::Create("$($Server.Base)$Path")
    $r.Method = $Method; $r.AllowAutoRedirect = $false; $r.Timeout = 30000
    if (-not $NoToken) { $r.Headers['X-NW-Token'] = $Server.Token }
    foreach ($k in $Headers.Keys) { $r.Headers[$k] = $Headers[$k] }
    if ($Cookie) { $r.Headers['Cookie'] = $Cookie }
    if ($null -ne $Body) {
        $json = if ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Compress -Depth 10 }
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $r.ContentType = 'application/json'; $r.ContentLength = $bytes.Length
        $s = $r.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
    } elseif ($Method -ne 'GET') { $r.ContentLength = 0 }
    try { $resp = $r.GetResponse() } catch [Net.WebException] { $resp = $_.Exception.Response; if (-not $resp) { throw } }
    try {
        $text = [IO.StreamReader]::new($resp.GetResponseStream()).ReadToEnd()
        [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $text; Headers = $resp.Headers
            Json = $(try { $text | ConvertFrom-Json } catch { $null }) }
    } finally { $resp.Close() }
}

function Read-NwTEvents {
    <# Reads the SSE stream from the start (or after -After) until -Until returns true for an event, or the timeout.
       -IdleSec: stop when nothing (not even the 10 s keep-alive) arrives for this long. Returns events as { id; type; data }. #>
    param($Server, [scriptblock]$Until = { $false }, [int]$TimeoutSec = 60, [int]$After = -1, [int]$IdleSec = 15)
    $r = [Net.HttpWebRequest]::Create("$($Server.Base)/api/events")
    $r.Headers['X-NW-Token'] = $Server.Token; $r.ReadWriteTimeout = $IdleSec * 1000; $r.Timeout = 15000
    if ($After -ge 0) { $r.Headers['Last-Event-ID'] = "$After" }
    $events = [Collections.Generic.List[object]]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $resp = $r.GetResponse()
    try {
        $sr = [IO.StreamReader]::new($resp.GetResponseStream())
        $cur = @{}
        while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
            try { $line = $sr.ReadLine() } catch { break }   # idle timeout (IOException or WebException)
            if ($null -eq $line) { break }
            if ($line -like 'id: *') { $cur.id = [int]$line.Substring(4) }
            elseif ($line -like 'event: *') { $cur.type = $line.Substring(7) }
            elseif ($line -like 'data: *') { $cur.data = ($line.Substring(6) | ConvertFrom-Json).data }
            elseif ($line -eq '' -and $cur.type) {
                $e = [pscustomobject]$cur; $events.Add($e); $cur = @{}
                if (& $Until $e) { break }
            }
        }
    } finally { $r.Abort() }
    , $events.ToArray()
}

function Start-NwTJob($Server, [string]$Action, [hashtable]$Arguments = @{}) {
    $r = Invoke-NwTApi $Server '/api/jobs' -Method POST -Body @{ action = $Action; arguments = $Arguments }
    if ($r.Status -ne 202) { throw "job $Action -> $($r.Status) $($r.Body)" }
    $r.Json.id
}

function Wait-NwTJobEvent($Server, [string]$Id, [string]$Type, [int]$TimeoutSec = 60) {
    <# All events of job $Id up to and including the first of type $Type. #>
    # Parentheses unroll the array Read-NwTEvents returns, so Where-Object sees events one at a time.
    @((Read-NwTEvents $Server -TimeoutSec $TimeoutSec -Until { param($e) $e.data.id -eq $Id -and $e.type -eq $Type }) |
        Where-Object { $_.data.id -eq $Id })
}

function Send-NwTRawHttp([string]$Address, [int]$Port, [string]$HostHeader, [string]$Path, [string]$Token) {
    # Raw request so the Host header and source address can be chosen freely. Returns the status code.
    $c = [Net.Sockets.TcpClient]::new()
    try {
        if (-not $c.ConnectAsync($Address, $Port).Wait(1000) -or -not $c.Connected) { throw "connection to ${Address}:$Port refused" }
        $s = $c.GetStream(); $s.ReadTimeout = 10000
        $req = "GET $Path HTTP/1.1`r`nHost: $HostHeader`r`nX-NW-Token: $Token`r`nConnection: close`r`n`r`n"
        $b = [Text.Encoding]::ASCII.GetBytes($req); $s.Write($b, 0, $b.Length)
        $first = [IO.StreamReader]::new($s).ReadLine()
        [int]($first -split ' ')[1]
    } finally { $c.Close() }
}
