BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:work = Join-Path $env:TEMP "nw-build-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Force $work | Out-Null
}
AfterAll { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Portable build' {
    It 'builds a folder and zip that start from anywhere' {
        $out = Join-Path $work 'My App\NativeApp'   # a space in the path on purpose
        & $NwPowerShell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $NwRepoRoot 'build\Build-NativeApp.ps1') -OutDir $out -Zip | Out-Null
        Join-Path $out 'NativeApp.cmd' | Should -Exist
        Join-Path $out 'app\Start-NativeApp.ps1' | Should -Exist
        Join-Path $out 'data' | Should -Exist
        "$out.zip" | Should -Exist
        $srv = Start-NwTTestServer -AppRoot (Join-Path $out 'app') -DataDir (Join-Path $out 'data')
        try { (Invoke-NwTApi $srv '/api/bootstrap').Status | Should -Be 200 } finally { Stop-NwTTestServer $srv -KeepData }
    }

    It 'refuses to replace a folder that is not an earlier build' {
        $other = Join-Path $work 'other'; New-Item -ItemType Directory -Force $other | Out-Null; Set-Content (Join-Path $other 'keep.txt') 'x'
        $p = Start-Process $NwPowerShell -Wait -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', "`"$(Join-Path $NwRepoRoot 'build\Build-NativeApp.ps1')`"", '-OutDir', "`"$other`"")
        $p.ExitCode | Should -Not -Be 0
        Join-Path $other 'keep.txt' | Should -Exist
    }
}

Describe 'Scaffolding a new app' -Skip:(-not (Test-Path (Join-Path $PSScriptRoot '..\New-NativeApp.ps1'))) {
    It 'creates a renamed copy whose server starts and answers with the new name and header' {
        $dest = Join-Path $work 'DiskDoctor'
        & $NwPowerShell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $NwRepoRoot 'New-NativeApp.ps1') -Name DiskDoctor -Prefix Dd -Destination $dest | Out-Null
        Join-Path $dest 'DiskDoctor.cmd' | Should -Exist
        Join-Path $dest 'app\Start-DiskDoctor.ps1' | Should -Exist
        Join-Path $dest 'app\core\DiskDoctor.psm1' | Should -Exist
        Join-Path $dest 'app\window\Show-DdWindow.ps1' | Should -Exist
        Join-Path $dest 'New-NativeApp.ps1' | Should -Not -Exist
        $left = @(Get-ChildItem (Join-Path $dest 'app') -Recurse -File -Include *.ps1, *.psm1, *.js, *.html) + @(Get-Item (Join-Path $dest '*.cmd')) | Select-String -CaseSensitive -Pattern 'NativeApp|\bNw[A-Z.]|\bnw\b|X-NW-'
        $left | Should -BeNullOrEmpty

        # Start it with plain HTTP (the helpers here speak X-NW-Token; the new app wants X-DD-Token).
        $ready = Join-Path $dest 'data\ready.json'
        $p = Start-Process $NwPowerShell -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned',
            '-File', "`"$dest\app\Start-DiskDoctor.ps1`"", '-Window', 'None', '-ReadyFile', "`"$ready`"")
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while (-not (Test-Path $ready) -and $sw.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
            Start-Sleep -Milliseconds 100
            $cfg = Get-Content $ready -Raw | ConvertFrom-Json
            $srv = [pscustomobject]@{ Base = "http://127.0.0.1:$($cfg.port)"; Token = $cfg.token }
            (Invoke-NwTApi $srv '/api/bootstrap').Status | Should -Be 401   # wrong header name
            $r = Invoke-NwTApi $srv '/api/bootstrap' -NoToken -Headers @{ 'X-DD-Token' = $cfg.token }
            $r.Status | Should -Be 200
            $r.Json.title | Should -Be 'DiskDoctor'
        } finally { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
}
