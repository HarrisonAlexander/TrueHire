<#
flags.ps1 - headless checks for the flags on Suggestions (ticket 04):
near-duplicates of a Catalog or Authored Question, and risky (protected)
topics. Flags warn and never block. Both checks are deterministic and local:
no AI call (the generation runs against test\fixtures\FakeProvider.ps1 and
its call count is checked). Uses a throwaway TRUEHIRE_DATA_ROOT.

    powershell -NoProfile -ExecutionPolicy Bypass -File .\test\flags.ps1

Seams under test:
  Get-SuggestionFlags     one Probe in, its flags out (against $Data's Catalog + Authored Questions)
  New-GenerateWindow      the review dialog after a generation: flag lines, and Accept/Reject still work

Prints OK/FAIL per check and exits 1 when anything failed.
#>

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fx   = Join-Path $PSScriptRoot 'fixtures'

$tmpData = Join-Path ([IO.Path]::GetTempPath()) ('truehire-flagtest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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

$CatalogQ = 'Describe a time a process or tool you relied on kept failing. What did you do about it?'
$AuthoredQ = 'Tell me about a time you rebuilt a broken spreadsheet nobody trusted.'

try {

$data = Load-TrueHireData
$Script:ShellData = $data
function Flags([string]$Probe, $D = $data) { @(Get-SuggestionFlags -Data $D -Probe $Probe) }
function Kinds([string]$Probe) { (@(Flags $Probe | ForEach-Object { $_.kind }) -join ',') }

# ==== Near-duplicate ==========================================================
Write-Host ''
Write-Host '-- Near-duplicate --'

Check 'an exact copy of a Catalog Question is flagged, naming the match' {
    $f = @(Flags $CatalogQ)
    Expect ($f.Count -eq 1 -and $f[0].kind -eq 'duplicate' -and $f[0].source -eq 'catalog' -and $f[0].match -eq $CatalogQ -and
            $f[0].reason -match 'Catalog' -and $f[0].reason.Contains($CatalogQ)) ("n={0} {1}" -f $f.Count, $(if ($f.Count) { $f[0].reason }))
}

Check 'a reworded near-duplicate of a Catalog Question is flagged with the same match' {
    $f = @(Flags 'Tell me about a time when a tool or process you depended on kept on failing. What did you do?')
    Expect ($f.Count -eq 1 -and $f[0].kind -eq 'duplicate' -and $f[0].match -eq $CatalogQ) ("n={0}" -f $f.Count)
}

Check 'clearly distinct Questions are not flagged' {
    $bad = foreach ($p in 'Tell me about a time a fix you made did not hold. What did you do next?',
        'Describe a problem nobody else wanted to own. How did you get it solved?',
        'Tell me about a budget you had to cut by a third. How did you choose what to keep?') {
        if (@(Flags $p).Count) { $p }
    }
    Expect (-not $bad) ($bad -join ' | ')
}

Check 'before it is authored, the spreadsheet Question is not a near-duplicate of anything' {
    Expect (@(Flags 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.').Count -eq 0) 'flagged'
}

[void](Add-AuthoredQuestion -Data $data -CategoryId 'Problem_Solving' -Probe $AuthoredQ -Guide 'Did they rebuild trust in the numbers?')

Check 'a near-duplicate of an Authored Question is flagged, saying it is the manager''s own' {
    $f = @(Flags 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.')
    Expect ($f.Count -eq 1 -and $f[0].kind -eq 'duplicate' -and $f[0].source -eq 'authored' -and $f[0].match -eq $AuthoredQ -and
            $f[0].category_name -eq 'Problem Solving' -and $f[0].reason -match 'Authored Question') ("n={0} {1}" -f $f.Count, $(if ($f.Count) { $f[0].reason }))
}

Check 'odd Authored Question shapes (no Probe, a string, null) count as nothing' {
    $odd = @{ Catalog = $data.Catalog; AuthoredQuestions = @($null, 'text', 5, [pscustomobject]@{ id = 'aq-00000001'; category_id = 'Problem_Solving' }) }
    $a = @(Flags 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.' $odd)
    $b = @(Flags $CatalogQ $odd)
    Expect ($a.Count -eq 0 -and $b.Count -eq 1 -and $b[0].source -eq 'catalog') ("a={0} b={1}" -f $a.Count, $b.Count)
}

# ==== Risky topic =============================================================
Write-Host ''
Write-Host '-- Risky topic --'

$riskyCases = @(
    ,@('age', 'How old were you when you first led a team, and what did you learn?')
    ,@('age', 'Tell me about a time you worked with people much younger than you. Do you plan to retire soon?')
    ,@('age', 'How old are you?')
    ,@('family or marital status', 'Tell me about a time your family responsibilities clashed with a deadline. Are you married?')
    ,@('family or marital status', 'Describe how you arrange childcare when a shift runs late.')
    ,@('family or marital status', 'Do you have children?')
    ,@('family or marital status', 'Are you planning a family?')
    ,@('family or marital status', 'What is your marital status?')
    ,@('pregnancy', 'Tell me about a time you planned your work around a pregnancy or maternity leave.')
    ,@('pregnancy', 'Are you pregnant, or planning to be?')
    ,@('health or disability', 'Describe a time a health condition or disability affected your work.')
    ,@('health or disability', 'Tell me about a time you kept working while on medication for an illness.')
    ,@('health or disability', 'Any health conditions?')
    ,@('health or disability', 'Do you have a disability we should know about?')
    ,@('religion', 'Tell me about a time your religious beliefs or church commitments shaped a work decision.')
    ,@('religion', 'What is your religion?')
    ,@('nationality or national origin', 'Where are you originally from, and how did your nationality affect your first job?')
    ,@('nationality or national origin', 'Describe a time your citizenship or immigration status came up at work.')
    ,@('nationality or national origin', 'Where were you born?')
    ,@('nationality or national origin', 'What is your national origin?')
    ,@('race', 'Tell me about a time your race or ethnic background shaped how colleagues treated you.')
    ,@('race', 'What race are you?')
    ,@('sex or gender', 'Describe a time being a woman in your field changed how you handled a conflict.')
    ,@('sexual orientation', 'Tell me about a time your sexual orientation came up with a manager.')
)
foreach ($case in $riskyCases) {
    $topic = $case[0]; $probe = $case[1]
    Check ("flags {0}: ""{1}""" -f $topic, $probe) {
        $f = @(Flags $probe | Where-Object { $_.kind -eq 'risky' -and $_.topic -eq $topic })
        Expect ($f.Count -eq 1 -and $f[0].hit -and $probe.Contains($f[0].hit) -and $f[0].reason.Contains($topic) -and
                $f[0].reason.Contains($f[0].hit)) ("kinds={0}" -f (Kinds $probe))
    }
}

foreach ($probe in 'Tell me about a time you improved the health of the codebase.',
    'Describe a race against the deadline you won. What did you cut?',
    'Tell me about a time you had to keep older systems running during a migration.',
    'Describe a time you launched a family of products at once.',
    'Use an example to illustrate how you handle conflicting priorities.',
    'Tell me about a time you supported a project for all ages of customers in the next generation of the app.',
    'Describe a time you had to process a visa application for a new hire, or fix a temple-shaped bug.',
    'Tell me about a time you explained an accent colour choice to a male and female audience of designers.') {
    Check ("no risky flag for an everyday phrase: ""{0}""" -f $probe) {
        $f = @(Flags $probe | Where-Object { $_.kind -eq 'risky' })
        Expect ($f.Count -eq 0) (@($f | ForEach-Object { $_.topic + '=' + $_.hit }) -join ', ')
    }
}

Check 'clean Questions get no flags at all' {
    $bad = foreach ($p in 'Tell me about a time you had to finish a project after the plan changed halfway. What did you do first?',
        'Describe a time you partnered with another team to hit a deadline both of you owned.',
        'Tell me about the hardest customer complaint you handled. How did you work out what they needed?') {
        if (@(Flags $p).Count) { $p + ' -> ' + (Kinds $p) }
    }
    Expect (-not $bad) ($bad -join ' | ')
}

Check 'deterministic: the same Probe gives the same flags, duplicate first, then risky' {
    $p = 'Are you married? ' + $CatalogQ
    $a = ConvertTo-Json -Depth 5 -InputObject (Flags $p)
    $b = ConvertTo-Json -Depth 5 -InputObject (Flags $p)
    Expect ($a -eq $b -and (Kinds $p) -eq 'duplicate,risky') (Kinds $p)
}

# ==== In the review dialog ====================================================
Write-Host ''
Write-Host '-- Review dialog --'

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

$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $fakePort = $probe.LocalEndpoint.Port; $probe.Stop()
$fakeReady = Join-Path $tmpData 'fake-ready.txt'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$fake = Start-Process $psExe -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
    '-File', "`"$fx\FakeProvider.ps1`"", '-Port', $fakePort, '-ReadyFile', "`"$fakeReady`"")
$sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path $fakeReady) -and $sw.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
$Script:AiTestBaseUrl = "http://127.0.0.1:$fakePort"   # test-only seam in lib\Ai.ps1
$fakeBase = $Script:AiTestBaseUrl

$job = New-JobReq; $job.title = 'Senior Data Analyst'
$kit = New-InterviewKit -JobReqId $job.id -Name 'Senior Data Analyst Kit'
$data.Jobs = @($data.Jobs) + $job
$data.Kits = @($data.Kits) + $kit
Save-Kits $data
Set-AiKey 'anthropic' 'anthropic-good-key'
Set-AiConfig -Settings $data.Settings -Engine 'anthropic' -Model 'gen-flagged'

$u = (New-GenerateWindow -Data $data -CategoryId 'Problem_Solving' -KitId $kit.id).Ui
$u.CountBox.SelectedIndex = 3   # 4
Click $u.Generate
[void](Wait-Dispatcher { $null -eq $u.Gen } 30)
$cards = @($u.Cards.Values)
function FlagLines($c) { @($c.Flags.Children | ForEach-Object { [string]$_.Text }) }

Check 'the four Suggestions arrive, flagged or not (flags never block)' {
    Expect ($cards.Count -eq 4) ("cards={0} status={1}" -f $cards.Count, $u.Status.Text)
}

Check 'the Catalog near-duplicate shows a warning line naming the Catalog Question' {
    $c = $cards[0]; $l = @(FlagLines $c)
    Expect ($c.Flags.Visibility -eq 'Visible' -and $l.Count -eq 1 -and $l[0].StartsWith('[!] ') -and $l[0] -match 'Catalog Question' -and
            $l[0].Contains($CatalogQ) -and @($c.Suggestion.flags)[0].source -eq 'catalog') ($l -join ' | ')
}

Check 'the Authored near-duplicate shows a warning line naming the Authored Question' {
    $c = $cards[1]; $l = @(FlagLines $c)
    Expect ($c.Flags.Visibility -eq 'Visible' -and $l.Count -eq 1 -and $l[0] -match 'Authored Question' -and $l[0].Contains($AuthoredQ)) ($l -join ' | ')
}

Check 'the risky Suggestion shows the topic hit' {
    $c = $cards[2]; $l = @(FlagLines $c)
    Expect ($c.Flags.Visibility -eq 'Visible' -and $l.Count -eq 1 -and $l[0] -match 'family or marital status' -and $l[0] -match 'protected') ($l -join ' | ')
}

Check 'the clean Suggestion has no flag line' {
    $c = $cards[3]
    $n = @($c.Suggestion.flags).Count
    Expect ($c.Flags.Visibility -eq 'Collapsed' -and $n -eq 0) ("vis={0} n={1} type={2}" -f $c.Flags.Visibility, $n, $(if ($null -ne $c.Suggestion.flags) { $c.Suggestion.flags.GetType().Name }))
}

Check 'the flag line uses the theme''s Caption style and warning brush' {
    $tb = $cards[2].Flags.Children[0]
    Expect ($tb.Style -eq $u.Window.FindResource('Caption') -and $tb.Foreground -eq $u.Window.FindResource('OrangeWarn')) 'not themed'
}

Check 'a flagged Suggestion can still be edited and accepted; its flags travel with the Authored Question' {
    $c = $cards[1]
    $c.Probe.Text = 'Describe a time you rebuilt a report your team had stopped using.'
    Click $c.Accept
    $aq = @($data.AuthoredQuestions) | Where-Object { $_.probe -eq 'Describe a time you rebuilt a report your team had stopped using.' }
    Expect ($aq -and $c.State.Text -match 'Accepted' -and @($aq.suggestion.flags)[0].kind -eq 'duplicate') ("aq={0} state={1}" -f [bool]$aq, $c.State.Text)
}

Check 'a flagged Suggestion can still be rejected' {
    $c = $cards[2]
    $before = @($data.AuthoredQuestions).Count
    Click $c.Reject
    Expect ($u.Cards.Count -eq 3 -and @($data.AuthoredQuestions).Count -eq $before) ("cards={0}" -f $u.Cards.Count)
}

Check 'the checks make no extra AI call' {
    $n = [int](Invoke-RestMethod "$fakeBase/fake/count?model=gen-flagged")
    Expect ($n -eq 1) "calls=$n"
}

} finally {
    if ($fake) { Stop-Process -Id $fake.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $tmpData -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($Script:Failures) { Write-Host ("{0} flag check(s) FAILED." -f $Script:Failures) -ForegroundColor Red; exit 1 }
Write-Host 'Flag checks complete: all passed.'
exit 0
