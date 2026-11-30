<#
generate.ps1 - headless checks for "Generate with AI" (lib\Generator.ps1 and
views\GenerateQuestions.ps1). Runs against FAKES ONLY (test\fixtures\
FakeProvider.ps1, a local HTTP stand-in for the API Engines). No real AI call
is ever made. Uses a throwaway TRUEHIRE_DATA_ROOT.

    powershell -NoProfile -ExecutionPolicy Bypass -File .\test\generate.ps1

Seams under test:
  New-QuestionGenerationPrompt     what is asked (Category, its Questions, Requisition title, no Candidate data)
  ConvertFrom-SuggestionReply      which replies are usable Suggestions
  Start-/Wait-/Stop-QuestionGeneration   the whole generation: retry once, one deadline, cancel
  New-GenerateWindow               the review dialog, driven by its buttons

Prints OK/FAIL per check and exits 1 when anything failed.
#>

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fx   = Join-Path $PSScriptRoot 'fixtures'

$tmpData = Join-Path ([IO.Path]::GetTempPath()) ('truehire-gentest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpData -Force | Out-Null
$env:TRUEHIRE_DATA_ROOT = $tmpData

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml

. (Join-Path $root 'lib\Logging.ps1')
. (Join-Path $root 'lib\Theme.ps1')
. (Join-Path $root 'lib\Data.ps1')
. (Join-Path $root 'lib\Helpers.ps1')
. (Join-Path $root 'lib\Secrets.ps1')
. (Join-Path $root 'lib\Ai.ps1')
. (Join-Path $root 'lib\Generator.ps1')
. (Join-Path $root 'views\Shell.ps1')
. (Join-Path $root 'views\InterviewKits.ps1')
. (Join-Path $root 'views\Settings.ps1')
. (Join-Path $root 'views\GenerateQuestions.ps1')

$Script:Failures = 0
function Check {
    param([string]$Name, [scriptblock]$Test)
    try {
        $r = & $Test
        if ($r -eq $true) { Write-Host ('OK   ' + $Name) }
        else { $Script:Failures++; Write-Host ('FAIL ' + $Name + $(if ($r) { ' -> ' + [string]$r } else { '' })) -ForegroundColor Red }
    } catch {
        $Script:Failures++
        Write-Host ('FAIL ' + $Name + ' -> threw: ' + $_.Exception.Message) -ForegroundColor Red
    }
}
function Expect([bool]$Cond, [string]$Why) { if ($Cond) { $true } else { $Why } }

function Wait-Dispatcher([scriptblock]$Until, [int]$TimeoutSec = 30) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $Until) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(50)
        $timer.Tag = $frame
        $timer.Add_Tick({ param($sender, $e) $sender.Stop(); $sender.Tag.Continue = $false })
        $timer.Start()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    }
    & $Until
}
function Click($btn) { $btn.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) }

# ---- Fake provider (local HTTP) ------------------------------------------------
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $fakePort = $probe.LocalEndpoint.Port; $probe.Stop()
$fakeReady = Join-Path $tmpData 'fake-ready.txt'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$fake = Start-Process $psExe -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
    '-File', "`"$fx\FakeProvider.ps1`"", '-Port', $fakePort, '-ReadyFile', "`"$fakeReady`"")
$sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path $fakeReady) -and $sw.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
$Script:AiTestBaseUrl = "http://127.0.0.1:$fakePort"   # test-only seam in lib\Ai.ps1
$fakeBase = $Script:AiTestBaseUrl
function Get-FakeCount([string]$Model) { [int](Invoke-RestMethod "$fakeBase/fake/count?model=$Model") }
function Get-FakeLastPrompt { [string]((Invoke-RestMethod "$fakeBase/fake/last").messages[-1].content) }

