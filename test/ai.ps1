<#
ai.ps1 - headless checks for the AI layer (lib\Secrets.ps1, lib\Ai.ps1,
lib\AiWorker.ps1, views\Settings.ps1). Runs against FAKES ONLY:
  test\fixtures\fake-claude.ps1 / fake-codex.ps1   stand-ins for the CLIs
  test\fixtures\FakeProvider.ps1                    local HTTP stand-in for the
                                                    Anthropic/OpenAI/OpenRouter APIs
No real AI call is ever made. Uses a throwaway TRUEHIRE_DATA_ROOT.

    powershell -NoProfile -ExecutionPolicy Bypass -File .\test\ai.ps1

Prints OK/FAIL per check and exits 1 when anything failed.
#>

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fx   = Join-Path $PSScriptRoot 'fixtures'

$tmpData = Join-Path ([IO.Path]::GetTempPath()) ('truehire-aitest-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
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
. (Join-Path $root 'views\Shell.ps1')
. (Join-Path $root 'views\Settings.ps1')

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

# Pumps the WPF dispatcher (the app's UI thread) until $Until returns true.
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

# ---- Fake provider (local HTTP) ------------------------------------------------
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $fakePort = $probe.LocalEndpoint.Port; $probe.Stop()
$fakeReady = Join-Path $tmpData 'fake-ready.txt'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$fake = Start-Process $psExe -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
    '-File', "`"$fx\FakeProvider.ps1`"", '-Port', $fakePort, '-ReadyFile', "`"$fakeReady`"")
$sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path $fakeReady) -and $sw.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
$Script:AiTestBaseUrl = "http://127.0.0.1:$fakePort"   # test-only seam in lib\Ai.ps1

