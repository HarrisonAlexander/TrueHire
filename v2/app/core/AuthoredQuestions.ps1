# Authored Questions (GLOSSARY): Questions the manager accepted from the Review list.
#
# File: <TrueHire data folder>\authored-questions.json. Owned and written only by v2 (ADR 0002), always via
# Write-ThFileAtomic under $ThState.Lock. v1 only reads it (ticket 05), so the shape is a stable, versioned contract;
# see docs\authored-questions.md. Version 1:
#   { "format": "truehire.authored-questions", "version": 1, "questions": [ {
#       "id": "aq-1a2b3c4d", "category_id": "Problem_Solving", "category_name": "Problem Solving",
#       "probe": "...", "guide": "...", "accepted_at": "2026-11-28T14:05:00.0000000Z",
#       "suggestion": { ...the Suggestion as it was accepted, for the record; readers must not rely on it... } } ] }
# Questions are kept oldest first. Editing an Authored Question is not supported: delete it and accept a new one.

$script:ThAuthoredFormat = 'truehire.authored-questions'

function Get-ThAuthoredQuestionsPath { Join-Path (Get-ThTrueHireDataFolder) 'authored-questions.json' }

function Read-ThAuthoredQuestions {
    <# The Authored Questions, oldest first. Empty when the file is missing. Throws when it is unreadable. #>
    $doc = Read-ThJsonFile (Get-ThAuthoredQuestionsPath)
    if (-not $doc) { return , @() }
    , @(@($doc.questions) | Where-Object { $_ })
}

function Write-ThAuthoredQuestions($Questions) {
    <# Replaces the whole file. Callers hold $ThState.Lock around their read-modify-write. #>
    $path = Get-ThAuthoredQuestionsPath
    $dir = Split-Path $path -Parent
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    $doc = [ordered]@{ format = $script:ThAuthoredFormat; version = 1; questions = @($Questions) }
    Write-ThFileAtomic $path (ConvertTo-Json -InputObject $doc -Depth 12)
}

function Remove-ThAuthoredQuestion([string]$Id) {
    <# Deletes one Authored Question. Kits that already use it keep their own copy of the text. $false for an unknown id. #>
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        $all = Read-ThAuthoredQuestions
        $rest = @($all | Where-Object { [string]$_.id -ne $Id })
        if ($rest.Count -eq $all.Count) { return $false }
        Write-ThAuthoredQuestions $rest
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
    Add-ThEvent 'authored_changed' @{}
    $true
}

function Get-ThAuthoredQuestionGroups {
    <# { data_folder, questions, groups: [{ category_id, category_name, questions }], error }. Groups follow the
       Catalog's Category order; Categories the Catalog doesn't know come last, by name. #>
    $out = [ordered]@{ data_folder = (Get-ThTrueHireDataFolder); questions = @(); groups = @(); error = $null }
    try { $all = Read-ThAuthoredQuestions }
    catch { $out.error = "Authored Questions could not be read: $($_.Exception.Message)"; return $out }
    $out.questions = $all
    $order = @{}
    try { $i = 0; foreach ($c in (Get-ThCatalogCategories)) { $order[$c.id] = $i; $i++ } } catch { }
    $groups = [ordered]@{}
    foreach ($q in $all) {
        $k = [string]$q.category_id
        if (-not $groups.Contains($k)) {
            $name = if ($q.category_name) { [string]$q.category_name } else { $k }
            $groups[$k] = [ordered]@{ category_id = $k; category_name = $name; questions = [Collections.Generic.List[object]]::new() }
        }
        $groups[$k].questions.Add($q)
    }
    $sorted = @($groups.Values | Sort-Object { if ($order.ContainsKey($_.category_id)) { $order[$_.category_id] } else { [int]::MaxValue } }, { $_.category_name })
    $out.groups = @(foreach ($g in $sorted) { [ordered]@{ category_id = $g.category_id; category_name = $g.category_name; questions = @($g.questions) } })
    $out
}
