#requires -Version 5.1
<#
.SYNOPSIS
Starts the NativeApp local server and opens the app window. Started hidden by NativeApp.cmd.

.PARAMETER Window
App = the app's own window (WebView2), falling back to the default browser; Browser = default browser; None = no
window (tests).
.PARAMETER DataDir
Runtime data folder (settings, secrets, log, scratch). Default: <app folder>\data.
.PARAMETER HeartbeatSec
The server stops after this many seconds without a heartbeat from the window or the page.
.PARAMETER ReadyFile
When set, {port, token, url, pid} is written here once the server is listening (tests use it).
.PARAMETER WebView2Version
Tests only: the WebView2 Runtime version to assume instead of the installed one; None acts as a machine without it.
.PARAMETER WindowHostPath
Tests only: a program started with the window host's arguments instead of Windows PowerShell.
.PARAMETER BrowserPath
Tests only: a program started with the app URL instead of the default browser.
.PARAMETER AiBaseUrl
Tests only: sends every AI provider call (Anthropic, OpenAI, OpenRouter) to this base URL (a local fake) instead.
#>
param(
    [ValidateSet('App', 'Browser', 'None')] [string]$Window = 'App',
    [string]$DataDir,
    [int]$HeartbeatSec = 15,
    [string]$ReadyFile,
    [string]$WebView2Version,
    [string]$WindowHostPath,
    [string]$BrowserPath,
    [string]$AiBaseUrl
)
# Windows PowerShell 5.1 started from PowerShell 7 inherits PS7's module folders and then can't load its own cmdlets.
if ($PSVersionTable.PSEdition -ne 'Core') { $env:PSModulePath = (@($env:PSModulePath -split ';') | Where-Object { $_ -and $_ -notmatch '\\PowerShell\\(7[^\\]*\\)?Modules\\?$' }) -join ';' }
$ErrorActionPreference = 'Stop'
$appRoot = $PSScriptRoot
$rootDir = Split-Path $appRoot -Parent
if (-not $DataDir) { $DataDir = Join-Path $rootDir 'data' }
$DataDir = (New-Item -ItemType Directory -Force $DataDir).FullName

# Shared state: a synchronized hashtable visible in every runspace. Data only - never scriptblocks (they are bound to
# the runspace that created them; registries are rebuilt per runspace by the module loader instead).
$global:NwState = [hashtable]::Synchronized(@{
    Title      = 'NativeApp'
    Version    = '0.1.0'
    AppRoot    = $appRoot
    UiRoot     = Join-Path $appRoot 'ui'
    DataDir    = $DataDir
    LogFile    = Join-Path $DataDir 'nativeapp.log'
    Token      = $null
    Port       = 0
    CookieName = $null
    Events     = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())   # SSE log (core\Events.ps1)
    Background = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())   # runspaces to reap (core\Server.ps1)
    Work       = [hashtable]::Synchronized(@{})                                          # -Key -> background handle
    Jobs       = [hashtable]::Synchronized(@{})                                          # job id -> record (core\Jobs.ps1)
    Chat       = [hashtable]::Synchronized(@{ Messages = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
                     Busy = $false; Cancel = $false; Handle = $null })                   # the conversation (core\Chat.ps1)
    AiStatus   = [hashtable]::Synchronized(@{})                                          # cached agent checks (core\Ai.ps1)
    AiBaseUrl  = $AiBaseUrl
    LastBeat   = [DateTime]::UtcNow
    Stop       = $false
    Lock       = [object]::new()
    WindowInfo = $null
})

Import-Module (Join-Path $appRoot 'core\NativeApp.psm1') -Force
$NwState.Iss = New-NwSessionState
# One instance per data folder: an exclusive lock held for the server's lifetime.
try { $NwState.DataLock = [IO.File]::Open((Join-Path $DataDir 'nativeapp.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
catch {
    $msg = "$($NwState.Title) is already running from this folder ($DataDir). Use its window, or close it first."
    Write-NwLog $msg
    if ($Window -ne 'None') { Add-Type -AssemblyName System.Windows.Forms; [void][Windows.Forms.MessageBox]::Show($msg, $NwState.Title) }
    exit 3
}
Clear-NwScratch   # scratch (data\t) left by a crash or a kill
# Child processes get their temp files inside the app folder too: nothing is written outside it.
$env:TEMP = $env:TMP = (New-Item -ItemType Directory -Force (Join-Path $DataDir 't\tmp')).FullName

$bound = Start-NwListener
$NwState.Port = $bound.Port
$NwState.Token = New-NwToken
$NwState.CookieName = "nw$($bound.Port)"   # cookies aren't port-scoped; avoid clashing with an older launch
$url = "http://127.0.0.1:$($NwState.Port)/?t=$($NwState.Token)"
Write-NwLog "Listening on 127.0.0.1:$($NwState.Port)"

if ($ReadyFile) {
    $tmp = "$ReadyFile.tmp"
    Set-Content -Path $tmp -Encoding ASCII -Value (ConvertTo-Json -Compress -InputObject @{ port = $NwState.Port; token = $NwState.Token; url = $url; pid = $PID })
    Move-Item $tmp $ReadyFile -Force
}
$NwState.LastBeat = [DateTime]::UtcNow
if ($Window -ne 'None') {
    $win = @{ Url = $url; Mode = $Window; BrowserPath = $BrowserPath; WindowHostPath = $WindowHostPath }
    if ($WebView2Version) { $win.WebView2Version = $(if ($WebView2Version -eq 'None') { '' } else { $WebView2Version }) }
    $NwState.WindowInfo = Open-NwWindow @win
}

try {
    Invoke-NwServerLoop -Listener $bound.Listener -HeartbeatSec $HeartbeatSec
} finally {
    foreach ($id in @($NwState.Jobs.Keys)) { try { Stop-NwJob $id } catch {} }
    try { [void](Stop-NwChatTurn) } catch {}
    if ($NwState.WindowInfo) { Close-NwWindow $NwState.WindowInfo }
    Write-NwLog 'Stopped'
}