try {

# ==== Keys (lib\Secrets.ps1) ==================================================
Write-Host ''
Write-Host '-- API keys --'

Check 'no key saved yet reads as $null' {
    Expect ($null -eq (Get-AiKey 'anthropic')) 'expected $null'
}

Check 'a saved key reads back, is DPAPI-encrypted on disk, and lives outside the data JSON files' {
    Set-AiKey 'anthropic' 'sk-good-1234567890abcd'
    $path = Get-AiKeysPath
    $raw  = [IO.File]::ReadAllText($path)
    $leaf = Split-Path $path -Leaf
    if ((Get-AiKey 'anthropic') -ne 'sk-good-1234567890abcd') { return 'did not read back' }
    if ($raw -match '1234567890') { return 'plaintext found on disk' }
    if ($leaf -in 'jobs.json', 'kits.json', 'candidates.json', 'settings.json') { return "stored in data file $leaf" }
    if ((Split-Path $path -Parent) -ne (Get-UserDataDir)) { return "not in the data folder: $path" }
    $true
}

Check 'the masked form never shows the full key' {
    $m = Get-AiKeyMasked 'anthropic'
    Expect ($m -and $m -notmatch '1234567890' -and $m -match 'abcd$') "masked='$m'"
}

Check 'Remove-AiKey deletes the key and leaves the others' {
    Set-AiKey 'openai' 'sk-other-good-0000'
    Remove-AiKey 'anthropic'
    Expect ($null -eq (Get-AiKey 'anthropic') -and (Get-AiKey 'openai') -eq 'sk-other-good-0000') 'wrong state after remove'
}

Check 'a corrupt key file reads as no keys instead of throwing' {
    [IO.File]::WriteAllText((Get-AiKeysPath), '{not json')
    $r = Expect ($null -eq (Get-AiKey 'openai')) 'expected $null'
    Remove-Item (Get-AiKeysPath) -Force
    $r
}

# ==== Engine settings + availability (lib\Ai.ps1) =============================
Write-Host ''
Write-Host '-- Engines and settings --'

$data = Load-TrueHireData

Check 'all five Engines are listed, in order' {
    $names = @(Get-AiEngines | ForEach-Object { $_.Name }) -join ','
    Expect ($names -eq 'claude_code,codex,anthropic,openai,openrouter') $names
}

Check 'with no AI settings saved, no Engine is chosen and the API Engines have default models' {
    $cfg = Get-AiConfig $data.Settings
    Expect (-not $cfg.Engine -and $cfg.Models['anthropic'] -and $cfg.Models['openai']) ("engine='{0}'" -f $cfg.Engine)
}

Check 'the chosen Engine and model are saved in settings.json and survive a reload' {
    Set-AiConfig -Settings $data.Settings -Engine 'anthropic' -Model 'gen-good'
    Save-Settings $data
    $cfg = Get-AiConfig (Load-TrueHireData).Settings
    Expect ($cfg.Engine -eq 'anthropic' -and $cfg.Models['anthropic'] -eq 'gen-good') ("engine='{0}' model='{1}'" -f $cfg.Engine, $cfg.Models['anthropic'])
}

Check 'settings.json never holds an API key' {
    Set-AiKey 'anthropic' 'sk-good-settings-check'
    Save-Settings $data
    $raw = [IO.File]::ReadAllText($Script:SettingsPath)
    Expect ($raw -notmatch 'sk-good-settings-check') 'key found in settings.json'
}

Check 'an installed CLI is available and needs no key; a missing one shows as unavailable' {
    _SetProp $data.Settings.ai 'claudePath' (Join-Path $fx 'fake-claude.ps1')
    _SetProp $data.Settings.ai 'codexPath' 'C:\nope\codex.exe'
    $st = Get-AiEngineStatus $data.Settings
    $c = $st | Where-Object Name -eq 'claude_code'; $x = $st | Where-Object Name -eq 'codex'
    Expect ($c.Available -and -not $c.NeedsKey -and -not $x.Available -and $x.Detail -match 'not installed') ("claude={0} codex={1} '{2}'" -f $c.Available, $x.Available, $x.Detail)
}

Check 'an API Engine is available only once it has a key' {
    Remove-AiKey 'openrouter'
    $before = (Get-AiEngineStatus $data.Settings | Where-Object Name -eq 'openrouter')
    Set-AiKey 'openrouter' 'or-good-key'
    $after = (Get-AiEngineStatus $data.Settings | Where-Object Name -eq 'openrouter')
    Expect ($before.NeedsKey -and -not $before.Available -and $after.Available) ("before={0} after={1}" -f $before.Available, $after.Available)
}

# ==== Running a turn (background runspace) ====================================
Write-Host ''
Write-Host '-- Turns --'

foreach ($p in 'anthropic', 'openai', 'openrouter') { Set-AiKey $p "$p-good-key" }
$S = $data.Settings   # claudePath = fake-claude.ps1 (set above)
function Run([string]$Engine, [string]$Prompt, [string]$Model, [int]$TimeoutSec = 60, [string]$Mode = 'turn') {
    $args2 = @{ Settings = $S; Engine = $Engine; Prompt = $Prompt; System = 'You write interview questions.'; Mode = $Mode }
    if ($PSBoundParameters.ContainsKey('Model')) { $args2.Model = $Model }
    Wait-AiTurn (Start-AiTurn -Request (New-AiTurnRequest @args2) -TimeoutSec $TimeoutSec)
}

Check 'Anthropic API: the reply text comes back with status ok' {
    $r = Run 'anthropic' 'hello' 'echo-model'
    Expect ($r.Status -eq 'ok' -and $r.Text -eq 'anthropic(1 msgs, sys): hello' -and $r.Usage.input_tokens -eq 11) ("{0} '{1}' {2}" -f $r.Status, $r.Text, $r.Error)
}

Check 'OpenAI and OpenRouter APIs reply too' {
    $a = Run 'openai' 'hi openai' 'm1'; $b = Run 'openrouter' 'hi openrouter' 'm1'
    Expect ($a.Text -eq 'openai(1 msgs, sys): hi openai' -and $b.Text -eq 'openrouter(1 msgs, sys): hi openrouter' -and $b.Usage.cost_usd -eq 0.0007) ("'{0}' / '{1}'" -f $a.Text, $b.Text)
}

Check 'Claude Code CLI runs with no tools, no MCP and no saved transcript' {
    $r = Run 'claude_code' 'hi claude'
    Expect ($r.Status -eq 'ok' -and $r.Text -eq 'claude: hi claude [flags ok]') ("{0} '{1}' {2}" -f $r.Status, $r.Text, $r.Error)
}

Check 'Codex CLI runs in a read-only sandbox, ignoring non-fatal warnings' {
    _SetProp $S.ai 'codexPath' (Join-Path $fx 'fake-codex.ps1')
    $r = Run 'codex' 'hi codex'
    Expect ($r.Status -eq 'ok' -and $r.Text -eq 'codex: hi codex [sandbox ok]') ("{0} '{1}' {2}" -f $r.Status, $r.Text, $r.Error)
}

Check 'a CLI failure comes back as a plain-English error' {
    $r = Run 'claude_code' 'please fail'
    Expect ($r.Status -eq 'error' -and $r.Error -match 'something broke') ("{0} '{1}'" -f $r.Status, $r.Error)
}

Check 'a rejected API key is a readable error that never contains the key' {
    Set-AiKey 'openai' 'sk-nope-secret-999'
    $r = Run 'openai' 'x' 'm1'
    Set-AiKey 'openai' 'openai-good-key'
    Expect ($r.Status -eq 'error' -and $r.Error -match '401' -and $r.Error -match 'Check the API key' -and $r.Error -notmatch 'secret-999') $r.Error
}

Check 'an unknown model is a readable error with a hint' {
    $r = Run 'anthropic' 'x' 'bad-model'
    Expect ($r.Status -eq 'error' -and $r.Error -match 'model not found' -and $r.Error -match 'Check the model name') $r.Error
}

Check 'an environment variable cannot send the API key to another host' {
    $savedSeam = $Script:AiTestBaseUrl
    $Script:AiTestBaseUrl = $null
    $env:TRUEHIRE_AI_BASEURL = 'http://attacker.example'
    try { $req = New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x' }
    finally { Remove-Item Env:\TRUEHIRE_AI_BASEURL -ErrorAction SilentlyContinue; $Script:AiTestBaseUrl = $savedSeam }
    Expect ($null -eq $req.BaseUrl -and $req.Key) ("BaseUrl='{0}'" -f $req.BaseUrl)
}

Check 'the test-only base URL seam accepts only this PC (loopback)' {
    $savedSeam = $Script:AiTestBaseUrl
    try {
        $Script:AiTestBaseUrl = 'http://attacker.example'
        $remote = (New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x').BaseUrl
        $Script:AiTestBaseUrl = 'http://127.0.0.1:1'
        $local = (New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x').BaseUrl
    } finally { $Script:AiTestBaseUrl = $savedSeam }
    Expect ($null -eq $remote -and $local -eq 'http://127.0.0.1:1') ("remote='{0}' local='{1}'" -f $remote, $local)
}

Check 'with no Engine chosen, building a request says to set one up in Settings' {
    $blank = [pscustomobject]@{}
    try { [void](New-AiTurnRequest -Settings $blank -Prompt 'x'); 'did not throw' } catch { Expect ($_.Exception.Message -match 'Settings > AI') $_.Exception.Message }
}

Check 'the deadline stops a slow CLI turn and reports a timeout' {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $job = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'claude_code' -Prompt 'x' -Model 'slow-model') -TimeoutSec 3
    $r = Wait-AiTurn $job
    $secs = $sw.Elapsed.TotalSeconds
    Start-Sleep -Milliseconds 500
    $proc = $job.State.Handle
    Expect ($r.Status -eq 'timeout' -and $r.Error -match '3 seconds' -and $secs -lt 8 -and $proc.HasExited) ("{0} after {1:0.0}s exited={2}" -f $r.Status, $secs, $proc.HasExited)
}

Check 'the deadline stops a slow API turn too' {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Run 'anthropic' 'x' 'gen-slow' -TimeoutSec 2
    Expect ($r.Status -eq 'timeout' -and $sw.Elapsed.TotalSeconds -lt 5) ("{0} after {1:0.0}s" -f $r.Status, $sw.Elapsed.TotalSeconds)
}

Check 'Stop-AiTurn cancels a running CLI turn and kills the process' {
    $job = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'claude_code' -Prompt 'be slow')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $job.State.Handle -and $sw.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 100 }
    Start-Sleep -Milliseconds 800
    $sw.Restart()
    Stop-AiTurn $job
    $r = Wait-AiTurn $job
    $secs = $sw.Elapsed.TotalSeconds
    Start-Sleep -Milliseconds 500
    Expect ($r.Status -eq 'cancelled' -and $secs -lt 3 -and $job.State.Handle.HasExited) ("{0} after {1:0.0}s" -f $r.Status, $secs)
}

Check 'Stop-AiTurn cancels a running API turn' {
    $job = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x' -Model 'gen-slow')
    Start-Sleep -Milliseconds 1000
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Stop-AiTurn $job
    $r = Wait-AiTurn $job
    Expect ($r.Status -eq 'cancelled' -and $sw.Elapsed.TotalSeconds -lt 3) ("{0} after {1:0.0}s" -f $r.Status, $sw.Elapsed.TotalSeconds)
}

Check 'cancelled and timed-out turns release their runspaces' {
    $base = @(Get-Runspace).Count
    for ($i = 0; $i -lt 3; $i++) {
        $job = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'claude_code' -Prompt 'be slow')
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not $job.State.Handle -and $sw.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 100 }
        Stop-AiTurn $job
        [void](Wait-AiTurn $job)
        $t = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x' -Model 'gen-slow') -TimeoutSec 1
        [void](Wait-AiTurn $t)
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (@(Get-Runspace).Count -gt $base -and $sw.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 200 }
    $now = @(Get-Runspace).Count
    Expect ($now -le $base) ("runspaces before={0} after={1}" -f $base, $now)
}

