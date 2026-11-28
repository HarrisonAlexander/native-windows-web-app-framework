# Secrets (API keys, tokens): data\secrets.json, each value encrypted with Windows DPAPI for the current user.
# Only this Windows user on this machine can decrypt them, so no passphrase is needed - but a copied app folder does not
# carry its secrets to another user or PC. For a portable, passphrase-protected vault (PBKDF2 KEK + AES-CBC/HMAC, a data
# key for encrypting files at rest) see Knucklehead's app\core\Vault.ps1 and SessionStore.ps1.
#
# Code reads plaintext with Get-NwSecret <name>. Plaintext never goes to the UI: the API returns masked values only.

Add-Type -AssemblyName System.Security
$script:NwSecretEntropy = [Text.Encoding]::UTF8.GetBytes('NativeApp.secrets.v1')   # app-specific; changing it orphans saved secrets

function Get-NwSecretsPath { Join-Path $NwState.DataDir 'secrets.json' }

function Read-NwSecretsFile {
    $path = Get-NwSecretsPath
    $map = [ordered]@{}
    if ([IO.File]::Exists($path)) {
        try { $obj = [IO.File]::ReadAllText($path) | ConvertFrom-Json; foreach ($p in $obj.PSObject.Properties) { $map[$p.Name] = [string]$p.Value } }
        catch { Write-NwLog "secrets.json unreadable: $_" }
    }
    $map
}

function Test-NwSecretName([string]$Name) { $Name -match '^[A-Za-z0-9_.-]{1,64}$' }

function Get-NwSecret([Parameter(Mandatory)][string]$Name) {
    <# The plaintext secret, or $null if unset or not decryptable by this user. #>
    $blob = (Read-NwSecretsFile)[$Name]
    if (-not $blob) { return $null }
    try {
        $bytes = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($blob), $script:NwSecretEntropy, 'CurrentUser')
        [Text.Encoding]::UTF8.GetString($bytes)
    } catch { Write-NwLog "secret '$Name' could not be decrypted (another user or PC?)"; $null }
}

function Set-NwSecret([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Value) {
    if (-not (Test-NwSecretName $Name)) { throw [ArgumentException]"invalid secret name '$Name'" }
    $bytes = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Value), $script:NwSecretEntropy, 'CurrentUser')
    [Threading.Monitor]::Enter($NwState.Lock)
    try {
        $map = Read-NwSecretsFile
        $map[$Name] = [Convert]::ToBase64String($bytes)
        Write-NwFileAtomic (Get-NwSecretsPath) (ConvertTo-Json -InputObject $map)
    } finally { [Threading.Monitor]::Exit($NwState.Lock) }
}

function Remove-NwSecret([Parameter(Mandatory)][string]$Name) {
    [Threading.Monitor]::Enter($NwState.Lock)
    try {
        $map = Read-NwSecretsFile
        if (-not $map.Contains($Name)) { return $false }
        $map.Remove($Name)
        Write-NwFileAtomic (Get-NwSecretsPath) (ConvertTo-Json -InputObject $map)
        $true
    } finally { [Threading.Monitor]::Exit($NwState.Lock) }
}

function Get-NwSecretList {
    <# [{ name, masked }] - safe to send to the UI. #>
    $map = Read-NwSecretsFile
    @(foreach ($name in $map.get_Keys()) {
        $plain = Get-NwSecret $name
        $masked = if ($null -eq $plain) { '(unreadable)' } elseif ($plain.Length -le 8) { '********' } else { $plain.Substring(0, 3) + '...' + $plain.Substring($plain.Length - 4) }
        @{ name = $name; masked = $masked }
    })
}
