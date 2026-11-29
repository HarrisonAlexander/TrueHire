<#
Secrets.ps1 - API keys for the AI Engines (Anthropic, OpenAI, OpenRouter).

Keys live in ai-keys.json in the user data folder, apart from the data JSON
files (jobs/kits/candidates/settings) and never inside them. Each value is
encrypted with Windows DPAPI for the CURRENT Windows user, so only this user
on this PC can decrypt it; no passphrase. A copied data folder does not carry
usable keys to another user or machine (they read as $null).

Plaintext only ever leaves this file through Get-AiKey, which the AI layer
calls on the UI thread just before starting a turn. The UI shows
Get-AiKeyMasked. Never log a key or write it to any other file.
#>

Add-Type -AssemblyName System.Security

# App-specific DPAPI entropy. Changing it orphans every saved key.
function _AiKeyEntropy { [Text.Encoding]::UTF8.GetBytes('TrueHire.ai-keys.v1') }

function Get-AiKeysPath {
    $dir = if ($Script:UserDataDir) { $Script:UserDataDir } elseif ($env:TRUEHIRE_DATA_ROOT) { $env:TRUEHIRE_DATA_ROOT } else { Join-Path $env:APPDATA 'TrueHire' }
    Join-Path $dir 'ai-keys.json'
}

function _ReadAiKeyFile {
    # name -> base64 DPAPI blob. A missing or unreadable file is "no keys".
    $map = @{}
    $path = Get-AiKeysPath
    if (-not [IO.File]::Exists($path)) { return $map }
    try {
        $obj = [IO.File]::ReadAllText($path) | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) { $map[$p.Name] = [string]$p.Value }
    } catch {
        if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
            Write-TrueHireLog -Level WARN -Source 'Secrets' -Message ('ai-keys.json unreadable; treating as no keys: ' + $_.Exception.Message)
        }
    }
    $map
}

function _WriteAiKeyFile {
    param([hashtable]$Map)
    $path = Get-AiKeysPath
    $dir = Split-Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $o = [ordered]@{}
    foreach ($k in ($Map.Keys | Sort-Object)) { $o[$k] = $Map[$k] }
    $json = ConvertTo-Json -InputObject ([pscustomobject]$o)
    # Atomic: write a temp file, then swap it in.
    $tmp = $path + '.tmp'
    [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
}

function Get-AiKey {
    <# The plaintext key for a provider Engine, or $null when unset or not decryptable by this user. #>
    param([Parameter(Mandatory)][string]$Provider)
    $blob = (_ReadAiKeyFile)[$Provider]
    if (-not $blob) { return $null }
    try {
        $bytes = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($blob), (_AiKeyEntropy), 'CurrentUser')
        [Text.Encoding]::UTF8.GetString($bytes)
    } catch {
        if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
            Write-TrueHireLog -Level WARN -Source 'Secrets' -Message "API key for '$Provider' could not be decrypted (saved by another Windows user or PC?)"
        }
        $null
    }
}

function Set-AiKey {
    param([Parameter(Mandatory)][string]$Provider, [Parameter(Mandatory)][string]$Key)
    $Key = $Key.Trim()
    if (-not $Key) { throw [ArgumentException]'The API key is empty.' }
    $bytes = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Key), (_AiKeyEntropy), 'CurrentUser')
    $map = _ReadAiKeyFile
    $map[$Provider] = [Convert]::ToBase64String($bytes)
    _WriteAiKeyFile $map
}

function Remove-AiKey {
    param([Parameter(Mandatory)][string]$Provider)
    $map = _ReadAiKeyFile
    if (-not $map.ContainsKey($Provider)) { return }
    $map.Remove($Provider)
    _WriteAiKeyFile $map
}

function Get-AiKeyMasked {
    <# Safe to show: eight bullet dots then the last 4 characters only. $null when no key. #>
    param([Parameter(Mandatory)][string]$Provider)
    $plain = Get-AiKey $Provider
    if (-not $plain) { return $null }
    $dots = [string]([char]0x2022) * 8
    if ($plain.Length -le 8) { return $dots }
    $dots + $plain.Substring($plain.Length - 4)
}
