# NativeApp core module. Imported into the main runspace, every request-pool runspace and every background runspace.
# Load order: core\*.ps1 (registries + helpers) first, then the extension folders, which register themselves:
#   routes\*.ps1   Register-NwRoute    (HTTP API)
#   actions\*.ps1  Register-NwAction   (jobs the UI can run, core\Jobs.ps1)
# Shared state lives in $global:NwState (a synchronized hashtable created by Start-NativeApp.ps1). Keep only data in it:
# scriptblocks are bound to the runspace that created them, so registries are rebuilt per runspace by this loader.
$script:NwAppRoot = Split-Path $PSScriptRoot -Parent

foreach ($f in Get-ChildItem (Join-Path $PSScriptRoot '*.ps1') | Sort-Object Name) { . $f.FullName }
foreach ($dir in 'routes', 'actions') {
    foreach ($f in Get-ChildItem (Join-Path $script:NwAppRoot "$dir\*.ps1") -ErrorAction SilentlyContinue | Sort-Object Name) { . $f.FullName }
}

Export-ModuleMember -Function *
