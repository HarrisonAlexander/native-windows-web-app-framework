# Plain (non-secret) settings: data\settings.json. Secrets belong in core\Secrets.ps1, never here.
#
# Every setting is declared with a default; only declared settings can be saved, and a saved value must have the
# default's type (bool, number >= 0, string; -Allowed restricts a string to a list). Read with
#   Get-NwSetting jobs confirm_all
# Declare new settings below, or from any routes\ / actions\ file (they load after core\).
# The Settings dialog (ui\settings.js) renders every declared setting automatically.

$script:NwSettingDefaults = [ordered]@{}
$script:NwSettingAllowed = @{}

function Register-NwSetting {
    param([Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Default, [string[]]$Allowed)
    if (-not $script:NwSettingDefaults.Contains($Section)) { $script:NwSettingDefaults[$Section] = [ordered]@{} }
    $script:NwSettingDefaults[$Section][$Name] = $Default
    if ($Allowed) { $script:NwSettingAllowed["$Section.$Name"] = $Allowed } else { $script:NwSettingAllowed.Remove("$Section.$Name") }
}

# --- Declared settings -------------------------------------------------------------------------------------------
Register-NwSetting -Section jobs -Name confirm_all -Default $false     # every action asks Approve/Deny first
Register-NwSetting -Section jobs -Name keep_last -Default 50           # finished job records kept in memory
Register-NwSetting -Section ui -Name density -Default 'comfortable' -Allowed 'comfortable', 'compact'
# -------------------------------------------------------------------------------------------------------------------

function Get-NwSettingsPath { Join-Path $NwState.DataDir 'settings.json' }

function Read-NwSettingsFile {
    $path = Get-NwSettingsPath
    if (-not [IO.File]::Exists($path)) { return $null }
    try { [IO.File]::ReadAllText($path) | ConvertFrom-Json } catch { Write-NwLog "settings.json unreadable, using defaults: $_"; $null }
}

function Get-NwSettings {
    <# All declared settings as nested ordered hashtables: saved value where valid, else the default. #>
    $saved = Read-NwSettingsFile
    $out = [ordered]@{}
    foreach ($section in $script:NwSettingDefaults.get_Keys()) {
        $out[$section] = [ordered]@{}
        foreach ($name in $script:NwSettingDefaults[$section].get_Keys()) {
            $default = $script:NwSettingDefaults[$section][$name]
            $value = $default
            if ($saved -and $saved.$section -and ($saved.$section.PSObject.Properties.Name -contains $name)) {
                $c = ConvertTo-NwSettingValue $saved.$section.$name $default $script:NwSettingAllowed["$section.$name"]
                if ($c.Ok) { $value = $c.Value }
            }
            $out[$section][$name] = $value
        }
    }
    , $out   # OrderedDictionary would otherwise be enumerated
}

function Get-NwSetting([Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Name) {
    (Get-NwSettings)[$Section][$Name]
}

function Get-NwSettingsSchema {
    <# What the Settings dialog needs to draw a field per setting: type, default, allowed values. #>
    $out = [ordered]@{}
    foreach ($section in $script:NwSettingDefaults.get_Keys()) {
        $out[$section] = [ordered]@{}
        foreach ($name in $script:NwSettingDefaults[$section].get_Keys()) {
            $d = $script:NwSettingDefaults[$section][$name]
            $type = if ($d -is [bool]) { 'bool' } elseif ($d -is [string]) { 'string' } else { 'number' }
            $out[$section][$name] = @{ type = $type; default = $d; allowed = $script:NwSettingAllowed["$section.$name"] }
        }
    }
    , $out
}

function ConvertTo-NwSettingValue($Value, $Default, [string[]]$Allowed) {
    if ($Allowed -and $Value -is [string]) {
        $hit = @($Allowed | Where-Object { $_ -eq $Value })   # -eq on strings is case-insensitive
        if ($hit.Count) { return @{ Ok = $true; Value = $hit[0] } }
        return @{ Ok = $false }
    }
    if ($Default -is [bool]) { if ($Value -is [bool]) { return @{ Ok = $true; Value = $Value } }; return @{ Ok = $false } }
    if ($Default -is [double] -or $Default -is [int]) {
        if (($Value -is [double] -or $Value -is [int] -or $Value -is [long] -or $Value -is [decimal]) -and [double]$Value -ge 0) { return @{ Ok = $true; Value = [double]$Value } }
        return @{ Ok = $false }
    }
    if ($Default -is [string]) { if ($Value -is [string]) { return @{ Ok = $true; Value = $Value } }; return @{ Ok = $false } }
    @{ Ok = $false }
}

function Set-NwSettings {
    <# Merges -Changes (section -> name -> value; hashtable or parsed JSON) into settings.json.
       Throws [ArgumentException] on an unknown setting or a wrong type; nothing is written then. #>
    param([Parameter(Mandatory)]$Changes)
    [Threading.Monitor]::Enter($NwState.Lock)
    try {
        $current = Get-NwSettings
        foreach ($section in (Get-NwPropertyNames $Changes)) {
            if (-not $script:NwSettingDefaults.Contains($section)) { throw [ArgumentException]"unknown settings section '$section'" }
            $sub = Get-NwPropertyValue $Changes $section
            foreach ($name in (Get-NwPropertyNames $sub)) {
                if (-not $script:NwSettingDefaults[$section].Contains($name)) { throw [ArgumentException]"unknown setting '$section.$name'" }
                $c = ConvertTo-NwSettingValue (Get-NwPropertyValue $sub $name) $script:NwSettingDefaults[$section][$name] $script:NwSettingAllowed["$section.$name"]
                if (-not $c.Ok) { throw [ArgumentException]"invalid value for '$section.$name'" }
                $current[$section][$name] = $c.Value
            }
        }
        Write-NwFileAtomic (Get-NwSettingsPath) (ConvertTo-Json -InputObject $current -Depth 5)
        $current
    } finally { [Threading.Monitor]::Exit($NwState.Lock) }
}

function Get-NwPropertyNames($Obj) {
    if ($Obj -is [Collections.IDictionary]) { return @($Obj.get_Keys()) }
    if ($Obj -is [pscustomobject]) { return @($Obj.PSObject.Properties.Name) }
    throw [ArgumentException]'settings must be an object'
}
function Get-NwPropertyValue($Obj, [string]$Name) { if ($Obj -is [Collections.IDictionary]) { $Obj[$Name] } else { $Obj.$Name } }
