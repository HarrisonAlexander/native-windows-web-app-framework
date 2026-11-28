#requires -Version 5.1
<#
.SYNOPSIS
Creates a new app from the Native Windows Web App Framework: copies it, renames NativeApp / Nw to your app name and
function prefix everywhere (code, file names, cookie, header, localStorage keys), and draws a new icon.

.PARAMETER Name
The app's name, PascalCase, no spaces (e.g. Knucklehead, DiskDoctor). Used for the launcher, entry script, window
title, log and lock files.
.PARAMETER Prefix
Function/state prefix, a capital then 1-3 lowercase letters (e.g. Kh, Dd). Register-NwRoute becomes Register-<Prefix>Route,
$NwState becomes $<Prefix>State, the X-NW-Token header X-<PREFIX>-Token, the JS global `nw` becomes `<prefix>`.
.PARAMETER Destination
The new app's folder (must not exist or be empty). Default: <Projects>\<Name> next to the _Templates folder.
.PARAMETER IconText / IconColor
Letter(s) and background colour for the generated icon. Default: the first letter of -Name, #5aa9ff.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File New-NativeApp.ps1 -Name DiskDoctor -Prefix Dd
#>
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Z][A-Za-z0-9]{2,39}$')][string]$Name,
    [Parameter(Mandatory)][ValidatePattern('^[A-Z][a-z]{1,3}$')][string]$Prefix,
    [string]$Destination,
    [string]$IconText,
    [string]$IconColor = '#5aa9ff'
)
$ErrorActionPreference = 'Stop'
$template = $PSScriptRoot
if ($Prefix -ceq 'Nw') { throw 'Pick a prefix of your own (Nw is the template''s).' }
if (-not $Destination) { $Destination = Join-Path (Split-Path (Split-Path $template -Parent) -Parent) $Name }
$Destination = [IO.Path]::GetFullPath($Destination)
if ((Test-Path -LiteralPath $Destination) -and @(Get-ChildItem -LiteralPath $Destination -Force).Count) { throw "'$Destination' exists and is not empty." }
if (-not $IconText) { $IconText = $Name.Substring(0, 1) }

# 1. Copy (no runtime data, builds, git or this script).
New-Item -ItemType Directory -Force $Destination | Out-Null
$skip = '^(data|dist|\.git|\.claude)(\\|$)'
foreach ($item in Get-ChildItem -LiteralPath $template -Recurse -Force) {
    $rel = $item.FullName.Substring($template.Length).TrimStart('\')
    if ($rel -match $skip -or $rel -eq 'New-NativeApp.ps1') { continue }
    $target = Join-Path $Destination $rel
    if ($item.PSIsContainer) { New-Item -ItemType Directory -Force $target | Out-Null } else { Copy-Item -LiteralPath $item.FullName -Destination $target }
}

# 2. Rename tokens inside text files. Case-sensitive, most specific first.
$lower = $Prefix.ToLower(); $upper = $Prefix.ToUpper()
$rules = @(
    @('NativeApp', $Name),
    @('nativeapp', $Name.ToLower()),
    @('\bNw(?=[A-Z.])', $Prefix),   # NwState, Register-NwRoute, Show-NwWindow, [Nw.WindowNative]
    @('\bNW\b', $upper),            # X-NW-Token
    @('\bnw\b', $lower)             # JS global nw, 'nw.theme', cookie "nw<port>"
)
$textExt = '.ps1', '.psm1', '.cmd', '.js', '.css', '.html', '.md', '.txt', '.json', '.gitignore', '.gitattributes'
foreach ($f in Get-ChildItem -LiteralPath $Destination -Recurse -File -Force) {
    if ($textExt -notcontains $f.Extension.ToLower() -or $f.FullName -like '*\window\lib\*') { continue }
    $text = [IO.File]::ReadAllText($f.FullName)
    $new = $text
    foreach ($r in $rules) { $new = [regex]::Replace($new, $r[0], $r[1]) }
    if ($new -cne $text) { [IO.File]::WriteAllText($f.FullName, $new, [Text.UTF8Encoding]::new($false)) }
}

# 3. Rename files (deepest first so parent paths stay valid).
foreach ($f in Get-ChildItem -LiteralPath $Destination -Recurse -File -Force | Sort-Object { $_.FullName.Length } -Descending) {
    $n = $f.Name -creplace 'NativeApp', $Name -creplace '^(\w+-)Nw', "`$1$Prefix"
    if ($n -cne $f.Name) { Rename-Item -LiteralPath $f.FullName -NewName $n }
}

# 4. Icon.
& (Join-Path $Destination 'build\New-AppIcon.ps1') -Text $IconText -Color $IconColor -OutFile (Join-Path $Destination 'app\ui\icon.ico') | Out-Null

Write-Output "Created $Name at $Destination"
Write-Output "  Run:   $Destination\$Name.cmd"
Write-Output "  Test:  powershell -NoProfile -ExecutionPolicy Bypass -File `"$Destination\tests\Run-Tests.ps1`""