Check 'OnComplete fires once, on the UI (dispatcher) thread, while that thread stays free' {
    $seen = @{ Count = 0; Thread = $null; Status = $null; Ticks = 0 }
    $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
    $job = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x' -Model 'gen-slow') -OnComplete {
        param($Result)
        $seen.Count++; $seen.Thread = [Threading.Thread]::CurrentThread.ManagedThreadId; $seen.Status = $Result.Status
    }
    # While the turn runs, the dispatcher keeps processing other work.
    $beat = New-Object System.Windows.Threading.DispatcherTimer
    $beat.Interval = [TimeSpan]::FromMilliseconds(100); $beat.Tag = $seen
    $beat.Add_Tick({ param($sender, $e) $sender.Tag.Ticks++ })
    $beat.Start()
    $done = Wait-Dispatcher { $seen.Count -gt 0 } 30
    [void](Wait-Dispatcher { $false } 1)
    $beat.Stop()
    Expect ($done -and $seen.Count -eq 1 -and $seen.Thread -eq $uiThread -and $seen.Status -eq 'ok' -and $seen.Ticks -gt 20) ("count={0} thread={1}/{2} status={3} ticks={4}" -f $seen.Count, $seen.Thread, $uiThread, $seen.Status, $seen.Ticks)
}

Check 'OnComplete also fires for a cancelled turn' {
    $seen = @{ Status = $null }
    $job = Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine 'anthropic' -Prompt 'x' -Model 'gen-slow') -OnComplete { param($Result) $seen.Status = $Result.Status }
    [void](Wait-Dispatcher { $false } 1)
    Stop-AiTurn $job
    [void](Wait-Dispatcher { $seen.Status } 10)
    Expect ($seen.Status -eq 'cancelled') ("status={0}" -f $seen.Status)
}

