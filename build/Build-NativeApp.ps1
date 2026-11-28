#requires -Version 5.1
<#
.SYNOPSIS
Assembles the portable NativeApp folder (and optionally a zip): the launcher, app\ and an empty data\.
Copy the folder anywhere (USB stick, share, Downloads) and double-click NativeApp.cmd - nothing to install.

.PARAMETER OutDir
Where to build. Default: <repo>\dist\NativeApp. An earlier build there is replaced; any other non-empty folder is refused.
.PARAMETER Zip
Also write <OutDir>.zip (or -ZipPath) with a top NativeApp\ folder.
#>
param(
    [string]$OutDir,
    [switch]$Zip,
    [string]$ZipPath
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
if (-not $OutDir) { $OutDir = Join-Path $repo 'dist\NativeApp' }
$OutDir = [IO.Path]::GetFullPath($OutDir)

if (Test-Path -LiteralPath $OutDir) {
    if (@(Get-ChildItem -LiteralPath $OutDir -Force).Count -and -not (Test-Path -LiteralPath (Join-Path $OutDir 'NativeApp.cmd'))) {
        throw "'$OutDir' is not empty and is not an earlier NativeApp build - refusing to replace it."
    }
    Remove-Item -LiteralPath $OutDir -Recurse -Force
}
New-Item -ItemType Directory -Force $OutDir | Out-Null

Copy-Item -LiteralPath (Join-Path $repo 'NativeApp.cmd') -Destination $OutDir
Copy-Item -LiteralPath (Join-Path $repo 'app') -Destination (Join-Path $OutDir 'app') -Recurse
New-Item -ItemType Directory -Force (Join-Path $OutDir 'data') | Out-Null   # runtime area: settings, secrets, log
Write-Output "Built $OutDir"

if ($Zip -or $ZipPath) {
    if (-not $ZipPath) { $ZipPath = "$OutDir.zip" }
    $ZipPath = [IO.Path]::GetFullPath($ZipPath)
    if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
    # ZipFile (not Compress-Archive) keeps the empty data\ folder; the folder name is the top entry.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($OutDir, $ZipPath, [IO.Compression.CompressionLevel]::Optimal, $true)
    Write-Output "Zipped $ZipPath"
}
