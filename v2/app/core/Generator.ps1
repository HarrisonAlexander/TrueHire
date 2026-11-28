# The question generator (ticket 02): a Catalog Category, an optional Requisition and a count (1-10) in; Suggestions
# out, saved to the Review list (core\ReviewList.ps1). Nothing is added to the Catalog or to any Kit. No Candidate data
# is sent, so Redaction does not apply (ADR 0001).
#
# One generation at a time, state in $ThState.Generator { Busy; Cancel; TimedOut; Handle; Deadline }. Two background
# runspaces: Invoke-ThGeneration (the AI turns) and Watch-ThGeneration (stops the generation once one fixed deadline,
# $ThGenerateTimeoutSec = 120 s from the start, passes - retry included - on every engine, by aborting the running
# turn's handle the same way Cancel does). Not a setting; tests shorten it with Start-TrueHire.ps1 -GenerateTimeoutSec.
# Events:
#   generate_started { category_id, category_name, requisition_id, count, engine, label }
#   generate_retry   { problem }          the first reply was malformed; asking once more
#   generate_done    { status ok|error|timeout|cancelled, added, error }
#   review_changed   {}                   the Review list file changed
#
# The AI call returns free text, so the prompt asks for JSON and ConvertFrom-ThSuggestionReply validates it. A malformed
# reply gets exactly one retry; if that fails too nothing is saved.

$script:ThGenerateTimeoutSec = 120

function Get-ThGenerateTimeoutSec {
    <# The whole generation's time limit: a fixed 120 s, or Start-TrueHire.ps1 -GenerateTimeoutSec in tests. #>
    if ([int]$ThState.GenerateTimeoutSec -gt 0) { return [int]$ThState.GenerateTimeoutSec }
    $script:ThGenerateTimeoutSec
}

