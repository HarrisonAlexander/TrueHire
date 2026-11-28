# Plain settings (core\Settings.ps1): GET all with defaults filled in (+ schema for the dialog); POST a partial
# { section: { name: value } }. Emits settings_changed so every open view can react.

Register-ThRoute GET '^/api/settings$' {
    param($Http)
    Send-ThJson $Http 200 @{ values = (Get-ThSettings); schema = (Get-ThSettingsSchema) }
}

Register-ThRoute POST '^/api/settings$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    try { $values = Set-ThSettings -Changes $body }
    catch [ArgumentException] { return Send-ThJson $Http 400 @{ error = $_.Exception.Message } }
    Add-ThEvent 'settings_changed' @{ values = $values }
    Send-ThJson $Http 200 @{ values = $values; schema = (Get-ThSettingsSchema) }
}
