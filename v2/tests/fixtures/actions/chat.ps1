# Tests only (loaded with Start-TrueHire.ps1 -TestActionsDir): the native-window framework's chat, kept out of the
# shipped app (ADR 0001: no chat; ticket 01). The AI tests use it to drive every engine through Invoke-ThAiTurn with
# streaming, history, cancel and errors. Its state lives in $ThState.Chat, created here on first load.

[Threading.Monitor]::Enter($ThState.Lock)
try {
    if (-not $ThState.Chat) {
        $ThState.Chat = [hashtable]::Synchronized(@{ Messages = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())
                Busy = $false; Cancel = $false; Handle = $null })
    }
} finally { [Threading.Monitor]::Exit($ThState.Lock) }

function Start-ThChatTurn {
    <# Throws [ArgumentException] (no engine / empty text) or [InvalidOperationException] (a turn is running). #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [string]$Engine)
    if (-not $Text.Trim()) { throw [ArgumentException]'empty message' }
    $resolved = Resolve-ThAiEngine $Engine
    if (-not $resolved) { throw [ArgumentException]'No AI engine is available. Sign in to Claude Code or Codex, or add an API key in Settings.' }
    $chat = $ThState.Chat
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        if ($chat.Busy) { throw [InvalidOperationException]'a reply is still being written' }
        $chat.Busy = $true; $chat.Cancel = $false; $chat.Handle = $null
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
    [void]$chat.Messages.Add(@{ role = 'user'; content = $Text })
    $label = (Get-ThAiEngineDef $resolved).Label
    Add-ThEvent 'chat_user' @{ text = $Text; engine = $resolved; label = $label }
    [void](Start-ThBackground -Command 'Invoke-ThChatTurn' -Parameters @{ Engine = $resolved } -Key 'chat')
    @{ engine = $resolved; label = $label }
}

function Invoke-ThChatTurn {
    param([Parameter(Mandatory)][string]$Engine)
    $chat = $ThState.Chat
    $label = (Get-ThAiEngineDef $Engine).Label
    $partial = [Text.StringBuilder]::new()
    try {
        $r = Invoke-ThAiTurn -Engine $Engine -Messages @($chat.Messages) `
            -OnText { param($d) [void]$partial.Append($d); Add-ThEvent 'chat_text' @{ text = $d } } `
            -OnStart { param($h) $chat.Handle = $h } `
            -IsCancelled { [bool]$chat.Cancel }
        [void]$chat.Messages.Add(@{ role = 'assistant'; content = $r.text })
        Add-ThEvent 'chat_done' @{ status = 'ok'; engine = $Engine; label = $label; model = $r.model; usage = $r.usage }
    } catch {
        $cancelled = [bool]$chat.Cancel
        # Keep what was written so far so the history stays a user/assistant alternation.
        $kept = $partial.ToString()
        if ($cancelled -and $kept) { $kept += "`n[stopped]" }
        if ($kept) { [void]$chat.Messages.Add(@{ role = 'assistant'; content = $kept }) } else { $chat.Messages.RemoveAt($chat.Messages.Count - 1) }
        $msg = if ($cancelled) { $null } else { $_.Exception.Message }
        if ($msg) { Write-ThLog "chat ($Engine) failed: $msg" }
        Add-ThEvent 'chat_done' @{ status = $(if ($cancelled) { 'cancelled' } else { 'error' }); engine = $Engine; label = $label; error = $msg }
    } finally { $chat.Handle = $null; $chat.Busy = $false }
}

function Stop-ThChatTurn {
    $chat = $ThState.Chat
    if (-not $chat.Busy) { return $false }
    $chat.Cancel = $true
    Stop-ThAiHandle $chat.Handle
    $true
}

function Clear-ThChat {
    if ($ThState.Chat.Busy) { return $false }
    $ThState.Chat.Messages.Clear()
    Add-ThEvent 'chat_cleared' @{}
    $true
}

Register-ThRoute GET '^/api/chat$' {
    param($Http)
    Send-ThJson $Http 200 @{ busy = [bool]$ThState.Chat.Busy; messages = @($ThState.Chat.Messages) }
}

# 202: the reply streams as chat_text events and ends with chat_done.
Register-ThRoute POST '^/api/chat$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    try { $r = Start-ThChatTurn -Text ([string]$body.text) -Engine ([string]$body.engine) }
    catch [ArgumentException] { return Send-ThJson $Http 400 @{ error = $_.Exception.Message } }
    catch [InvalidOperationException] { return Send-ThJson $Http 409 @{ error = $_.Exception.Message } }
    Send-ThJson $Http 202 $r
}

Register-ThRoute POST '^/api/chat/stop$' {
    param($Http)
    if (Stop-ThChatTurn) { Send-ThJson $Http 200 @{ stopping = $true } } else { Send-ThJson $Http 409 @{ error = 'no reply is running' } }
}

Register-ThRoute POST '^/api/chat/clear$' {
    param($Http)
    if (Clear-ThChat) { Send-ThJson $Http 200 @{ cleared = $true } } else { Send-ThJson $Http 409 @{ error = 'wait for the reply to finish (or Stop it)' } }
}
