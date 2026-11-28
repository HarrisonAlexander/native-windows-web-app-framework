# Runs the Pester 5 suite under Windows PowerShell 5.1:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1 [-Path tests\Server.Tests.ps1]
param([string]$Path = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
# Pester 5 is often installed only for PowerShell 7 (Documents\PowerShell\Modules), which 5.1 does not search.
if (-not (Get-Module -ListAvailable Pester | Where-Object { $_.Version -ge [version]'5.0' })) {
    $ps7Modules = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell\Modules'
    if (Test-Path (Join-Path $ps7Modules 'Pester')) { $env:PSModulePath = "$ps7Modules;$env:PSModulePath" }
}
Import-Module Pester -MinimumVersion 5.0
$config = New-PesterConfiguration
$config.Run.Path = $Path
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $config
