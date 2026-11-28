# App window: the app's own window (window\Show-NwWindow.ps1, a WebView2 control in a WinForms form), falling back to
# the default browser when the WebView2 Runtime is missing. Not Edge app mode: an Edge profile signs in to the user's
# Microsoft account, syncs, and offers to save passwords (Knucklehead ADR-0006).

function Get-NwWebView2Version {
    <# The installed Evergreen WebView2 Runtime version, or $null (EdgeUpdate client key, per machine or per user). #>
    $id = '{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    foreach ($k in "HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\$id", "HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\$id",
        "HKCU:\Software\Microsoft\EdgeUpdate\Clients\$id") {
        $pv = (Get-ItemProperty $k -ErrorAction SilentlyContinue).pv
        if ($pv -and $pv -ne '0.0.0.0') { return $pv }
    }
}

function Open-NwWindow {
    <# Opens the app at $Url (which carries the launch token). Returns @{ Mode; DataDir; Process } for Close-NwWindow.
       Tests inject -WebView2Version ('' = no runtime), -WindowHostPath and -BrowserPath so nothing real opens. #>
    param([Parameter(Mandatory)][string]$Url, [ValidateSet('App', 'Browser')][string]$Mode = 'App',
        [AllowNull()][AllowEmptyString()][string]$WebView2Version, [string]$WindowHostPath, [string]$BrowserPath)
    if ($Mode -eq 'App') {
        $wv = if ($PSBoundParameters.ContainsKey('WebView2Version')) { $WebView2Version } else { Get-NwWebView2Version }
        if ($wv) {
            # WebView2's profile (~50 MB) lives in data\ like everything else and is deleted when the server stops.
            $dataDir = Join-Path $NwState.DataDir "webview-$($NwState.Port)"
            $app = Split-Path $PSScriptRoot
            $hostExe = if ($WindowHostPath) { $WindowHostPath } else { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }
            $p = Start-Process $hostExe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-STA',
                '-ExecutionPolicy', 'RemoteSigned', '-WindowStyle', 'Hidden', '-File', "`"$(Join-Path $app 'window\Show-NwWindow.ps1')`"",
                '-Url', "`"$Url`"", '-DataDir', "`"$dataDir`"", '-Icon', "`"$(Join-Path $app 'ui\icon.ico')`"", '-Title', "`"$($NwState.Title)`"")
            Write-NwLog "Opened app window (WebView2 $wv)"
            return @{ Mode = 'App'; DataDir = $dataDir; Process = $p }
        }
        Write-NwLog 'WebView2 Runtime not found - using the default browser'
    }
    if ($BrowserPath) { Start-Process $BrowserPath -ArgumentList $Url | Out-Null } else { Start-Process $Url | Out-Null }
    @{ Mode = 'Browser'; DataDir = $null; Process = $null }
}

function Close-NwWindow($Info) {
    if (-not $Info -or -not $Info.DataDir) { return }
    # WebView2's browser processes exit on their own once the host is gone; their files can stay locked a moment.
    if ($Info.Process) { Stop-Process -Id $Info.Process.Id -Force -ErrorAction SilentlyContinue }
    for ($i = 0; $i -lt 10 -and (Test-Path $Info.DataDir); $i++) {
        Start-Sleep -Milliseconds 500
        Remove-Item $Info.DataDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
