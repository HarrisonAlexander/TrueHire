# AI engines (core\Ai.ps1) and their keys. There is no chat (ADR 0001): the framework's chat lives only in
# tests\fixtures\actions\chat.ps1, which the AI tests load to drive Invoke-ThAiTurn end to end.
# The ai.* settings are declared here (core\ loads before Settings.ps1 would let core\Ai.ps1 declare them); the Settings
# dialog shows them automatically. Model '' for an agent = the CLI's own default.

Register-ThSetting -Section ai -Name engine -Default 'anthropic' -Allowed (@('auto') + (Get-ThAiEngineNames))
Register-ThSetting -Section ai -Name system_prompt -Default 'You are a helpful assistant inside a Windows desktop app. Answer concisely.'
Register-ThSetting -Section ai -Name claude_code_model -Default ''
Register-ThSetting -Section ai -Name claude_path -Default ''
Register-ThSetting -Section ai -Name codex_model -Default ''
Register-ThSetting -Section ai -Name codex_path -Default ''
Register-ThSetting -Section ai -Name anthropic_model -Default 'claude-sonnet-5-5'
Register-ThSetting -Section ai -Name openai_model -Default 'gpt-5'
Register-ThSetting -Section ai -Name openrouter_model -Default 'anthropic/claude-sonnet-4.5'
Register-ThSetting -Section ai -Name max_tokens -Default 4096   # Anthropic requires a cap; others use their default

function Get-ThAiView([switch]$Refresh) {
    $rows = Get-ThAiStatus -Refresh:$Refresh
    $setting = [string](Get-ThSetting ai engine)
    $resolved = Resolve-ThAiEngine ''
    @{ setting = $setting; engine = $resolved; engines = $rows }
}

function Get-ThAiKeysView {
    @{ providers = @(Get-ThAiProviderNames | ForEach-Object {
        $k = Get-ThAiKey $_
        $masked = if (-not $k) { $null } elseif ($k.Length -le 10) { '********' } else { $k.Substring(0, 6) + '...' + $k.Substring($k.Length - 4) }
        @{ provider = $_; label = (Get-ThAiEngineDef $_).Label; has_key = [bool]$k; masked = $masked } }) }
}

Register-ThRoute GET '^/api/ai$' {
    param($Http)
    Send-ThJson $Http 200 (Get-ThAiView -Refresh:($Http.Request.QueryString['refresh'] -eq '1'))
}

Register-ThRoute GET '^/api/ai/keys$' { param($Http) Send-ThJson $Http 200 (Get-ThAiKeysView) }

Register-ThRoute POST '^/api/ai/keys/(anthropic|openai|openrouter)/delete$' {
    param($Http)
    [void](Remove-ThSecret (Get-ThAiKeyName $Http.Match[1]))
    Send-ThJson $Http 200 (Get-ThAiKeysView)
}

# Test the given key, or the saved one when none is given. Never echoes the key.
Register-ThRoute POST '^/api/ai/keys/(anthropic|openai|openrouter)/test$' {
    param($Http)
    $p = $Http.Match[1]; $body = Read-ThJsonBody $Http
    $key = if ($body.key -is [string] -and $body.key.Trim()) { $body.key.Trim() } else { Get-ThAiKey $p }
    if (-not $key) { return Send-ThJson $Http 400 @{ error = 'no key to test' } }
    Send-ThJson $Http 200 (Test-ThAiKey -Provider $p -Key $key)
}

Register-ThRoute POST '^/api/ai/keys/(anthropic|openai|openrouter)$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    if (-not ($body.key -is [string]) -or -not $body.key.Trim()) { return Send-ThJson $Http 400 @{ error = 'key must be a non-empty string' } }
    Set-ThSecret (Get-ThAiKeyName $Http.Match[1]) $body.key.Trim()
    Send-ThJson $Http 200 (Get-ThAiKeysView)
}
