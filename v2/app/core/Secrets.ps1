# Secrets (API keys, tokens): data\secrets.json, each value encrypted with Windows DPAPI for the current user.
# Only this Windows user on this machine can decrypt them, so no passphrase is needed - but a copied app folder does not
# carry its secrets to another user or PC. For a portable, passphrase-protected vault (PBKDF2 KEK + AES-CBC/HMAC, a data
# key for encrypting files at rest) see Knucklehead's app\core\Vault.ps1 and SessionStore.ps1.
#
# Code reads plaintext with Get-ThSecret <name>. Plaintext never goes to the UI: the API returns masked values only.

Add-Type -AssemblyName System.Security
$script:ThSecretEntropy = [Text.Encoding]::UTF8.GetBytes('TrueHire.secrets.v1')   # app-specific; changing it orphans saved secrets

function Get-ThSecretsPath { Join-Path $ThState.DataDir 'secrets.json' }

function Read-ThSecretsFile {
    $path = Get-ThSecretsPath
    $map = [ordered]@{}
    if ([IO.File]::Exists($path)) {
        try { $obj = [IO.File]::ReadAllText($path) | ConvertFrom-Json; foreach ($p in $obj.PSObject.Properties) { $map[$p.Name] = [string]$p.Value } }
        catch { Write-ThLog "secrets.json unreadable: $_" }
    }
    $map
}

function Test-ThSecretName([string]$Name) { $Name -match '^[A-Za-z0-9_.-]{1,64}$' }

function Get-ThSecret([Parameter(Mandatory)][string]$Name) {
    <# The plaintext secret, or $null if unset or not decryptable by this user. #>
    $blob = (Read-ThSecretsFile)[$Name]
    if (-not $blob) { return $null }
    try {
        $bytes = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($blob), $script:ThSecretEntropy, 'CurrentUser')
        [Text.Encoding]::UTF8.GetString($bytes)
    } catch { Write-ThLog "secret '$Name' could not be decrypted (another user or PC?)"; $null }
}

function Set-ThSecret([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Value) {
    if (-not (Test-ThSecretName $Name)) { throw [ArgumentException]"invalid secret name '$Name'" }
    $bytes = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($Value), $script:ThSecretEntropy, 'CurrentUser')
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $map = Read-ThSecretsFile
        $map[$Name] = [Convert]::ToBase64String($bytes)
        Write-ThFileAtomic (Get-ThSecretsPath) (ConvertTo-Json -InputObject $map)
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
}

function Remove-ThSecret([Parameter(Mandatory)][string]$Name) {
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $map = Read-ThSecretsFile
        if (-not $map.Contains($Name)) { return $false }
        $map.Remove($Name)
        Write-ThFileAtomic (Get-ThSecretsPath) (ConvertTo-Json -InputObject $map)
        $true
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
}

function Get-ThSecretList {
    <# [{ name, masked }] - safe to send to the UI. #>
    $map = Read-ThSecretsFile
    @(foreach ($name in $map.get_Keys()) {
        $plain = Get-ThSecret $name
        $masked = if ($null -eq $plain) { '(unreadable)' } elseif ($plain.Length -le 8) { '********' } else { $plain.Substring(0, 3) + '...' + $plain.Substring($plain.Length - 4) }
        @{ name = $name; masked = $masked }
    })
}
