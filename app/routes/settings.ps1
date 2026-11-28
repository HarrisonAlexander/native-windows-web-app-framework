# Plain settings (core\Settings.ps1): GET all with defaults filled in (+ schema for the dialog); POST a partial
# { section: { name: value } }. Emits settings_changed so every open view can react.

Register-NwRoute GET '^/api/settings$' {
    param($Http)
    Send-NwJson $Http 200 @{ values = (Get-NwSettings); schema = (Get-NwSettingsSchema) }
}

Register-NwRoute POST '^/api/settings$' {
    param($Http)
    $body = Read-NwJsonBody $Http
    try { $values = Set-NwSettings -Changes $body }
    catch [ArgumentException] { return Send-NwJson $Http 400 @{ error = $_.Exception.Message } }
    Add-NwEvent 'settings_changed' @{ values = $values }
    Send-NwJson $Http 200 @{ values = $values; schema = (Get-NwSettingsSchema) }
}
