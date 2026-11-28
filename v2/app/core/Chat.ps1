# Chat: one conversation for this launch, kept in memory ($ThState.Chat), answered by any AI engine (core\Ai.ps1).
# A turn runs in its own runspace and streams over the event log, so a page reload replays the conversation:
#   chat_user {text, engine, label} -> chat_text {text}* -> chat_done {status ok|error|cancelled, engine, label, model, usage, error}
#   chat_cleared {}
# Switching engines mid-conversation works: every engine gets the whole history.
# To keep conversations across launches, save $ThState.Chat.Messages (e.g. as JSON in data\) - see Knucklehead's
# core\Sessions.ps1 for sessions on disk, encrypted.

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
