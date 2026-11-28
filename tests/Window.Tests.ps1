# The app window with and without the WebView2 Runtime, seen from a real launch. The server is started with stub programs
# for the window host and the default browser (-WindowHostPath / -BrowserPath), so nothing real opens: each stub writes
# the arguments it was started with to a file next to it.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:work = Join-Path $env:TEMP "nw-win-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Force $work | Out-Null

    function New-NwTStubProgram([string]$Name) {
        $dir = Join-Path $work "$Name-$([guid]::NewGuid().ToString('N').Substring(0,6))"
        New-Item -ItemType Directory -Force $dir | Out-Null
        $stub = Join-Path $dir "$Name.cmd"
        [IO.File]::WriteAllText($stub, "@echo %*>`"$dir\args.txt`"`r`n", [Text.Encoding]::ASCII)
        [pscustomobject]@{ Path = $stub; ArgsFile = Join-Path $dir 'args.txt' }
    }
    function Wait-NwTStubArgs($Stub, [int]$TimeoutSec = 20) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path $Stub.ArgsFile) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec) { Start-Sleep -Milliseconds 100 }
        Start-Sleep -Milliseconds 300
        if (Test-Path $Stub.ArgsFile) { (Get-Content $Stub.ArgsFile -Raw).Trim() }
    }
    function Start-NwTWindowServer([string]$Window, [string]$WebView2Version, $WindowHost, $Browser) {
        Start-NwTTestServer -Window $Window -Arguments @('-WebView2Version', $WebView2Version,
            '-WindowHostPath', "`"$($WindowHost.Path)`"", '-BrowserPath', "`"$($Browser.Path)`"")
    }
}
AfterAll { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Opening the app window' {
    BeforeEach {
        $script:windowHost = New-NwTStubProgram 'windowhost'
        $script:browser = New-NwTStubProgram 'browser'
    }
    AfterEach { Stop-NwTTestServer $srv }

    It 'opens its own window on the tokened URL when the WebView2 Runtime is present' {
        $script:srv = Start-NwTWindowServer App '131.0.2903.70' $windowHost $browser
        $a = Wait-NwTStubArgs $windowHost
        $a | Should -Match '-STA'
        $a | Should -Match ([regex]::Escape((Join-Path $NwRepoRoot 'app\window\Show-NwWindow.ps1')))
        $a | Should -Match ([regex]::Escape("-Url `"$($srv.Url)`""))
        $a | Should -Match ([regex]::Escape("-Icon `"$(Join-Path $NwRepoRoot 'app\ui\icon.ico')`""))
        $a | Should -Match ([regex]::Escape("-DataDir `"$(Join-Path $srv.DataDir "webview-$($srv.Port)")`""))
        Test-Path $browser.ArgsFile | Should -BeFalse
    }

    It 'falls back to the default browser when the WebView2 Runtime is missing' {
        $script:srv = Start-NwTWindowServer App 'None' $windowHost $browser
        Wait-NwTStubArgs $browser | Should -Be $srv.Url
        Test-Path $windowHost.ArgsFile | Should -BeFalse
    }

    It 'uses the default browser when asked to' {
        $script:srv = Start-NwTWindowServer Browser '131.0.2903.70' $windowHost $browser
        Wait-NwTStubArgs $browser | Should -Be $srv.Url
        Test-Path $windowHost.ArgsFile | Should -BeFalse
    }
}

Describe 'Window host prerequisites' {
    It 'ships the WebView2 SDK assemblies and a loader per architecture' {
        foreach ($f in 'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll', 'x64\WebView2Loader.dll', 'x86\WebView2Loader.dll', 'arm64\WebView2Loader.dll') {
            Join-Path $NwRepoRoot "app\window\lib\$f" | Should -Exist
        }
    }

    It 'has an icon that .NET Framework can load at small sizes' {
        $out = & $NwPowerShell -NoProfile -Command "Add-Type -AssemblyName System.Drawing; (New-Object Drawing.Icon '$NwRepoRoot\app\ui\icon.ico', 16, 16).ToBitmap().Width"
        $out | Should -Be '16'
    }
}