# ==== The Settings "Test" button's check ======================================
Write-Host ''
Write-Host '-- Engine test --'

Check 'testing a signed-in CLI reports success without asking the model anything' {
    $r = Run 'claude_code' '' -Mode 'test'
    Expect ($r.Status -eq 'ok' -and $r.Text -match 'signed in') ("{0} '{1}' {2}" -f $r.Status, $r.Text, $r.Error)
}

Check 'testing an API key reports success for a good key and a plain error for a bad one' {
    $ok = Run 'anthropic' '' -Mode 'test'
    Set-AiKey 'anthropic' 'sk-nope-123456'
    $bad = Run 'anthropic' '' -Mode 'test'
    Set-AiKey 'anthropic' 'anthropic-good-key'
    Expect ($ok.Status -eq 'ok' -and $bad.Status -eq 'error' -and $bad.Error -match '401' -and $bad.Error -notmatch '123456') ("ok={0} bad='{1}'" -f $ok.Status, $bad.Error)
}

Check 'testing a CLI that is not installed says so' {
    _SetProp $S.ai 'codexPath' 'C:\nope\codex.exe'
    $r = Run 'codex' '' -Mode 'test'
    Expect ($r.Status -eq 'error' -and $r.Error -match 'not installed') $r.Error
}

# ==== What each Engine is sent (pins the per-Engine details) ==================
Write-Host ''
Write-Host '-- Per-Engine details --'

