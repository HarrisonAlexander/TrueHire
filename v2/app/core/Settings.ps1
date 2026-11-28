# Plain (non-secret) settings: data\settings.json. Secrets belong in core\Secrets.ps1, never here.
#
# Every setting is declared with a default; only declared settings can be saved, and a saved value must have the
# default's type (bool, number >= 0, string; -Allowed restricts a string to a list). Read with
#   Get-ThSetting jobs confirm_all
# Declare new settings below, or from any routes\ / actions\ file (they load after core\).
# The Settings dialog (ui\settings.js) renders every declared setting automatically.

$script:ThSettingDefaults = [ordered]@{}
$script:ThSettingAllowed = @{}

function Register-ThSetting {
    param([Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Default, [string[]]$Allowed)
    if (-not $script:ThSettingDefaults.Contains($Section)) { $script:ThSettingDefaults[$Section] = [ordered]@{} }
    $script:ThSettingDefaults[$Section][$Name] = $Default
    if ($Allowed) { $script:ThSettingAllowed["$Section.$Name"] = $Allowed } else { $script:ThSettingAllowed.Remove("$Section.$Name") }
}

# --- Declared settings -------------------------------------------------------------------------------------------
Register-ThSetting -Section jobs -Name confirm_all -Default $false     # every action asks Approve/Deny first
Register-ThSetting -Section jobs -Name keep_last -Default 50           # finished job records kept in memory
Register-ThSetting -Section ui -Name density -Default 'comfortable' -Allowed 'comfortable', 'compact'
# -------------------------------------------------------------------------------------------------------------------

function Get-ThSettingsPath { Join-Path $ThState.DataDir 'settings.json' }

function Read-ThSettingsFile {
    $path = Get-ThSettingsPath
    if (-not [IO.File]::Exists($path)) { return $null }
    try { [IO.File]::ReadAllText($path) | ConvertFrom-Json } catch { Write-ThLog "settings.json unreadable, using defaults: $_"; $null }
}

function Get-ThSettings {
    <# All declared settings as nested ordered hashtables: saved value where valid, else the default. #>
    $saved = Read-ThSettingsFile
    $out = [ordered]@{}
    foreach ($section in $script:ThSettingDefaults.get_Keys()) {
        $out[$section] = [ordered]@{}
        foreach ($name in $script:ThSettingDefaults[$section].get_Keys()) {
            $default = $script:ThSettingDefaults[$section][$name]
            $value = $default
            if ($saved -and $saved.$section -and ($saved.$section.PSObject.Properties.Name -contains $name)) {
                $c = ConvertTo-ThSettingValue $saved.$section.$name $default $script:ThSettingAllowed["$section.$name"]
                if ($c.Ok) { $value = $c.Value }
            }
            $out[$section][$name] = $value
        }
    }
    , $out   # OrderedDictionary would otherwise be enumerated
}

function Get-ThSetting([Parameter(Mandatory)][string]$Section, [Parameter(Mandatory)][string]$Name) {
    (Get-ThSettings)[$Section][$Name]
}

function Get-ThSettingsSchema {
    <# What the Settings dialog needs to draw a field per setting: type, default, allowed values. #>
    $out = [ordered]@{}
    foreach ($section in $script:ThSettingDefaults.get_Keys()) {
        $out[$section] = [ordered]@{}
        foreach ($name in $script:ThSettingDefaults[$section].get_Keys()) {
            $d = $script:ThSettingDefaults[$section][$name]
            $type = if ($d -is [bool]) { 'bool' } elseif ($d -is [string]) { 'string' } else { 'number' }
            $out[$section][$name] = @{ type = $type; default = $d; allowed = $script:ThSettingAllowed["$section.$name"] }
        }
    }
    , $out
}

function ConvertTo-ThSettingValue($Value, $Default, [string[]]$Allowed) {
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

function Set-ThSettings {
    <# Merges -Changes (section -> name -> value; hashtable or parsed JSON) into settings.json.
       Throws [ArgumentException] on an unknown setting or a wrong type; nothing is written then. #>
    param([Parameter(Mandatory)]$Changes)
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $current = Get-ThSettings
        foreach ($section in (Get-ThPropertyNames $Changes)) {
            if (-not $script:ThSettingDefaults.Contains($section)) { throw [ArgumentException]"unknown settings section '$section'" }
            $sub = Get-ThPropertyValue $Changes $section
            foreach ($name in (Get-ThPropertyNames $sub)) {
                if (-not $script:ThSettingDefaults[$section].Contains($name)) { throw [ArgumentException]"unknown setting '$section.$name'" }
                $c = ConvertTo-ThSettingValue (Get-ThPropertyValue $sub $name) $script:ThSettingDefaults[$section][$name] $script:ThSettingAllowed["$section.$name"]
                if (-not $c.Ok) { throw [ArgumentException]"invalid value for '$section.$name'" }
                $current[$section][$name] = $c.Value
            }
        }
        Write-ThFileAtomic (Get-ThSettingsPath) (ConvertTo-Json -InputObject $current -Depth 5)
        $current
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
}

function Get-ThPropertyNames($Obj) {
    if ($Obj -is [Collections.IDictionary]) { return @($Obj.get_Keys()) }
    if ($Obj -is [pscustomobject]) { return @($Obj.PSObject.Properties.Name) }
    throw [ArgumentException]'settings must be an object'
}
function Get-ThPropertyValue($Obj, [string]$Name) { if ($Obj -is [Collections.IDictionary]) { $Obj[$Name] } else { $Obj.$Name } }
