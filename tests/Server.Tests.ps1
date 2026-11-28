BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:srv = Start-NwTTestServer
}
AfterAll { Stop-NwTTestServer $script:srv }

Describe 'Local server security' {
    It 'listens on a random loopback port and accepts requests carrying the launch token' {
        $srv.Port | Should -BeGreaterThan 0
        $srv.Token | Should -Match '^[0-9a-f]{64}$'
        (Invoke-NwTApi $srv '/api/heartbeat').Status | Should -Be 200
    }

    It 'rejects requests without the token, or with a wrong one' {
        (Invoke-NwTApi $srv '/api/heartbeat' -NoToken).Status | Should -Be 401
        (Invoke-NwTApi $srv '/api/events' -NoToken).Status | Should -Be 401
        (Invoke-NwTApi $srv '/' -NoToken).Status | Should -Be 401
        (Invoke-NwTApi $srv '/api/heartbeat' -NoToken -Headers @{ 'X-NW-Token' = ('0' * 64) }).Status | Should -Be 401
    }

    It 'rejects a Host header other than 127.0.0.1:<port> (DNS rebinding)' {
        Send-NwTRawHttp '127.0.0.1' $srv.Port "evil.example:$($srv.Port)" '/api/heartbeat' $srv.Token | Should -Not -Be 200
    }

    It 'swaps the launch URL token for an HttpOnly cookie that allows reads but not POSTs' {
        $r = Invoke-NwTApi $srv "/?t=$($srv.Token)" -NoToken
        $r.Status | Should -Be 302
        $r.Headers['Set-Cookie'] | Should -Match 'HttpOnly'
        $r.Headers['Set-Cookie'] | Should -Match 'SameSite=Strict'
        $cookie = ($r.Headers['Set-Cookie'] -split ';')[0]
        (Invoke-NwTApi $srv '/api/heartbeat' -NoToken -Cookie $cookie).Status | Should -Be 200
        (Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{} -NoToken -Cookie $cookie).Status | Should -Be 403
    }

    It 'serves the UI as files under a CSP that forbids inline script' {
        $r = Invoke-NwTApi $srv '/'
        $r.Status | Should -Be 200
        $r.Headers['Content-Security-Policy'] | Should -Match "default-src 'self'"
        $r.Body | Should -Match '<script src="app.js"'
        $r.Body | Should -Not -Match '<script>'
        (Invoke-NwTApi $srv '/app.js').Status | Should -Be 200
        (Invoke-NwTApi $srv '/icon.ico').Status | Should -Be 200
    }

    It 'does not serve files outside the UI folder' {
        $r = Invoke-NwTApi $srv '/..%5C..%5CStart-NativeApp.ps1'
        $r.Status | Should -BeIn @(403, 404)
        $r.Body | Should -Not -Match 'param\('
    }

    It 'hands the token to the page through /api/bootstrap' {
        $j = (Invoke-NwTApi $srv '/api/bootstrap').Json
        $j.token | Should -Be $srv.Token
        $j.title | Should -Be 'NativeApp'
    }
}

Describe 'Settings' {
    It 'returns every declared setting with its default and schema' {
        $j = (Invoke-NwTApi $srv '/api/settings').Json
        $j.values.jobs.confirm_all | Should -BeFalse
        $j.schema.ui.density.allowed | Should -Contain 'compact'
    }

    It 'saves a valid change to data\settings.json and refuses unknown names or wrong types' {
        (Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ui = @{ density = 'COMPACT' } }).Json.values.ui.density | Should -Be 'compact'
        (Get-Content (Join-Path $srv.DataDir 'settings.json') -Raw | ConvertFrom-Json).ui.density | Should -Be 'compact'
        (Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ui = @{ nope = 1 } }).Status | Should -Be 400
        (Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ jobs = @{ confirm_all = 'yes' } }).Status | Should -Be 400
        (Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ ui = @{ density = 'huge' } }).Status | Should -Be 400
    }
}

Describe 'Secrets' {
    It 'stores a secret encrypted and only ever returns it masked' {
        $r = Invoke-NwTApi $srv '/api/secrets/api_key' -Method POST -Body @{ value = 'sk-test-1234567890abcdef' }
        $r.Status | Should -Be 200
        $r.Body | Should -Not -Match '1234567890'
        ($r.Json.secrets | Where-Object name -eq 'api_key').masked | Should -Be 'sk-...cdef'
        Get-Content (Join-Path $srv.DataDir 'secrets.json') -Raw | Should -Not -Match 'sk-test'
    }

    It 'deletes a secret' {
        (Invoke-NwTApi $srv '/api/secrets/api_key/delete' -Method POST).Status | Should -Be 200
        (Invoke-NwTApi $srv '/api/secrets').Json.secrets.name | Should -Not -Contain 'api_key'
        (Invoke-NwTApi $srv '/api/secrets/api_key/delete' -Method POST).Status | Should -Be 404
    }
}

Describe 'Lifetime' {
    It 'stops by itself when the heartbeat stops' {
        $s = Start-NwTTestServer -HeartbeatSec 3
        try { $s.Process.WaitForExit(20000) | Should -BeTrue }
        finally { Stop-NwTTestServer $s }
    }

    It 'refuses a second instance on the same data folder' {
        $p = Start-Process $NwPowerShell -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'RemoteSigned',
            '-File', "`"$NwRepoRoot\app\Start-NativeApp.ps1`"", '-Window', 'None', '-DataDir', "`"$($srv.DataDir)`"")
        $p.WaitForExit(30000) | Should -BeTrue
        $p.ExitCode | Should -Be 3
    }

    It 'stops when the UI asks to quit' {
        $s = Start-NwTTestServer
        try {
            (Invoke-NwTApi $s '/api/quit' -Method POST).Status | Should -Be 200
            $s.Process.WaitForExit(20000) | Should -BeTrue
        } finally { Stop-NwTTestServer $s }
    }
}