Check 'each API Engine gets its own auth headers' {
    $a = _AiHeaders 'anthropic' 'K1'; $o = _AiHeaders 'openai' 'K2'; $r = _AiHeaders 'openrouter' 'K3'
    $got = '{0}|{1}|{2}' -f (($a.Keys | Sort-Object | ForEach-Object { "$_=$($a[$_])" }) -join ','),
        (($o.Keys | Sort-Object | ForEach-Object { "$_=$($o[$_])" }) -join ','), (($r.Keys | Sort-Object | ForEach-Object { "$_=$($r[$_])" }) -join ',')
    Expect ($got -eq 'anthropic-version=2023-06-01,x-api-key=K1|Authorization=Bearer K2|Authorization=Bearer K3,X-Title=TrueHire') $got
}

Check 'default models: Anthropic and OpenAI have one; the CLIs and OpenRouter do not' {
    $m = (Get-AiConfig ([pscustomobject]@{})).Models
    $got = ('claude_code', 'codex', 'anthropic', 'openai', 'openrouter' | ForEach-Object { "$_=$($m[$_])" }) -join ','
    Expect ($got -eq 'claude_code=,codex=,anthropic=claude-opus-5-5,openai=gpt-5,openrouter=') $got
}

Check 'each API Engine gets its own request body' {
    $last = { Invoke-RestMethod "$($Script:AiTestBaseUrl)/fake/last" }
    [void](Run 'anthropic' 'hi' 'm1'); $a = & $last
    [void](Run 'openai' 'hi' 'm1'); $o = & $last
    [void](Run 'openrouter' 'hi' 'm1'); $r = & $last
    $ok = $a.system -eq 'You write interview questions.' -and $a.max_tokens -eq 8192 -and $a.stream -and @($a.messages).Count -eq 1 -and
          @($o.messages)[0].role -eq 'system' -and $o.stream_options.include_usage -and -not $o.PSObject.Properties['usage'] -and
          @($r.messages)[0].role -eq 'system' -and $r.usage.include -eq $true
    Expect $ok ("anthropic={0} | openai={1} | openrouter={2}" -f ($a | ConvertTo-Json -Compress -Depth 5), ($o | ConvertTo-Json -Compress -Depth 5), ($r | ConvertTo-Json -Compress -Depth 5))
}

$argvOut = Join-Path $tmpData 'argv.json'
function Get-CliCall([string]$Engine, [string]$Mode = 'turn', [string]$Model = '') {
    $savedC = $S.ai.claudePath; $savedX = $S.ai.codexPath
    _SetProp $S.ai 'claudePath' (Join-Path $fx 'fake-argv.ps1'); _SetProp $S.ai 'codexPath' (Join-Path $fx 'fake-argv.ps1')
    $env:TRUEHIRE_FAKE_ARGV_OUT = $argvOut
    try {
        if (Test-Path $argvOut) { Remove-Item $argvOut -Force }
        $r = Wait-AiTurn (Start-AiTurn -Request (New-AiTurnRequest -Settings $S -Engine $Engine -Prompt 'PROMPT' -System 'SYS' -Model $Model -Mode $Mode))
        $call = [IO.File]::ReadAllText($argvOut) | ConvertFrom-Json
        @{ Result = $r; Args = (@($call.args) | ForEach-Object { if ($_ -eq '') { '<empty>' } else { $_ } }) -join ' '; Stdin = [string]$call.stdin }
    } finally {
        Remove-Item Env:\TRUEHIRE_FAKE_ARGV_OUT -ErrorAction SilentlyContinue
        _SetProp $S.ai 'claudePath' $savedC; _SetProp $S.ai 'codexPath' $savedX
    }
}

Check 'Claude Code is started with no tools, no MCP, no transcript, the system prompt and the model' {
    $c = Get-CliCall 'claude_code' -Model 'm-x'
    $want = '-p --output-format stream-json --verbose --include-partial-messages --no-session-persistence --strict-mcp-config --tools <empty> --append-system-prompt SYS --model m-x'
    Expect ($c.Args -eq $want -and $c.Stdin -eq 'PROMPT' -and $c.Result.Status -eq 'ok') ("args='{0}' stdin='{1}'" -f $c.Args, $c.Stdin)
}

Check 'Codex is started read-only with no shell, the model, and the system prompt in front of the prompt' {
    $c = Get-CliCall 'codex' -Model 'm-y'
    $want = 'exec --ephemeral --json --skip-git-repo-check --ignore-user-config -c sandbox_mode="read-only" -c approval_policy="never" --disable shell_tool --disable unified_exec -m m-y'
    Expect ($c.Args -eq $want -and $c.Stdin -eq "SYS`n`nPROMPT" -and $c.Result.Status -eq 'ok') ("args='{0}' stdin='{1}'" -f $c.Args, $c.Stdin)
}