function New-ThGenerationPrompt {
    param([Parameter(Mandatory)]$Category, $Requisition, [Parameter(Mandatory)][int]$Count)
    $plural = if ($Count -eq 1) { 'Question' } else { 'Questions' }
    $sb = [Text.StringBuilder]::new()
    [void]$sb.AppendLine('You help a hiring manager write behavioral interview Questions for a structured interview.')
    [void]$sb.AppendLine("Write exactly $Count new $plural for the Category `"$($Category.name)`".")
    [void]$sb.AppendLine("Category description: $($Category.description)")
    if ($Requisition) {
        [void]$sb.AppendLine("The Questions are for the Requisition `"$($Requisition.title)`". Fit them to that job where it helps, but keep them about past behavior.")
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('Each Question has two parts:')
    [void]$sb.AppendLine('- probe: the words the interviewer says to the candidate, asking about a real past situation ("Tell me about a time...", "Describe a time...").')
    [void]$sb.AppendLine('- guide: an interviewer-only note on what strong and weak evidence sounds like, written as evidence-seeking questions: first the strong evidence ("Did the candidate...?"), then the weak evidence ("Was there...?").')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('Match the style and length of these existing Catalog Questions for this Category, but do not repeat or reword them:')
    $i = 0
    foreach ($q in @($Category.questions)) {
        $i++
        [void]$sb.AppendLine("$i. probe: $($q.probe)")
        [void]$sb.AppendLine("   guide: $($q.guide)")
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('Never ask about age, family or marital status, pregnancy, health or disability, religion, nationality, race or any other protected characteristic.')
    [void]$sb.AppendLine('Reply with only this JSON object and no other text:')
    [void]$sb.Append('{"questions":[{"probe":"...","guide":"..."}]}')
    $sb.ToString()
}

function ConvertFrom-ThSuggestionReply {
    <# Validates an AI reply. @{ items = @(@{probe; guide}...); problem = $null } or @{ items = @(); problem = '<why>' }.
       Accepts {"questions":[...]} or a bare array, optionally inside a ```json fence or surrounded by prose. Every item
       must have a non-empty probe and guide. More items than asked for are cut to -Count. #>
    param([AllowEmptyString()][string]$Text, [int]$Count = 10)
    $bad = { param($why) @{ items = @(); problem = $why } }
    $t = ([string]$Text).Trim()
    $m = [regex]::Match($t, '```(?:json)?\s*([\s\S]*?)```')
    if ($m.Success) { $t = $m.Groups[1].Value.Trim() }
    else {
        $start = $t.IndexOfAny([char[]]'{[')
        $end = [Math]::Max($t.LastIndexOf('}'), $t.LastIndexOf(']'))
        if ($start -lt 0 -or $end -le $start) { return & $bad 'the reply had no JSON in it' }
        $t = $t.Substring($start, $end - $start + 1)
    }
    try { $o = ConvertFrom-Json -InputObject $t } catch { return & $bad 'the reply was not valid JSON' }
    $list = if ($o -is [array]) { $o } elseif ($o -and $o.PSObject.Properties.Name -contains 'questions') { @($o.questions) } else { $null }
    if (-not $list -or @($list).Count -eq 0) { return & $bad 'the reply had no questions in it' }
    $items = [Collections.Generic.List[object]]::new()
    $n = 0
    foreach ($q in @($list)) {
        $n++
        $probe = if ($q -and $q.PSObject.Properties.Name -contains 'probe') { ([string]$q.probe).Trim() } else { '' }
        $guide = if ($q -and $q.PSObject.Properties.Name -contains 'guide') { ([string]$q.guide).Trim() } else { '' }
        if (-not $probe) { return & $bad "question $n had no probe" }
        if (-not $guide) { return & $bad "question $n had no guide" }
        $items.Add(@{ probe = $probe; guide = $guide })
    }
    @{ items = @($items | Select-Object -First $Count); problem = $null }
}

function Start-ThGeneration {
    <# Validates the request and starts the background turn. Throws [ArgumentException] (bad input, no engine) or
       [InvalidOperationException] (a generation is running). #>
    param([string]$CategoryId, [string]$RequisitionId, $Count, [string]$Engine)
    $n = 0
    if (-not [int]::TryParse([string]$Count, [ref]$n) -or $n -lt 1 -or $n -gt 10) { throw [ArgumentException]'count must be a whole number from 1 to 10' }
    if (-not $CategoryId) { throw [ArgumentException]'choose a Category' }
    $catalog = Read-ThCatalog   # read once: the Category now, the near-duplicate checks later
    $category = Get-ThCatalogCategory $CategoryId -Catalog $catalog
    if (-not $category) { throw [ArgumentException]"unknown Category '$CategoryId'" }
    $requisition = $null
    if ($RequisitionId) {
        $requisition = Get-ThRequisition $RequisitionId
        if (-not $requisition) { throw [ArgumentException]"unknown Requisition '$RequisitionId'" }
    }
    $resolved = Resolve-ThAiEngine $Engine
    if (-not $resolved) { throw [ArgumentException]'No AI engine is available. Add an Anthropic API key in Settings, or sign in to Claude Code or Codex.' }
    $gen = $ThState.Generator
    [Threading.Monitor]::Enter($ThState.Lock)
    try {
        if ($gen.Busy) { throw [InvalidOperationException]'a generation is already running' }
        $gen.Busy = $true; $gen.Cancel = $false; $gen.TimedOut = $false; $gen.Handle = $null; $gen.Deadline = $null
    } finally { [Threading.Monitor]::Exit($ThState.Lock) }
    $label = (Get-ThAiEngineDef $resolved).Label
    $info = @{ category_id = $category.id; category_name = $category.name; count = $n; engine = $resolved; label = $label
        requisition_id = $(if ($requisition) { $requisition.id } else { $null }) }
    Add-ThEvent 'generate_started' $info
    [void](Start-ThBackground -Command 'Invoke-ThGeneration' -Parameters @{ Engine = $resolved; Category = $category; Requisition = $requisition; Count = $n; Catalog = $catalog } -Key 'generate')
    [void](Start-ThBackground -Command 'Watch-ThGeneration' -Key 'generate-watch')
    $info
}

function Invoke-ThGeneration {
    param([Parameter(Mandatory)][string]$Engine, [Parameter(Mandatory)]$Category, $Requisition, [Parameter(Mandatory)][int]$Count, $Catalog)
    $gen = $ThState.Generator
    $timeout = Get-ThGenerateTimeoutSec
    $gen.Deadline = [DateTime]::UtcNow.AddSeconds($timeout)   # one deadline for the whole generation, retry included
    $messages = [Collections.Generic.List[object]]::new()
    $messages.Add(@{ role = 'user'; content = (New-ThGenerationPrompt -Category $Category -Requisition $Requisition -Count $Count) })
    $model = $null; $failure = $null
    try {
        $parsed = $null
        for ($attempt = 1; $attempt -le 2; $attempt++) {
            if ($gen.Cancel -or $gen.TimedOut) { throw 'cancelled' }
            try {
                $r = Invoke-ThAiTurn -Engine $Engine -Messages @($messages) `
                    -OnStart { param($h) $gen.Handle = $h; if ($gen.Cancel -or $gen.TimedOut) { Stop-ThAiHandle $h } } `
                    -IsCancelled { [bool]($gen.Cancel -or $gen.TimedOut) }
            } finally { $gen.Handle = $null }
            if ($gen.Cancel -or $gen.TimedOut) { throw 'cancelled' }
            $model = $r.model
            $parsed = ConvertFrom-ThSuggestionReply -Text $r.text -Count $Count
            if (-not $parsed.problem) { break }
            Write-ThLog "generate: malformed reply (attempt $attempt): $($parsed.problem)"
            if ($attempt -eq 1) {
                Add-ThEvent 'generate_retry' @{ problem = $parsed.problem }
                $messages.Add(@{ role = 'assistant'; content = [string]$r.text })
                $messages.Add(@{ role = 'user'; content = "That reply could not be used: $($parsed.problem). Reply again with only the JSON object described above, with a non-empty probe and guide for every question." })
            }
        }
        if ($parsed.problem) {
            $failure = "The AI's reply could not be read as Questions, even after one retry ($($parsed.problem)). Nothing was saved. Try again, or try another AI engine in Settings."
            throw $failure
        }
        $now = [DateTime]::UtcNow.ToString('o')
        $comparison = Get-ThComparisonQuestions -Catalog $Catalog   # core\Flags.ps1: Catalog + Authored Questions
        $records = @(foreach ($q in $parsed.items) {
            [ordered]@{ id = (New-ThSuggestionId); kind = 'question'; status = 'pending'
                category_id = $Category.id; category_name = $Category.name; probe = $q.probe; guide = $q.guide
                requisition_id = $(if ($Requisition) { $Requisition.id } else { $null })
                requisition_title = $(if ($Requisition) { $Requisition.title } else { $null })
                engine = $Engine; model = $model; created_at = $now
                flags = (Get-ThSuggestionFlags -Probe $q.probe -Comparison $comparison) }
        })
        Add-ThSuggestions $records
        Add-ThEvent 'review_changed' @{}
        Add-ThEvent 'generate_done' @{ status = 'ok'; added = $records.Count; error = $null }
    } catch {
        $status = if ($gen.TimedOut) { 'timeout' } elseif ($gen.Cancel) { 'cancelled' } else { 'error' }
        $msg = switch ($status) {
            'timeout' { "The AI did not finish within $timeout seconds, so the generation was stopped. Nothing was saved." }
            'cancelled' { $null }
            default {
                if ($failure) { $failure }
                else { "The generation failed: $($_.Exception.Message) Nothing was saved." }
            }
        }
        if ($msg) { Write-ThLog "generate ($Engine) $status`: $msg" }
        Add-ThEvent 'generate_done' @{ status = $status; added = 0; error = $msg }
    } finally { $gen.Handle = $null; $gen.Deadline = $null; $gen.Busy = $false }
}

function Watch-ThGeneration {
    <# Stops the running turn once the generation's deadline passes. Ends with the generation. #>
    $gen = $ThState.Generator
    while ($gen.Busy -and -not $ThState.Stop) {
        $d = $gen.Deadline
        if ($d -and [DateTime]::UtcNow -gt $d -and -not $gen.TimedOut) { $gen.TimedOut = $true; Stop-ThAiHandle $gen.Handle }
        Start-Sleep -Milliseconds 200
    }
}

function Stop-ThGeneration {
    $gen = $ThState.Generator
    if (-not $gen.Busy) { return $false }
    $gen.Cancel = $true
    Stop-ThAiHandle $gen.Handle
    $true
}
