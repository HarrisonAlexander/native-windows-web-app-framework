BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:srv = Start-NwTTestServer
}
AfterAll { Stop-NwTTestServer $script:srv }

Describe 'Actions and jobs' {
    It 'lists the registered actions with their parameters' {
        $a = (Invoke-NwTApi $srv '/api/actions').Json.actions
        $a.name | Should -Contain 'count'
        ($a | Where-Object name -eq 'count').parameters[0].name | Should -Be 'to'
        ($a | Where-Object name -eq 'clean-scratch').confirm | Should -BeTrue
    }

    It 'runs a job in the background and streams its output line by line' {
        $id = Start-NwTJob $srv count @{ to = 3 }
        $ev = Wait-NwTJobEvent $srv $id 'job_done'
        $ev[0].type | Should -Be 'job_started'
        @($ev | Where-Object type -eq 'job_output').data.line | Should -Be @('line 1 of 3', 'line 2 of 3', 'line 3 of 3')
        $ev[-1].data.status | Should -Be 'ok'
        $ev[-1].data.exit_code | Should -Be 0
    }

    It 'reports a failing process with its exit code and stderr' {
        $id = Start-NwTJob $srv fail
        $ev = Wait-NwTJobEvent $srv $id 'job_done'
        @($ev | Where-Object type -eq 'job_output').data.line | Should -Contain 'something went wrong'
        $ev[-1].data.status | Should -Be 'failed'
        $ev[-1].data.exit_code | Should -Be 7
    }

    It 'refuses an unknown action or a bad argument with 400' {
        (Invoke-NwTApi $srv '/api/jobs' -Method POST -Body @{ action = 'nope' }).Status | Should -Be 400
        (Invoke-NwTApi $srv '/api/jobs' -Method POST -Body @{ action = 'count'; arguments = @{ to = 'many' } }).Status | Should -Be 400
        (Invoke-NwTApi $srv '/api/jobs' -Method POST -Body @{ action = 'count'; arguments = @{ to = 5000 } }).Status | Should -Be 400
    }

    It 'cancels a running job and kills its process' {
        $id = Start-NwTJob $srv count @{ to = 100 }
        [void](Wait-NwTJobEvent $srv $id 'job_output')
        (Invoke-NwTApi $srv "/api/jobs/$id/cancel" -Method POST).Status | Should -Be 200
        $ev = Wait-NwTJobEvent $srv $id 'job_done' -TimeoutSec 30
        $ev[-1].data.status | Should -Be 'cancelled'
        @($ev | Where-Object type -eq 'job_output').Count | Should -BeLessThan 20
        (Invoke-NwTApi $srv "/api/jobs/$id/cancel" -Method POST).Status | Should -Be 409
    }

    It 'waits for Approve before running a -Confirm action' {
        New-Item -ItemType File -Force (Join-Path $srv.DataDir 't\tmp\junk.txt') | Out-Null
        $id = Start-NwTJob $srv clean-scratch
        [void](Wait-NwTJobEvent $srv $id 'job_confirm')
        Test-Path (Join-Path $srv.DataDir 't\tmp\junk.txt') | Should -BeTrue
        (Invoke-NwTApi $srv "/api/jobs/$id/approve" -Method POST).Status | Should -Be 200
        $ev = Wait-NwTJobEvent $srv $id 'job_done'
        ($ev | Where-Object type -eq 'job_decided').data.decision | Should -Be 'approved'
        $ev[-1].data.status | Should -Be 'ok'
        Test-Path (Join-Path $srv.DataDir 't\tmp\junk.txt') | Should -BeFalse
    }

    It 'never runs a denied job' {
        $id = Start-NwTJob $srv clean-scratch
        [void](Wait-NwTJobEvent $srv $id 'job_confirm')
        (Invoke-NwTApi $srv "/api/jobs/$id/deny" -Method POST).Status | Should -Be 200
        $ev = Wait-NwTJobEvent $srv $id 'job_done'
        $ev[-1].data.status | Should -Be 'denied'
        @($ev | Where-Object type -eq 'job_output').Count | Should -Be 0
        (Invoke-NwTApi $srv "/api/jobs/$id/approve" -Method POST).Status | Should -Be 409
    }

    It 'asks before every action when jobs.confirm_all is on' {
        (Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ jobs = @{ confirm_all = $true } }).Status | Should -Be 200
        try {
            $id = Start-NwTJob $srv count @{ to = 1 }
            [void](Wait-NwTJobEvent $srv $id 'job_confirm')
            (Invoke-NwTApi $srv "/api/jobs/$id/deny" -Method POST).Status | Should -Be 200
        } finally { [void](Invoke-NwTApi $srv '/api/settings' -Method POST -Body @{ jobs = @{ confirm_all = $false } }) }
    }

    It 'lists jobs with their final status' {
        $jobs = (Invoke-NwTApi $srv '/api/jobs').Json.jobs
        $jobs.status | Should -Contain 'ok'
        $jobs.status | Should -Contain 'cancelled'
        $jobs.status | Should -Contain 'denied'
    }

    It 'replays the event log to a reconnecting client from Last-Event-ID' {
        $all = Read-NwTEvents $srv -IdleSec 2
        $all.Count | Should -BeGreaterThan 5
        $after = Read-NwTEvents $srv -After ($all.Count - 2) -IdleSec 2
        $after.Count | Should -Be 1
        $after[0].id | Should -Be ($all.Count - 1)
    }
}
