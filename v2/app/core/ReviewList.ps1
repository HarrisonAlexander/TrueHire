# The Review list (GLOSSARY): pending Suggestions the manager accepts or rejects one by one.
#
# File: <TrueHire data folder>\review-list.json, owned and written only by v2 (ADR 0002), always via
# Write-ThFileAtomic under $ThState.Lock. Shape (version 1):
#   { "version": 1, "suggestions": [ {
#       "id": "sg-1a2b3c4d", "kind": "question", "status": "pending",
#       "category_id": "Problem_Solving", "category_name": "Problem Solving",
#       "probe": "...", "guide": "...",
#       "requisition_id": "req-..." | null, "requisition_title": "..." | null,
#       "engine": "anthropic", "model": "...", "created_at": "2026-11-28T14:00:00.0000000Z",
#       "flags": [ ...see core\Flags.ps1 ] } ] }
# Every Suggestion in the file is pending: accepting moves it out, rejecting deletes it (ticket 03).

function Get-ThReviewListPath { Join-Path (Get-ThTrueHireDataFolder) 'review-list.json' }

function Read-ThReviewList {
    <# The Suggestions in the Review list, oldest first. Empty when the file is missing. Throws when it is unreadable. #>
    $doc = Read-ThJsonFile (Get-ThReviewListPath)
    if (-not $doc) { return , @() }
    , @(@($doc.suggestions) | Where-Object { $_ })
}

function Write-ThReviewList($Suggestions) {
    <# Replaces the whole file. Callers hold $ThState.Lock around their read-modify-write. #>
    $path = Get-ThReviewListPath
    $dir = Split-Path $path -Parent
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $doc = [ordered]@{ version = 1; suggestions = @($Suggestions) }
    Write-ThFileAtomic $path (ConvertTo-Json -InputObject $doc -Depth 10)
}

function New-ThSuggestionId { 'sg-' + [guid]::NewGuid().ToString('N').Substring(0, 8) }

function Add-ThSuggestions($Suggestions) {
    <# Appends Suggestions in one locked read-modify-write: all of them are saved, or none. #>
    [Threading.Monitor]::Enter($ThState.Lock)
    try { $all = Read-ThReviewList; Write-ThReviewList ($all + @($Suggestions)) }
    finally { [Threading.Monitor]::Exit($ThState.Lock) }
}