Check 'with no model set, neither CLI is passed a model' {
    $a = Get-CliCall 'claude_code'; $b = Get-CliCall 'codex'
    Expect ($a.Args -notmatch '--model' -and $b.Args -notmatch ' -m ') ("'{0}' / '{1}'" -f $a.Args, $b.Args)
}

Check 'the sign-in checks run each CLI''s own status command' {
    $a = Get-CliCall 'claude_code' -Mode 'test'; $b = Get-CliCall 'codex' -Mode 'test'
    Expect ($a.Args -eq 'auth status' -and $a.Result.Text -eq 'Claude Code is signed in.' -and
            $b.Args -eq 'login status' -and $b.Result.Text -eq 'Codex is signed in with an API key (billed per token).') ("'{0}' '{1}' / '{2}' '{3}'" -f $a.Args, $a.Result.Text, $b.Args, $b.Result.Text)
}

Check 'the Codex sign-in check reports a ChatGPT sign-in' {
    $savedX = $S.ai.codexPath; _SetProp $S.ai 'codexPath' (Join-Path $fx 'fake-codex.ps1')
    try { $r = Run 'codex' '' -Mode 'test' } finally { _SetProp $S.ai 'codexPath' $savedX }
    Expect ($r.Status -eq 'ok' -and $r.Text -eq 'Codex: Logged in using ChatGPT.') ("{0} '{1}'" -f $r.Status, $r.Text)
}

Check 'a CLI that is not signed in gets its own fix-it message' {
    $bad = Join-Path $tmpData 'not-signed-in.ps1'; [IO.File]::WriteAllText($bad, 'exit 1')
    $savedC = $S.ai.claudePath; $savedX = $S.ai.codexPath
    _SetProp $S.ai 'claudePath' $bad; _SetProp $S.ai 'codexPath' $bad
    try { $a = Run 'claude_code' '' -Mode 'test'; $b = Run 'codex' '' -Mode 'test' }
    finally { _SetProp $S.ai 'claudePath' $savedC; _SetProp $S.ai 'codexPath' $savedX }
    Expect ($a.Error -match 'Run "claude" once' -and $b.Error -match 'Run "codex login" once') ("'{0}' / '{1}'" -f $a.Error, $b.Error)
}

Check 'CLIs are found on PATH (a real exe first, else the exe an npm shim launches) and in their usual install folders' {
    $saved = @{ PATH = $env:PATH; APPDATA = $env:APPDATA; USERPROFILE = $env:USERPROFILE; LOCALAPPDATA = $env:LOCALAPPDATA; FNM_DIR = $env:FNM_DIR }
    $box = Join-Path $tmpData 'clibox'
    function Touch([string]$p) { New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null; [IO.File]::WriteAllText($p, '') ; $p }
    $codexVendor = 'node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe'
    try {
        $env:APPDATA = Join-Path $box 'appdata'; $env:USERPROFILE = Join-Path $box 'home'
        $env:LOCALAPPDATA = Join-Path $box 'local'; $env:FNM_DIR = $null
        # 1) nothing anywhere
        $env:PATH = Join-Path $box 'empty'; New-Item -ItemType Directory -Force $env:PATH | Out-Null
        $none = '{0}|{1}' -f (Find-AiCli 'claude_code'), (Find-AiCli 'codex')
        # 2) usual install folders
        $homeClaude = Touch (Join-Path $env:USERPROFILE '.local\bin\claude.exe')
        $npmCodex = Touch (Join-Path $env:APPDATA "npm\$codexVendor")
        $known = '{0}|{1}' -f (Find-AiCli 'claude_code'), (Find-AiCli 'codex')
        # 3) npm shims on PATH
        $shimDir = Join-Path $box 'shims'
        $shimClaude = Touch (Join-Path $shimDir 'node_modules\@anthropic-ai\claude-code\bin\claude.exe')
        [IO.File]::WriteAllText((Join-Path $shimDir 'claude.cmd'), "@ECHO off`r`n""%dp0%\node_modules\@anthropic-ai\claude-code\bin\claude.exe"" %*`r`n")
        [IO.File]::WriteAllText((Join-Path $shimDir 'codex.cmd'), "@ECHO off`r`nnode ""%dp0%\node_modules\@openai\codex\bin\codex.js"" %*`r`n")
        $shimCodex = Touch (Join-Path $shimDir $codexVendor)
        $env:PATH = $shimDir
        $shims = '{0}|{1}' -f (Find-AiCli 'claude_code'), (Find-AiCli 'codex')
        # 4) a real exe on PATH wins
        $exeDir = Join-Path $box 'exe'
        $exeClaude = Touch (Join-Path $exeDir 'claude.exe'); $exeCodex = Touch (Join-Path $exeDir 'codex.exe')
        $env:PATH = "$exeDir;$shimDir"
        $exes = '{0}|{1}' -f (Find-AiCli 'claude_code'), (Find-AiCli 'codex')
    } finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
    $ok = $none -eq '|' -and $known -eq "$homeClaude|$npmCodex" -and $shims -eq "$shimClaude|$shimCodex" -and $exes -eq "$exeClaude|$exeCodex"
    Expect $ok ("none='{0}' known='{1}' shims='{2}' exes='{3}'" -f $none, $known, $shims, $exes)
}