try {

$data = Load-TrueHireData
$Script:ShellData = $data
$ps = @($data.Catalog.categories) | Where-Object id -eq 'Problem_Solving' | Select-Object -First 1

# ==== The prompt ==============================================================
Write-Host ''
Write-Host '-- Prompt --'

Check 'the prompt carries the Category name, description, its Catalog Questions as examples and the Requisition title' {
    $p = New-QuestionGenerationPrompt -Category $ps -RequisitionTitle 'Senior Data Analyst' -Count 3
    $q1 = @($ps.questions)[0]
    Expect ($p -match 'exactly 3 new Questions' -and $p -match 'Problem Solving' -and
            $p.Contains([string]$ps.description) -and $p.Contains([string]$q1.probe) -and $p.Contains([string]$q1.guide) -and
            $p -match 'Senior Data Analyst') $p
}

Check 'Guides are asked for in the Catalog''s evidence-seeking pattern' {
    $p = New-QuestionGenerationPrompt -Category $ps -Count 2
    Expect ($p.Contains('("Did the candidate...?"), then the weak evidence ("Was there...?")')) 'pattern missing'
}

Check 'a steering note is sent trimmed, capped, and ahead of the fixed rules; a blank one adds nothing' {
    $p = New-QuestionGenerationPrompt -Category $ps -Count 2 -Guidance '  focus on remote teams  '
    $long = New-QuestionGenerationPrompt -Category $ps -Count 2 -Guidance ('x' * 600)
    $blank = New-QuestionGenerationPrompt -Category $ps -Count 2 -Guidance '   '
    Expect ($p.Contains('"focus on remote teams"') -and $p.IndexOf('remote teams') -lt $p.IndexOf('Never ask') -and
            $long.Contains('"' + ('x' * 500) + '"') -and -not $long.Contains('x' * 501) -and
            $blank -notmatch 'steer' -and $blank -eq (New-QuestionGenerationPrompt -Category $ps -Count 2)) 'wrong'
}

Check 'with no Requisition, the prompt says nothing about one; one Question is singular' {
    $p = New-QuestionGenerationPrompt -Category $ps -Count 1
    Expect ($p -match 'exactly 1 new Question for' -and $p -notmatch 'Requisition') 'wrong'
}

# ==== Reading the reply =======================================================
Write-Host ''
Write-Host '-- Reply --'

Check 'a fenced JSON reply in prose becomes Suggestions with Probe and Guide' {
    $r = ConvertFrom-SuggestionReply -Text "Here you go:`n``````json`n{""questions"":[{""probe"":"" P1 "",""guide"":""G1""},{""probe"":""P2"",""guide"":""G2""}]}`n```````nThanks" -Count 5
    Expect (-not $r.problem -and $r.items.Count -eq 2 -and $r.items[0].probe -eq 'P1' -and $r.items[1].guide -eq 'G2') ("problem={0} n={1}" -f $r.problem, $r.items.Count)
}

Check 'a bare array is accepted and cut to the count asked for' {
    $r = ConvertFrom-SuggestionReply -Text '[{"probe":"a","guide":"b"},{"probe":"c","guide":"d"}]' -Count 1
    Expect (-not $r.problem -and $r.items.Count -eq 1) ("problem={0} n={1}" -f $r.problem, $r.items.Count)
}

Check 'a reply with no JSON, bad JSON, no questions, or a blank Guide is malformed with a reason' {
    $a = (ConvertFrom-SuggestionReply -Text 'Sure! 1. Tell me about a hard problem.').problem
    $b = (ConvertFrom-SuggestionReply -Text '{"questions":[{"probe":"x",}]}').problem
    $c = (ConvertFrom-SuggestionReply -Text '{"questions":[]}').problem
    $d = (ConvertFrom-SuggestionReply -Text '{"questions":[{"probe":"Tell me","guide":"  "}]}').problem
    Expect ($a -match 'no JSON' -and $b -match 'not valid JSON' -and $c -match 'no questions' -and $d -match 'question 1 had no guide') "$a | $b | $c | $d"
}

# ==== A whole generation, against the fake Engine =============================
Write-Host ''
Write-Host '-- Generation --'

Set-AiKey 'anthropic' 'anthropic-good-key'
Set-AiConfig -Settings $data.Settings -Engine 'anthropic' -Model 'gen-good'
function Gen([string]$Model, [int]$Count = 2, [string]$RequisitionTitle = '', [int]$TimeoutSec = 120) {
    Wait-QuestionGeneration (Start-QuestionGeneration -Data $data -CategoryId 'Problem_Solving' -Count $Count -RequisitionTitle $RequisitionTitle -Model $Model -TimeoutSec $TimeoutSec)
}

Check 'with no Engine set up, the generator explains how to set one up in Settings' {
    $blank = [pscustomobject]@{}
    $msg = Get-GenerateEngineProblem $blank
    $ok = Get-GenerateEngineProblem $data.Settings
    Expect ($msg -match 'Settings' -and $msg -match 'AI' -and $null -eq $ok) ("blank='{0}' ok='{1}'" -f $msg, $ok)
}

Check 'a good reply comes back as Suggestions tagged with their Category, the Requisition title and the Engine' {
    $r = Gen 'gen-good' 2 'Senior Data Analyst'
    $s = @($r.Suggestions)
    Expect ($r.Status -eq 'ok' -and $s.Count -eq 2 -and $s[0].category_id -eq 'Problem_Solving' -and $s[0].category_name -eq 'Problem Solving' -and
            $s[0].probe -eq 'Tell me about a time a fix you made did not hold. What did you do next?' -and $s[1].guide -match '^Did the candidate' -and
            $s[0].id -match '^sg-[0-9a-f]{8}$' -and $s[0].id -ne $s[1].id -and $s[0].requisition_title -eq 'Senior Data Analyst' -and
            $s[0].engine -eq 'anthropic' -and @($s[0].flags).Count -eq 0 -and $r.Attempts -eq 1) ("{0} n={1} {2}" -f $r.Status, $s.Count, $r.Error)
}

Check 'what is sent is the generation prompt and nothing from any Candidate' {
    $cand = @($data.Candidates) | Select-Object -First 1
    [void](Gen 'gen-good' 1 'Senior Data Analyst')
    $sent = [string](Invoke-RestMethod "$fakeBase/fake/last" | ConvertTo-Json -Depth 10)
    $leak = $cand -and $cand.name -and $sent.Contains([string]$cand.name)
    Expect ((Get-FakeLastPrompt) -match 'exactly 1 new Question' -and -not $leak) 'candidate data or wrong prompt sent'
}

Check 'a malformed reply is retried exactly once, and the fixed reply is used' {
    $before = Get-FakeCount 'gen-bad-once'
    $r = Gen 'gen-bad-once'
    $calls = (Get-FakeCount 'gen-bad-once') - $before
    $retryPrompt = Get-FakeLastPrompt
    Expect ($r.Status -eq 'ok' -and @($r.Suggestions).Count -eq 2 -and $calls -eq 2 -and $r.Attempts -eq 2 -and $retryPrompt -match 'could not be used') ("{0} calls={1} {2}" -f $r.Status, $calls, $r.Error)
}

Check 'a reply still malformed after the retry is a plain-English error with no Suggestions' {
    $before = Get-FakeCount 'gen-bad'
    $r = Gen 'gen-bad'
    $calls = (Get-FakeCount 'gen-bad') - $before
    Expect ($r.Status -eq 'error' -and $calls -eq 2 -and @($r.Suggestions).Count -eq 0 -and
            $r.Error -match 'could not be read as Questions, even after one retry' -and $r.Error -match 'Nothing was saved') ("{0} calls={1} '{2}'" -f $r.Status, $calls, $r.Error)
}

Check 'a generation that runs past the time limit stops with a timeout message' {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Gen 'gen-slow' 2 '' 2
    Expect ($r.Status -eq 'timeout' -and $sw.Elapsed.TotalSeconds -lt 6 -and $r.Error -match 'did not finish within 2 seconds' -and @($r.Suggestions).Count -eq 0) ("{0} after {1:0.0}s '{2}'" -f $r.Status, $sw.Elapsed.TotalSeconds, $r.Error)
}

Check 'the retry counts against the same deadline: one limit for the whole generation' {
    # gen-bad-slow: 2 s per reply, always malformed. A per-turn timer would let the retry finish at ~4 s.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Gen 'gen-bad-slow' 1 '' 3
    Expect ($r.Status -eq 'timeout' -and $sw.Elapsed.TotalSeconds -lt 3.9 -and $r.Error -match 'within 3 seconds') ("{0} after {1:0.0}s" -f $r.Status, $sw.Elapsed.TotalSeconds)
}

Check 'Cancel stops a running generation' {
    Start-Sleep -Seconds 4   # let the fake finish earlier slow replies
    $g = Start-QuestionGeneration -Data $data -CategoryId 'Problem_Solving' -Count 2 -Model 'gen-slow'
    Start-Sleep -Milliseconds 700
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Stop-QuestionGeneration $g
    $r = Wait-QuestionGeneration $g
    Expect ($r.Status -eq 'cancelled' -and $sw.Elapsed.TotalSeconds -lt 3 -and @($r.Suggestions).Count -eq 0) ("{0} after {1:0.0}s" -f $r.Status, $sw.Elapsed.TotalSeconds)
}

Check 'cancelled and timed-out generations release their runspaces' {
    # The fake Claude Code CLI (its own process per turn), so the shared fake HTTP server stays free.
    _SetProp $data.Settings.ai 'claudePath' (Join-Path $fx 'fake-claude.ps1')
    $base = @(Get-Runspace).Count
    for ($i = 0; $i -lt 3; $i++) {
        $g = Start-QuestionGeneration -Data $data -CategoryId 'Problem_Solving' -Count 2 -Engine 'claude_code' -Model 'slow-model'
        Start-Sleep -Milliseconds 300
        Stop-QuestionGeneration $g
        [void](Wait-QuestionGeneration $g)
        $g = Start-QuestionGeneration -Data $data -CategoryId 'Problem_Solving' -Count 2 -Engine 'claude_code' -Model 'slow-model' -TimeoutSec 1
        [void](Wait-QuestionGeneration $g)
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (@(Get-Runspace).Count -gt $base -and $sw.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 200 }
    $now = @(Get-Runspace).Count
    Expect ($now -le $base) ("runspaces before={0} after={1}" -f $base, $now)
}

Check 'OnComplete fires once on the UI thread while the window stays free' {
    $seen = @{ Count = 0; Status = $null; Ticks = 0; Ctx = $null }
    $g = Start-QuestionGeneration -Data $data -CategoryId 'Problem_Solving' -Count 2 -Model 'gen-bad-once' -Context $seen -OnComplete {
        param($Result, $Context) $Context.Count++; $Context.Status = $Result.Status
    }
    $beat = New-Object System.Windows.Threading.DispatcherTimer
    $beat.Interval = [TimeSpan]::FromMilliseconds(50); $beat.Tag = $seen
    $beat.Add_Tick({ param($sender, $e) $sender.Tag.Ticks++ })
    $beat.Start()
    $done = Wait-Dispatcher { $seen.Count -gt 0 } 30
    [void](Wait-Dispatcher { $false } 1)
    $beat.Stop()
    Expect ($done -and $seen.Count -eq 1 -and $seen.Status -eq 'ok' -and $seen.Ticks -gt 5) ("count={0} status={1} ticks={2}" -f $seen.Count, $seen.Status, $seen.Ticks)
}

Check 'a bad count or an unknown Category is refused before anything is sent' {
    $e1 = try { [void](Start-QuestionGeneration -Data $data -CategoryId 'Problem_Solving' -Count 11); '' } catch { $_.Exception.Message }
    $e2 = try { [void](Start-QuestionGeneration -Data $data -CategoryId 'No_Such' -Count 2); '' } catch { $_.Exception.Message }
    Expect ($e1 -match '1 to 10' -and $e2 -match 'not in the Catalog') "$e1 | $e2"
}

# ==== The review dialog, driven headlessly ====================================
Write-Host ''
Write-Host '-- Review dialog --'

$job = New-JobReq; $job.title = 'Senior Data Analyst'
$kit = New-InterviewKit -JobReqId $job.id -Name 'Senior Data Analyst Kit'
$data.Jobs = @($data.Jobs) + $job
$data.Kits = @($data.Kits) + $kit
Save-Kits $data
function Use-Model([string]$Model) { Set-AiConfig -Settings $data.Settings -Engine 'anthropic' -Model $Model }
function Run-Dialog($ui) { Click $ui.Generate; [void](Wait-Dispatcher { $null -eq $ui.Gen } 30) }

Check 'from a Kit, the Category is preset and fixed, the Requisition is shown, and "add to this kit" is offered' {
    $gw = New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id
    $u = $gw.Ui
    Expect ([string]$u.Category.SelectedItem.Tag -eq 'Problem_Solving' -and -not $u.Category.IsEnabled -and
            $u.AddToKit.Visibility -eq 'Visible' -and $u.AddToKit.IsChecked -and $u.Context.Text -match 'Senior Data Analyst' -and
            @($u.CountBox.Items).Count -eq 10 -and $u.Generate.IsEnabled) ("cat={0} enabled={1} addToKit={2} ctx='{3}'" -f $u.Category.SelectedItem.Tag, $u.Category.IsEnabled, $u.AddToKit.Visibility, $u.Context.Text)
}

Check 'from the Question Library, any Category can be picked and nothing is offered for a Kit' {
    $gw = New-GenerateWindow -Data $data
    $u = $gw.Ui
    Expect ($u.Category.IsEnabled -and @($u.Category.Items).Count -eq @($data.Catalog.categories).Count -and $u.AddToKit.Visibility -eq 'Collapsed') 'wrong'
}

Check 'with no Engine set up, Generate is unavailable and the dialog says how to set one up in Settings' {
    $saved = $data.Settings
    $data.Settings = [pscustomobject]@{}
    try { $u = (New-GenerateWindow -Data $data).Ui } finally { $data.Settings = $saved }
    Expect (-not $u.Generate.IsEnabled -and $u.Status.Text -match 'Settings') $u.Status.Text
}

Check 'while generating, a progress line with Cancel shows; then each Suggestion appears with editable Probe and Guide' {
    Use-Model 'gen-good'
    $u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
    $u.CountBox.SelectedIndex = 1   # 2
    Click $u.Generate
    $busy = $u.Progress.Visibility -eq 'Visible' -and $u.Cancel.IsEnabled -and -not $u.Generate.IsEnabled
    [void](Wait-Dispatcher { $null -eq $u.Gen } 30)
    $cards = @($u.Cards.Values)
    $Script:DlgUi = $u
    Expect ($busy -and $u.Progress.Visibility -eq 'Collapsed' -and $cards.Count -eq 2 -and -not $cards[0].Probe.IsReadOnly -and
            $cards[0].Probe.Text -match 'fix you made' -and $cards[0].Guide.Text -match '^Did the candidate' -and $u.Generate.IsEnabled -and
            $cards[0].Flags) ("busy={0} cards={1}" -f $busy, $cards.Count)
}

Check 'the steering note typed in the dialog reaches the Engine, and the box locks while generating' {
    Use-Model 'gen-good'
    $u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
    $u.Guidance.Text = 'keep them suitable for entry-level analysts'
    Click $u.Generate
    $locked = -not $u.Guidance.IsEnabled
    [void](Wait-Dispatcher { $null -eq $u.Gen } 30)
    Expect ($locked -and $u.Guidance.IsEnabled -and (Get-FakeLastPrompt).Contains('keep them suitable for entry-level analysts')) ("locked={0}" -f $locked)
}

Check 'Accept saves the edited Suggestion as an Authored Question and adds a copy to the Kit' {
    $u = $Script:DlgUi
    $c = @($u.Cards.Values)[0]
    $c.Probe.Text = 'Tell me about a time a fix you made did not hold, and what you changed.'
    Click $c.Accept
    $aq = @($data.AuthoredQuestions) | Where-Object { $_.probe -eq 'Tell me about a time a fix you made did not hold, and what you changed.' }
    $k = Get-KitById $data $kit.id
    $kq = @(@($k.categories | Where-Object id -eq 'Problem_Solving').questions) | Where-Object { $_.source -eq 'authored' }
    $onDisk = (Get-Content $Script:KitsPath -Raw) -match 'did not hold, and what you changed'
    Expect ($aq -and $aq.category_id -eq 'Problem_Solving' -and $aq.id -match '^aq-' -and @($kq).Count -eq 1 -and $kq.authoredId -eq $aq.id -and
            @($u.KitQuestionIds).Count -eq 1 -and $u.KitQuestionIds[0] -eq $kq.id -and $onDisk -and $c.Probe.IsReadOnly -and $c.Accept.Visibility -eq 'Collapsed' -and $c.State.Text -match 'Accepted') ("aq={0} kq={1} disk={2}" -f [bool]$aq, @($kq).Count, $onDisk)
}

Check 'when kits.json cannot be saved, the Kit in memory is left as it was and the card says so' {
    Use-Model 'gen-good'
    $u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
    Run-Dialog $u
    $k = Get-KitById $data $kit.id
    $before = $k | ConvertTo-Json -Depth 12
    $savedPath = $Script:KitsPath
    $blocked = Join-Path $tmpData 'kits-blocked.json'
    New-Item -ItemType Directory -Path $blocked -Force | Out-Null   # a folder where the file should be: the save fails
    $Script:KitsPath = $blocked
    try {
        $c = @($u.Cards.Values)[0]
        Click $c.Accept
    } finally { $Script:KitsPath = $savedPath }
    $after = (Get-KitById $data $kit.id) | ConvertTo-Json -Depth 12
    $aq = @($data.AuthoredQuestions) | Where-Object { $_.probe -eq $c.Probe.Text }
    Expect ($after -eq $before -and $aq -and -not $u.KitChanged -and $c.State.Text -match 'could not be added to this kit' -and
            $c.State.Text -match 'unchanged') ("same={0} aq={1} changed={2} '{3}'" -f ($after -eq $before), [bool]$aq, $u.KitChanged, $c.State.Text)
}

Check 'from an older Kit whose Category id is the Category name, the accepted copy goes into that Category' {
    Use-Model 'gen-good'
    $oldKit = New-InterviewKit -JobReqId $job.id -Name 'Older Kit'
    $oldKit.categories = @([pscustomobject]@{ id = [string]$ps.name; name = [string]$ps.name; description = 'old'; custom = $false; weight = 1; questions = @() })
    $data.Kits = @($data.Kits) + $oldKit
    $u = (New-GenerateWindow -Data $data -CategoryId ([string]$ps.name) -KitId $oldKit.id).Ui
    Run-Dialog $u
    Click @($u.Cards.Values)[0].Accept
    $cats = @($oldKit.categories)
    Expect ($cats.Count -eq 1 -and @($cats[0].questions).Count -eq 1 -and @($cats[0].questions)[0].source -eq 'authored' -and $u.KitChanged) `
        ("categories={0} ({1}) questions in first={2}" -f $cats.Count, (($cats | ForEach-Object id) -join ', '), @($cats[0].questions).Count)
}

Check 'Reject discards the Suggestion: it leaves the list and is never saved' {
    $u = $Script:DlgUi
    $c = @($u.Cards.Values)[1]
    $probeText = $c.Probe.Text
    $before = @($data.AuthoredQuestions).Count
    Click $c.Reject
    Expect ($u.Cards.Count -eq 1 -and -not $u.List.Children.Contains($c.Card) -and @($data.AuthoredQuestions).Count -eq $before -and
            -not (@($data.AuthoredQuestions) | Where-Object { $_.probe -eq $probeText })) ("cards={0}" -f $u.Cards.Count)
}

Check 'from the Question Library, Accept only saves an Authored Question' {
    $u = (New-GenerateWindow -Data $data).Ui
    foreach ($it in $u.Category.Items) { if ([string]$it.Tag -eq 'Problem_Solving') { $u.Category.SelectedItem = $it } }
    $kitBefore = Get-Content $Script:KitsPath -Raw
    Run-Dialog $u
    $c = @($u.Cards.Values)[1]
    $c.Guide.Text = 'Did the candidate own the outcome? Was there blame?'
    Click $c.Accept
    $aq = @($data.AuthoredQuestions) | Where-Object { $_.guide -eq 'Did the candidate own the outcome? Was there blame?' }
    Expect ($aq -and (Get-Content $Script:KitsPath -Raw) -eq $kitBefore -and $c.State.Text -notmatch 'kit') ("aq={0}" -f [bool]$aq)
}

Check 'a blank Probe or Guide cannot be accepted' {
    $u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
    Run-Dialog $u
    $c = @($u.Cards.Values)[0]
    $before = @($data.AuthoredQuestions).Count
    $c.Guide.Text = '   '
    Click $c.Accept
    Expect (@($data.AuthoredQuestions).Count -eq $before -and -not $c.Probe.IsReadOnly -and $c.State.Text -match 'Guide') $c.State.Text
}

Check 'a reply still malformed after the retry shows a plain-English error and no Suggestions' {
    Use-Model 'gen-bad'
    $u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
    Run-Dialog $u
    Expect ($u.Cards.Count -eq 0 -and $u.Status.Text -match 'even after one retry' -and $u.Generate.IsEnabled) $u.Status.Text
}

Check 'Cancel stops the generation and the dialog is ready to try again' {
    Use-Model 'gen-slow'
    Start-Sleep -Seconds 4
    $u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
    Click $u.Generate
    [void](Wait-Dispatcher { $false } 1)
    Click $u.Cancel
    $done = Wait-Dispatcher { $null -eq $u.Gen } 5
    Expect ($done -and $u.Cards.Count -eq 0 -and $u.Status.Text -match 'Cancelled' -and $u.Generate.IsEnabled -and $u.Progress.Visibility -eq 'Collapsed') $u.Status.Text
}
Use-Model 'gen-good'

} finally {
    if ($fake) { Stop-Process -Id $fake.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $tmpData -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($Script:Failures) { Write-Host ("{0} generate check(s) FAILED." -f $Script:Failures) -ForegroundColor Red; exit 1 }
Write-Host 'Generate checks complete: all passed.'
exit 0
