# Secrets (core\Secrets.ps1): names and masked values only - plaintext never leaves the server.

Register-NwRoute GET '^/api/secrets$' { param($Http) Send-NwJson $Http 200 @{ secrets = @(Get-NwSecretList) } }

Register-NwRoute POST '^/api/secrets/([A-Za-z0-9_.-]{1,64})/delete$' {
    param($Http)
    if (-not (Remove-NwSecret $Http.Match[1])) { return Send-NwJson $Http 404 @{ error = 'no such secret' } }
    Send-NwJson $Http 200 @{ secrets = @(Get-NwSecretList) }
}

Register-NwRoute POST '^/api/secrets/([A-Za-z0-9_.-]{1,64})$' {
    param($Http)
    $body = Read-NwJsonBody $Http
    if (-not ($body.value -is [string]) -or -not $body.value) { return Send-NwJson $Http 400 @{ error = 'value must be a non-empty string' } }
    Set-NwSecret $Http.Match[1] $body.value
    Send-NwJson $Http 200 @{ secrets = @(Get-NwSecretList) }
}
