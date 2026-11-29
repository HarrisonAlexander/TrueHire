<#
Generator.ps1 - "Generate with AI": a Catalog Category, an optional
Requisition title and a count (1-10) in; Suggestions out. Nothing is saved
here: the review dialog (views\GenerateQuestions.ps1) turns the ones the
manager accepts into Authored Questions. No Candidate data is ever sent
(ADR 0001).

  New-QuestionGenerationPrompt   the prompt (Category, description, its Catalog
                                 Questions as style examples, Requisition title)
  ConvertFrom-SuggestionReply    validates the AI's free-text reply as JSON
  Start-QuestionGeneration       runs the generation in the background:
                                 one Engine turn, one retry when the reply is
                                 malformed, ONE deadline (120 s) for the whole
                                 generation, retry included
  Step-QuestionGeneration        non-blocking poll; drives the retry
  Wait-QuestionGeneration        blocking (tests)
  Stop-QuestionGeneration        Cancel
  Get-GenerateEngineProblem      plain-English "set up an Engine" text, or $null

The turns themselves are lib\Ai.ps1's Start-AiTurn / Get-AiTurnResult /
Stop-AiTurn. With -OnComplete, a DispatcherTimer on the UI thread polls the
generation and calls OnComplete($Result, $Context) once, on the UI thread, so
the window stays responsive. No closures (CLAUDE.md gotcha 2): state rides on
the timer's .Tag.

Result: [pscustomobject]@{ Status = 'ok'|'error'|'timeout'|'cancelled';
                           Suggestions = @(...); Error; Attempts; Engine; Model }
A Suggestion is a hashtable:
  @{ id = 'sg-xxxxxxxx'; kind = 'question'; category_id; category_name; probe; guide;
     requisition_title; engine; model; created_at; flags = @() }
flags is empty here; ticket 04 fills it (see Add-SuggestionFlags below).
#>

$Script:GenerateTimeoutSec = 120

$Script:GenerateSystemPrompt = 'You write behavioral interview questions for a structured interview. Reply with JSON only.'

