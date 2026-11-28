# Secrets (core\Secrets.ps1): names and masked values only - plaintext never leaves the server.

Register-ThRoute GET '^/api/secrets$' { param($Http) Send-ThJson $Http 200 @{ secrets = @(Get-ThSecretList) } }

Register-ThRoute POST '^/api/secrets/([A-Za-z0-9_.-]{1,64})/delete$' {
    param($Http)
    if (-not (Remove-ThSecret $Http.Match[1])) { return Send-ThJson $Http 404 @{ error = 'no such secret' } }
    Send-ThJson $Http 200 @{ secrets = @(Get-ThSecretList) }
}

Register-ThRoute POST '^/api/secrets/([A-Za-z0-9_.-]{1,64})$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    if (-not ($body.value -is [string]) -or -not $body.value) { return Send-ThJson $Http 400 @{ error = 'value must be a non-empty string' } }
    Set-ThSecret $Http.Match[1] $body.value
    Send-ThJson $Http 200 @{ secrets = @(Get-ThSecretList) }
}
