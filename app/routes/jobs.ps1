# Actions and jobs (core\Jobs.ps1).

Register-NwRoute GET '^/api/actions$' {
    param($Http)
    $list = @(Get-NwAction | ForEach-Object {
        @{ name = $_.Name; label = $_.Label; description = $_.Description; confirm = $_.Confirm; parameters = @($_.Parameters) } })
    Send-NwJson $Http 200 @{ actions = $list }
}

Register-NwRoute GET '^/api/jobs$' {
    param($Http)
    Send-NwJson $Http 200 @{ jobs = @($NwState.Jobs.Values | Sort-Object { $_.started } | ForEach-Object { Get-NwJobView $_ }) }
}

# 202: the job runs in its own runspace; follow it on the event stream.
Register-NwRoute POST '^/api/jobs$' {
    param($Http)
    $body = Read-NwJsonBody $Http
    try { $rec = New-NwJob -ActionName ([string]$body.action) -Arguments $body.arguments }
    catch [ArgumentException] { return Send-NwJson $Http 400 @{ error = $_.Exception.Message } }
    Send-NwJson $Http 202 (Get-NwJobView $rec)
}

Register-NwRoute POST '^/api/jobs/(\w+)/(approve|deny|cancel)$' {
    param($Http)
    $r = Set-NwJobDecision -Id $Http.Match[1] -Action $Http.Match[2]
    Send-NwJson $Http $r.Status $r.Body
}