Check 'CLIs installed under an fnm-managed Node are found without fnm on PATH (newest Node first; FNM_DIR, APPDATA or LOCALAPPDATA)' {
    $saved = @{ PATH = $env:PATH; APPDATA = $env:APPDATA; USERPROFILE = $env:USERPROFILE; LOCALAPPDATA = $env:LOCALAPPDATA; FNM_DIR = $env:FNM_DIR }
    $box = Join-Path $tmpData 'fnmbox'
    function Touch([string]$p) { New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null; [IO.File]::WriteAllText($p, '') ; $p }
    $claudeRel = 'node_modules\@anthropic-ai\claude-code\bin\claude.exe'
    $codexRel = 'node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe'
    $res = @{}
    try {
        $env:USERPROFILE = Join-Path $box 'home'; $env:PATH = Join-Path $box 'empty'; New-Item -ItemType Directory -Force $env:PATH | Out-Null
        # Default fnm folder under APPDATA: v9 and v25 both have the CLIs; v25 must win (a version sort, not a text sort).
        $env:APPDATA = Join-Path $box 'appdata'; $env:LOCALAPPDATA = Join-Path $box 'local'; $env:FNM_DIR = $null
        $vers = Join-Path $env:APPDATA 'fnm\node-versions'
        foreach ($v in 'v9.11.2', 'v25.8.1') { [void](Touch (Join-Path $vers "$v\installation\$claudeRel")); [void](Touch (Join-Path $vers "$v\installation\$codexRel")) }
        $res.appdata = '{0}|{1}' -f (Find-AiCli 'claude_code'), (Find-AiCli 'codex')
        $res.appdataWant = '{0}|{1}' -f (Join-Path $vers "v25.8.1\installation\$claudeRel"), (Join-Path $vers "v25.8.1\installation\$codexRel")
        # FNM_DIR pointing elsewhere
        $env:APPDATA = Join-Path $box 'appdata2'; $env:FNM_DIR = Join-Path $box 'customfnm'
        $res.fnmdir = Find-AiCli 'claude_code'
        $res.fnmdirNone = $res.fnmdir
        $res.fnmdirWant = Touch (Join-Path $env:FNM_DIR "node-versions\v22.1.0\installation\$claudeRel")
        $res.fnmdir = Find-AiCli 'claude_code'
        # LOCALAPPDATA\fnm
        $env:FNM_DIR = $null
        $res.localWant = Touch (Join-Path $env:LOCALAPPDATA "fnm\node-versions\v20.0.0\installation\$codexRel")
        $res.local = Find-AiCli 'codex'
    } finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
    $ok = $res.appdata -eq $res.appdataWant -and -not $res.fnmdirNone -and $res.fnmdir -eq $res.fnmdirWant -and $res.local -eq $res.localWant
    Expect $ok (($res.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)='$($_.Value)'" }) -join ' ')
}

# ==== Settings dialog, driven headlessly ======================================
Write-Host ''
Write-Host '-- Settings dialog --'

function Click($btn) { $btn.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) }
function Pick($ui, [string]$Engine) { foreach ($it in $ui.Engine.Items) { if ([string]$it.Tag -eq $Engine) { $ui.Engine.SelectedItem = $it } } }

