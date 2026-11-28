# Working the Review list (ticket 03): edit, accept and reject Suggestions. Accepting moves a Suggestion out of the
# Review list into Authored Questions (core\AuthoredQuestions.ps1). Every change is one locked read-modify-write
# through Write-ThFileAtomic, so parallel requests can't corrupt either file. Fields this code does not know about
# (ticket 04's flags, say) are carried along untouched: Suggestions are edited in place, never rebuilt.

function Get-ThCleanText($Value, [string]$Name) {
    <# The trimmed text, or an ArgumentException naming the field when it is empty. #>
    $t = if ($null -eq $Value) { '' } else { ([string]$Value).Trim() }
    if (-not $t) { throw [ArgumentException]"The $Name can't be empty." }
    $t
}

function Find-ThSuggestionIndex($All, [string]$Id) {
    for ($i = 0; $i -lt $All.Count; $i++) { if ([string]$All[$i].id -eq $Id) { return $i } }
    -1
}

function Remove-ThItemAt($All, [int]$Index) {
    <# A copy of the array without the item at $Index. #>
    , @(for ($j = 0; $j -lt $All.Count; $j++) { if ($j -ne $Index) { $All[$j] } })
}

function Set-ThSuggestionText {
    <# Saves a pending Suggestion's new Probe and Guide. Returns the Suggestion, or $null when there is no such id. #>
    param([string]$Id, $Probe, $Guide)
    $p = Get-ThCleanText $Probe 'Probe'; $g = Get-ThCleanText $Guide 'Guide'
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $all = Read-ThReviewList
        $i = Find-ThSuggestionIndex $all $Id
        if ($i -lt 0) { return $null }
        $s = $all[$i]
        $s.probe = $p; $s.guide = $g
        $s | Add-Member -NotePropertyName edited_at -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
        Write-ThReviewList $all
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
    Add-ThEvent 'review_changed' @{}
    $s
}

function Approve-ThSuggestion {
    <# Accepts a Suggestion: it becomes an Authored Question and leaves the Review list. -Probe / -Guide, when given,
       replace its text first (edit and accept in one step). Returns the Authored Question, or $null for an unknown id.
       Authored Questions is written first; its id comes from the Suggestion's, so a crash between the two writes
       can't make a second copy when the Suggestion is accepted again. #>
    param([string]$Id, $Probe, $Guide, [switch]$HasProbe, [switch]$HasGuide)
    $p = if ($HasProbe) { Get-ThCleanText $Probe 'Probe' } else { $null }
    $g = if ($HasGuide) { Get-ThCleanText $Guide 'Guide' } else { $null }
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $all = Read-ThReviewList
        $i = Find-ThSuggestionIndex $all $Id
        if ($i -lt 0) { return $null }
        $s = $all[$i]
        if ($HasProbe) { $s.probe = $p }
        if ($HasGuide) { $s.guide = $g }
        $s.status = 'accepted'
        $qid = 'aq-' + ([string]$s.id).Substring(3)
        $authored = Read-ThAuthoredQuestions
        $q = @($authored | Where-Object { [string]$_.id -eq $qid }) | Select-Object -First 1
        if (-not $q) {
            $q = [ordered]@{
                id = $qid; category_id = [string]$s.category_id; category_name = [string]$s.category_name
                probe = Get-ThCleanText $s.probe 'Probe'; guide = Get-ThCleanText $s.guide 'Guide'
                accepted_at = [DateTime]::UtcNow.ToString('o'); suggestion = $s
            }
            Write-ThAuthoredQuestions ($authored + @($q))
        } elseif ($HasProbe -or $HasGuide) {
            # Crash recovery: the Authored Question was written but the Suggestion was never removed. Apply this edit.
            if ($HasProbe) { $q.probe = $p }
            if ($HasGuide) { $q.guide = $g }
            $q | Add-Member -NotePropertyName suggestion -NotePropertyValue $s -Force
            Write-ThAuthoredQuestions $authored
        }
        Write-ThReviewList (Remove-ThItemAt $all $i)
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
    Add-ThEvent 'review_changed' @{}
    Add-ThEvent 'authored_changed' @{}
    $q
}

function Remove-ThSuggestion([string]$Id) {
    <# Rejects a Suggestion: deletes it from the Review list for good. $true, or $false for an unknown id. #>
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $all = Read-ThReviewList
        $i = Find-ThSuggestionIndex $all $Id
        if ($i -lt 0) { return $false }
        Write-ThReviewList (Remove-ThItemAt $all $i)
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
    Add-ThEvent 'review_changed' @{}
    $true
}