function New-QuestionGenerationPrompt {
    param([Parameter(Mandatory)]$Category, [string]$JobTitle, [Parameter(Mandatory)][int]$Count)
    $name = if ($Category.displayName) { [string]$Category.displayName } else { [string]$Category.name }
    $plural = if ($Count -eq 1) { 'Question' } else { 'Questions' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('You help a hiring manager write behavioral interview Questions for a structured interview.')
    [void]$sb.AppendLine("Write exactly $Count new $plural for the Category `"$name`".")
    [void]$sb.AppendLine("Category description: $($Category.description)")
    if ($JobTitle) {
        [void]$sb.AppendLine("The Questions are for the Requisition `"$JobTitle`". Fit them to that job where it helps, but keep them about past behavior.")
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('Each Question has two parts:')
    [void]$sb.AppendLine('- probe: the words the interviewer says to the candidate, asking about a real past situation ("Tell me about a time...", "Describe a time...").')
    [void]$sb.AppendLine('- guide: an interviewer-only note on what strong and weak evidence sounds like, written as evidence-seeking questions: first the strong evidence ("Did the candidate...?"), then the weak evidence ("Was there...?").')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('Match the style and length of these existing Catalog Questions for this Category, but do not repeat or reword them:')
    $i = 0
    foreach ($q in @($Category.questions)) {
        if (-not $q) { continue }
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

function ConvertFrom-SuggestionReply {
    <#
    Validates an AI reply. Returns @{ items = @(@{probe; guide}...); problem = $null }
    or @{ items = @(); problem = '<why>' }. Accepts {"questions":[...]} or a bare
    array, optionally inside a ```json fence or surrounded by prose. Every item
    must have a non-empty probe and guide. Extra items are cut to -Count.
    #>
    param([AllowEmptyString()][string]$Text, [int]$Count = 10)
    $t = ([string]$Text).Trim()
    $m = [regex]::Match($t, '```(?:json)?\s*([\s\S]*?)```')
    if ($m.Success) { $t = $m.Groups[1].Value.Trim() }
    else {
        $start = $t.IndexOfAny([char[]]'{[')
        $end = [Math]::Max($t.LastIndexOf('}'), $t.LastIndexOf(']'))
        if ($start -lt 0 -or $end -le $start) { return @{ items = @(); problem = 'the reply had no JSON in it' } }
        $t = $t.Substring($start, $end - $start + 1)
    }
    try { $o = ConvertFrom-Json -InputObject $t } catch { return @{ items = @(); problem = 'the reply was not valid JSON' } }
    $list = $null
    if ($o -is [array]) { $list = $o }
    elseif ($o -and $o.PSObject.Properties.Name -contains 'questions') { $list = @($o.questions) }
    if (-not $list -or @($list).Count -eq 0) { return @{ items = @(); problem = 'the reply had no questions in it' } }
    $items = New-Object System.Collections.ArrayList
    $n = 0
    foreach ($q in @($list)) {
        $n++
        $probe = if ($q -and $q.PSObject.Properties.Name -contains 'probe') { ([string]$q.probe).Trim() } else { '' }
        $guide = if ($q -and $q.PSObject.Properties.Name -contains 'guide') { ([string]$q.guide).Trim() } else { '' }
        if (-not $probe) { return @{ items = @(); problem = "question $n had no probe" } }
        if (-not $guide) { return @{ items = @(); problem = "question $n had no guide" } }
        [void]$items.Add(@{ probe = $probe; guide = $guide })
    }
    if ($Count -lt 1) { $Count = 1 }
    @{ items = @($items | Select-Object -First $Count); problem = $null }
}

function Get-GenerateCategory {
    <# The Catalog Category for an id (a Kit Category's id is the Catalog id; older Kits may use the name). Or $null. #>
    param($Data, [string]$CategoryId)
    if (-not $CategoryId -or -not $Data -or -not $Data.Catalog) { return $null }
    $all = @($Data.Catalog.categories) | Where-Object { $_ }
    $hit = $all | Where-Object { [string]$_.id -eq $CategoryId } | Select-Object -First 1
    if (-not $hit) { $hit = $all | Where-Object { [string]$_.name -eq $CategoryId -or [string]$_.displayName -eq $CategoryId } | Select-Object -First 1 }
    $hit
}

function Get-GenerateEngineProblem {
    <#
    $null when the Engine chosen in Settings can be used; otherwise plain
    English telling the manager how to set one up in Settings.
    #>
    param($Settings)
    $cfg = Get-AiConfig $Settings
    if (-not $cfg.Engine) {
        return 'No AI engine is set up yet. To use Generate with AI, click Settings in the bottom-right corner of the window, choose an engine under AI, and save.'
    }
    $row = @(Get-AiEngineStatus $Settings) | Where-Object { $_.Name -eq $cfg.Engine } | Select-Object -First 1
    if ($row -and -not $row.Available) {
        $why = if ($row.Kind -eq 'cli') { 'is not installed on this PC' } else { 'has no API key saved' }
        return ('{0} is chosen in Settings, but it {1}. Click Settings in the bottom-right corner of the window to fix it under AI, or choose another engine.' -f $row.Label, $why)
    }
    $null
}

function _NewSuggestionId { 'sg-' + [guid]::NewGuid().ToString('N').Substring(0, 8) }

function Add-SuggestionFlags {
    <#
    Hook for ticket 04: sets each Suggestion's .flags (an array of
    @{ kind; reason }). Today it leaves them empty. Called once, when the
    Suggestions arrive, before the review dialog shows them.
    #>
    param($Data, [object[]]$Suggestions)
    foreach ($s in @($Suggestions)) { if ($s -and $null -eq $s.flags) { $s.flags = @() } }
}

function Start-QuestionGeneration {
    <#
    Starts a generation in the background and returns its state object at once.
    Throws (before anything is sent) for a bad count, a Category that is not in
    the Catalog, or no Engine set up. -Model / -Engine override Settings (tests).
    #>
    param([Parameter(Mandatory)]$Data, [string]$CategoryId, $Count, [string]$JobTitle, [string]$Engine, [string]$Model,
        [int]$TimeoutSec = $Script:GenerateTimeoutSec, [scriptblock]$OnComplete, $Context)
    $n = 0
    if (-not [int]::TryParse([string]$Count, [ref]$n) -or $n -lt 1 -or $n -gt 10) { throw 'Choose how many questions to draft: a whole number from 1 to 10.' }
    $category = Get-GenerateCategory $Data $CategoryId
    if (-not $category) { throw ("Category '{0}' is not in the Catalog, so questions cannot be drafted for it." -f $CategoryId) }
    if (-not $TimeoutSec -or $TimeoutSec -le 0) { $TimeoutSec = $Script:GenerateTimeoutSec }
    $prompt = New-QuestionGenerationPrompt -Category $category -JobTitle $JobTitle -Count $n
    $reqArgs = @{ Settings = $Data.Settings; Prompt = $prompt; System = $Script:GenerateSystemPrompt }
    if ($Engine) { $reqArgs.Engine = $Engine }
    if ($PSBoundParameters.ContainsKey('Model') -and $Model) { $reqArgs.Model = $Model }
    $req = New-AiTurnRequest @reqArgs
    $gen = [pscustomobject]@{
        Data = $Data; Request = $req; Prompt = $prompt; Category = $category; Count = $n; JobTitle = $JobTitle
        TimeoutSec = $TimeoutSec; Clock = [Diagnostics.Stopwatch]::StartNew(); Attempt = 1; Job = $null
        Result = $null; Cancelled = $false; OnComplete = $OnComplete; Context = $Context; Timer = $null; Delivered = $false
    }
    $gen.Job = Start-AiTurn -Request $req -TimeoutSec $TimeoutSec
    if ($OnComplete) {
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(100)
        $timer.Tag = $gen
        # No .GetNewClosure() (CLAUDE.md gotcha 2): the generation rides on .Tag.
        $timer.Add_Tick({
            param($sender, $eventArgs)
            $g = $sender.Tag
            $r = Step-QuestionGeneration $g
            if (-not $r) { return }
            $sender.Stop()
            if ($g.Delivered) { return }
            $g.Delivered = $true
            try { & $g.OnComplete $r $g.Context }
            catch {
                if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
                    Write-TrueHireLog -Level ERROR -Source 'Generate' -Message ('OnComplete handler failed: ' + $_.Exception.Message) -Exception $_.Exception
                }
            }
        })
        $gen.Timer = $timer
        $timer.Start()
    }
    $gen
}

function _FinishGeneration {
    param($Gen, [string]$Status, [string]$ErrorText = '', [object[]]$Suggestions = @(), [string]$Model)
    $Gen.Clock.Stop()
    $Gen.Result = [pscustomobject]@{
        Status = $Status; Suggestions = @($Suggestions); Error = $ErrorText; Attempts = $Gen.Attempt
        Engine = $Gen.Request.Engine; Model = $Model
    }
    if ($ErrorText -and (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue)) {
        Write-TrueHireLog -Level INFO -Source 'Generate' -Message ("generate ({0}) {1}: {2}" -f $Gen.Request.Engine, $Status, $ErrorText)
    }
    $Gen.Result
}

function Step-QuestionGeneration {
    <#
    Non-blocking. $null while the generation runs; then its result. Starts the
    one retry when the first reply is malformed. Enforces the single deadline:
    the whole generation, retry included, stops at TimeoutSec.
    #>
    param([Parameter(Mandatory)]$Gen)
    if ($Gen.Result) { return $Gen.Result }
    $limit = $Gen.TimeoutSec
    $timeoutMsg = "The AI did not finish within $limit seconds, so the generation was stopped. Nothing was saved. Try again, or pick another engine in Settings."
    if ($Gen.Cancelled) {
        Stop-AiTurn $Gen.Job
        return _FinishGeneration $Gen 'cancelled' 'Cancelled.'
    }
    if ($Gen.Clock.Elapsed.TotalSeconds -ge $limit) {
        Stop-AiTurn $Gen.Job
        return _FinishGeneration $Gen 'timeout' $timeoutMsg
    }
    $r = Get-AiTurnResult $Gen.Job
    if (-not $r) { return $null }
    switch ($r.Status) {
        'timeout'   { return _FinishGeneration $Gen 'timeout' $timeoutMsg }
        'cancelled' { return _FinishGeneration $Gen 'cancelled' 'Cancelled.' }
        'error'     { return _FinishGeneration $Gen 'error' ("The generation failed: {0} Nothing was saved." -f $r.Error) }
    }
    $parsed = ConvertFrom-SuggestionReply -Text $r.Text -Count $Gen.Count
    if (-not $parsed.problem) {
        $now = [DateTime]::UtcNow.ToString('o')
        $cat = $Gen.Category
        $catName = if ($cat.displayName) { [string]$cat.displayName } else { [string]$cat.name }
        $list = @(foreach ($q in $parsed.items) {
            @{ id = (_NewSuggestionId); kind = 'question'; category_id = [string]$cat.id; category_name = $catName
               probe = $q.probe; guide = $q.guide
               requisition_title = $(if ($Gen.JobTitle) { $Gen.JobTitle } else { $null })
               engine = $Gen.Request.Engine; model = $r.Model; created_at = $now; flags = $null }
        })
        Add-SuggestionFlags -Data $Gen.Data -Suggestions $list
        return _FinishGeneration $Gen 'ok' '' $list $r.Model
    }
    if ($Gen.Attempt -ge 2) {
        return _FinishGeneration $Gen 'error' ("The AI's reply could not be read as Questions, even after one retry ({0}). Nothing was saved. Try again, or try another AI engine in Settings." -f $parsed.problem)
    }
    $remaining = $limit - $Gen.Clock.Elapsed.TotalSeconds
    if ($remaining -le 0) { return _FinishGeneration $Gen 'timeout' $timeoutMsg }
    if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
        Write-TrueHireLog -Level INFO -Source 'Generate' -Message ("malformed reply, retrying once: {0}" -f $parsed.problem)
    }
    # One prompt per turn (no message history): the retry restates the request with the bad reply and why.
    $req2 = $Gen.Request.Clone()
    $req2.Prompt = $Gen.Prompt + "`r`n`r`nYour previous reply was:`r`n" + [string]$r.Text + "`r`n`r`nThat reply could not be used: " + $parsed.problem +
        '. Reply again with only the JSON object described above, with a non-empty probe and guide for every question.'
    $Gen.Attempt = 2
    $Gen.Job = Start-AiTurn -Request $req2 -TimeoutSec ([int][Math]::Ceiling($remaining))
    $null
}

function Wait-QuestionGeneration {
    <# Blocks until the generation finishes and returns its result. For tests and non-UI callers. #>
    param([Parameter(Mandatory)]$Gen, [int]$PollMs = 100)
    while (-not ($r = Step-QuestionGeneration $Gen)) { Start-Sleep -Milliseconds $PollMs }
    $r
}

function Stop-QuestionGeneration {
    <# Cancel: stops the running turn at once. The result (and OnComplete) reports 'cancelled'. #>
    param([Parameter(Mandatory)]$Gen)
    if ($Gen.Result) { return }
    $Gen.Cancelled = $true
    Stop-AiTurn $Gen.Job
}