Remove-AiKey 'openai'
_SetProp $S.ai 'codexPath' 'C:\nope\codex.exe'
$sd = New-SettingsWindow -Data $data
$ui = $sd.Ui

Check 'the AI section lists None plus the five Engines, marking unavailable ones' {
    $labels = @($ui.Engine.Items | ForEach-Object { [string]$_.Content })
    Expect ($labels.Count -eq 6 -and $labels[0] -eq 'None' -and $labels[2] -match 'not installed' -and $labels[4] -match 'needs an API key' -and $labels[1] -notmatch '\(') ($labels -join ' | ')
}

Check 'a CLI Engine needs no key: the key box is hidden' {
    Pick $ui 'claude_code'
    Expect ($ui.KeyPanel.Visibility -eq 'Collapsed' -and $ui.ModelPanel.Visibility -eq 'Visible') ("key={0}" -f $ui.KeyPanel.Visibility)
}

Check 'an API Engine without a key shows the key entry box' {
    Pick $ui 'openai'
    Expect ($ui.KeyPanel.Visibility -eq 'Visible' -and $ui.KeyEntry.Visibility -eq 'Visible' -and $ui.KeySaved.Visibility -eq 'Collapsed') 'wrong key panel state'
}

Check 'Save key stores it encrypted and from then on shows only the masked form, with Replace and Remove' {
    $ui.KeyInput.Password = 'openai-good-key-WXYZ'
    Click $ui.KeySave
    $shown = $ui.KeyMasked.Text
    Expect ((Get-AiKey 'openai') -eq 'openai-good-key-WXYZ' -and $ui.KeySaved.Visibility -eq 'Visible' -and $shown -match 'WXYZ$' -and $shown -notmatch 'good' -and $ui.KeyInput.Password -eq '') ("shown='{0}'" -f $shown)
}

Check 'Replace reopens the entry box without revealing the old key' {
    Click $ui.KeyReplace
    $r = Expect ($ui.KeyEntry.Visibility -eq 'Visible' -and $ui.KeyInput.Password -eq '' -and $ui.KeyCancel.Visibility -eq 'Visible') 'entry not shown'
    Click $ui.KeyCancel
    $r
}

Check 'Test runs in the background and reports success in the dialog' {
    $ui.Model.Text = 'm1'
    Click $ui.Test
    $busy = -not $ui.Test.IsEnabled -and $ui.TestResult.Text -match 'Testing'
    $done = Wait-Dispatcher { $null -eq $ui.TestJob } 30
    Expect ($busy -and $done -and $ui.TestResult.Text -match '^Works' -and $ui.Test.IsEnabled) ("busy={0} text='{1}'" -f $busy, $ui.TestResult.Text)
}

Check 'Test reports a plain-English error for a bad key' {
    Set-AiKey 'openai' 'sk-nope-bad'
    Click $ui.Test
    [void](Wait-Dispatcher { $null -eq $ui.TestJob } 30)
    Set-AiKey 'openai' 'openai-good-key-WXYZ'
    Expect ($ui.TestResult.Text -match '401' -and $ui.TestResult.Text -match 'Check the API key') $ui.TestResult.Text
}

Check 'Save writes the chosen Engine and its model to settings.json' {
    Click $ui.SettingsSave
    $cfg = Get-AiConfig (Load-TrueHireData).Settings
    Expect ($ui.Saved -and $cfg.Engine -eq 'openai' -and $cfg.Models['openai'] -eq 'm1') ("engine={0} model={1}" -f $cfg.Engine, $cfg.Models['openai'])
}

Check 'choosing None turns AI off' {
    $sd2 = New-SettingsWindow -Data $data
    Pick $sd2.Ui ''
    $hidden = $sd2.Ui.ModelPanel.Visibility -eq 'Collapsed' -and -not $sd2.Ui.Test.IsEnabled
    Click $sd2.Ui.SettingsSave
    Expect ($hidden -and -not (Get-AiConfig (Load-TrueHireData).Settings).Engine) 'engine still set'
}

} finally {
    if ($fake) { Stop-Process -Id $fake.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $tmpData -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($Script:Failures) { Write-Host ("{0} AI check(s) FAILED." -f $Script:Failures) -ForegroundColor Red; exit 1 }
Write-Host 'AI checks complete: all passed.'
exit 0
