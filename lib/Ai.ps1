<#
Ai.ps1 - the AI layer the app calls. See docs/adr/0001 and 0002.

  Engines          Get-AiEngines, Get-AiEngineStatus (installed CLIs / saved keys)
  Settings         Get-AiConfig / Set-AiConfig over $Data.Settings.ai (settings.json).
                   API keys are NOT here: lib\Secrets.ps1 (DPAPI, ai-keys.json).
  Running a turn   New-AiTurnRequest -> Start-AiTurn -> (OnComplete on the UI thread)
                   Stop-AiTurn cancels; Wait-AiTurn blocks (tests / no dispatcher).

A turn runs in its own background runspace, so the WPF window never freezes.
Start-AiTurn returns a job at once. When -OnComplete is given, a
DispatcherTimer on the calling (UI) thread polls the job and calls
OnComplete with the result (and -Context) ON THE UI THREAD, so the handler may touch
controls directly. Every turn stops at -TimeoutSec (default 120) and can be
cancelled with Stop-AiTurn; either way OnComplete still fires, once.

Result: [pscustomobject]@{ Status = 'ok'|'error'|'timeout'|'cancelled'; Text; Error; Model; Usage; Engine }
Error is plain English and never contains an API key.

The code that talks to the Engines is lib\AiWorker.ps1; its text is loaded
into each runspace. Tests point the API Engines at a local fake by setting
$Script:AiTestBaseUrl after dot-sourcing this file, and the CLIs at fake
scripts via the saved CLI paths.
#>

. (Join-Path $PSScriptRoot 'AiWorker.ps1')

$Script:AiDefaultTimeoutSec = 120

# Test-only seam: the test scripts set this to their local fake API. The app
# never sets it, nothing outside the process (no env var, no setting) can, and
# only a loopback (this PC) URL is honoured, so a decrypted key can only ever
# go to the real provider or to a fake on this machine.
$Script:AiTestBaseUrl = $null

function Get-AiEngines {
    <# The five Engines, in display order: { Name; Label; Kind = 'cli'|'api' }. #>
    foreach ($n in (Get-AiEngineNames)) {
        $d = Get-AiEngineDef $n
        [pscustomobject]@{ Name = $d.Name; Label = $d.Label; Kind = $d.Kind }
    }
}

function _AiDefaultModels {
    # Each Engine's DefaultModel. A blank CLI model means "the CLI's own default"; OpenRouter has no safe default.
    $m = @{}
    foreach ($n in (Get-AiEngineNames)) { $m[$n] = (Get-AiEngineDef $n).DefaultModel }
    $m
}

function _AiCliOverride {
    # The saved path for a CLI Engine (Get-AiConfig's key named by the Engine's PathSetting).
    param([hashtable]$Config, [string]$Engine)
    $Config[(Get-AiEngineDef $Engine).PathSetting]
}

function Get-AiConfig {
    <#
    The AI settings with defaults filled in:
      @{ Engine = '' (none chosen) | engine name; Models = @{ engine = model }; ClaudePath; CodexPath }
    Reads $Settings.ai; tolerates $null settings and missing properties.
    #>
    param($Settings)
    $models = _AiDefaultModels
    $cfg = @{ Engine = ''; Models = $models; ClaudePath = ''; CodexPath = '' }
    $ai = if ($Settings -and (_HasProp $Settings 'ai')) { $Settings.ai } else { $null }
    if (-not $ai) { return $cfg }
    if ((_HasProp $ai 'engine') -and $ai.engine) {
        $e = [string]$ai.engine
        if (@(Get-AiEngines | Where-Object { $_.Name -eq $e }).Count) { $cfg.Engine = $e }
    }
    if ((_HasProp $ai 'models') -and $ai.models) {
        foreach ($n in @($models.Keys)) {
            if ((_HasProp $ai.models $n) -and $null -ne $ai.models.$n) { $models[$n] = [string]$ai.models.$n }
        }
    }
    if (_HasProp $ai 'claudePath') { $cfg.ClaudePath = [string]$ai.claudePath }
    if (_HasProp $ai 'codexPath')  { $cfg.CodexPath  = [string]$ai.codexPath }
    $cfg
}

function Set-AiConfig {
    <#
    Writes the chosen Engine (and, when given, its -Model, or -Models for several Engines) onto $Settings.ai.
    In-memory only: the caller persists with Save-Settings $Data.
    #>
    param([Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][AllowEmptyString()][string]$Engine, [string]$Model, [hashtable]$Models)
    if ($Engine) { [void](Get-AiEngineDef $Engine) }
    if (-not (_HasProp $Settings 'ai') -or -not $Settings.ai) { _SetProp $Settings 'ai' ([pscustomobject]@{}) }
    $ai = $Settings.ai
    _SetProp $ai 'engine' $Engine
    if (-not (_HasProp $ai 'models') -or -not $ai.models) { _SetProp $ai 'models' ([pscustomobject]@{}) }
    if ($Models) { foreach ($n in @($Models.Keys)) { [void](Get-AiEngineDef $n); _SetProp $ai.models $n ([string]$Models[$n]).Trim() } }
    if ($Engine -and $PSBoundParameters.ContainsKey('Model')) { _SetProp $ai.models $Engine ([string]$Model).Trim() }
    foreach ($p in 'claudePath', 'codexPath') { if (-not (_HasProp $ai $p)) { _SetProp $ai $p '' } }
}

function Get-AiEngineStatus {
    <#
    One row per Engine: { Name; Label; Kind; Available; NeedsKey; Detail; Path; Model; MaskedKey }.
    A CLI is Available when it is installed (sign-in is checked by the Test
    button, which starts the CLI). An API Engine is Available when a key is saved.
    Fast: never starts a CLI or makes a network call.
    #>
    param($Settings)
    $cfg = Get-AiConfig $Settings
    foreach ($e in (Get-AiEngines)) {
        $row = [ordered]@{ Name = $e.Name; Label = $e.Label; Kind = $e.Kind; Available = $false; NeedsKey = ($e.Kind -eq 'api')
            Detail = ''; Path = $null; Model = $cfg.Models[$e.Name]; MaskedKey = $null }
        if ($e.Kind -eq 'cli') {
            $path = Find-AiCli -Engine $e.Name -Override (_AiCliOverride $cfg $e.Name)
            $row.Path = $path
            $row.Available = [bool]$path
            $row.Detail = if ($path) { 'Installed. Uses your own sign-in; no key needed.' } else { 'Not installed on this PC.' }
        } else {
            $masked = Get-AiKeyMasked $e.Name
            $row.MaskedKey = $masked
            $row.Available = [bool]$masked
            $row.Detail = if ($masked) { 'API key saved.' } else { 'Needs an API key.' }
        }
        [pscustomobject]$row
    }
}

function New-AiTurnRequest {
    <#
    Builds the request a turn runs with, resolving everything on the UI thread:
    the Engine (default: the one chosen in Settings), its model, the CLI path,
    and the API key (read from DPAPI storage only here, held in memory only).
    -Mode 'test' checks the Engine (CLI sign-in status / an authenticated
    API call) without asking the model anything.
    #>
    param($Settings, [string]$Engine, [string]$Prompt = '', [string]$System = '', [ValidateSet('turn', 'test')][string]$Mode = 'turn',
        [string]$Model)
    $cfg = Get-AiConfig $Settings
    if (-not $Engine) { $Engine = $cfg.Engine }
    if (-not $Engine) { throw 'No AI engine is set up. Choose one in Settings > AI.' }
    $def = Get-AiEngineDef $Engine
    $req = @{ Mode = $Mode; Engine = $Engine; Prompt = $Prompt; System = $System
        Model = $(if ($PSBoundParameters.ContainsKey('Model')) { $Model } else { $cfg.Models[$Engine] })
        Key = $null; CliPath = $null; BaseUrl = $null; MaxTokens = 8192; WorkDir = $null }
    if ($def.Kind -eq 'cli') {
        $req.CliPath = Find-AiCli -Engine $Engine -Override (_AiCliOverride $cfg $Engine)
    } else {
        $req.Key = Get-AiKey $Engine
        $u = $null
        if ($Script:AiTestBaseUrl -and [Uri]::TryCreate([string]$Script:AiTestBaseUrl, 'Absolute', [ref]$u) -and $u.IsLoopback) {
            $req.BaseUrl = [string]$Script:AiTestBaseUrl
        }
    }
    $req
}

function _AiWorkerSource {
    # $PSScriptRoot inside a function is the folder of the file that defines it (lib\).
    [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AiWorker.ps1'))
}

function Start-AiTurn {
    <#
    Runs -Request (from New-AiTurnRequest) in a new background runspace and
    returns a job immediately. With -OnComplete { param($Result, $Context) ... }
    the result is delivered on the calling thread's WPF dispatcher; $Context is
    whatever was passed as -Context (e.g. the dialog's UI-state hashtable), so
    the handler needs no closure and no $Script: variable.
    #>
    param([Parameter(Mandatory)][hashtable]$Request, [int]$TimeoutSec = $Script:AiDefaultTimeoutSec, [scriptblock]$OnComplete, $Context)
    if (-not $TimeoutSec -or $TimeoutSec -le 0) { $TimeoutSec = 120 }
    $state = [hashtable]::Synchronized(@{ Cancel = $false; TimedOut = $false; Handle = $null })
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('AiRequest', $Request.Clone())
    $rs.SessionStateProxy.SetVariable('AiState', $state)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $script = (_AiWorkerSource) + @'

try { $r = Invoke-AiWorker -Request $AiRequest -State $AiState; @{ ok = $true; value = $r } }
catch { @{ ok = $false; error = [string]$_.Exception.Message } }
'@
    [void]$ps.AddScript($script)
    $job = [pscustomobject]@{
        Engine = $Request.Engine; PowerShell = $ps; Runspace = $rs; Async = $null; State = $state
        Clock = [Diagnostics.Stopwatch]::StartNew(); TimeoutSec = $TimeoutSec
        Result = $null; OnComplete = $OnComplete; Context = $Context; Timer = $null; Delivered = $false; Released = $false
    }
    $job.Async = $ps.BeginInvoke()
    if ($OnComplete) { $job.Timer = Start-UiPoll -Target $job -Poll 'Get-AiTurnResult' -IntervalMs 150 -Source 'Ai' }
    $job
}

function Start-UiPoll {
    <#
    Delivers a background operation's result on the UI thread. A
    DispatcherTimer on the calling thread runs `& $Poll $Target` every
    -IntervalMs; once that returns a result the timer stops and
    $Target.OnComplete($Result, $Target.Context) runs once (guarded by
    $Target.Delivered). Used by Start-AiTurn (Get-AiTurnResult) and
    Start-QuestionGeneration (Step-QuestionGeneration). Returns the timer.
    #>
    param([Parameter(Mandatory)]$Target, [Parameter(Mandatory)][string]$Poll, [int]$IntervalMs = 150, [string]$Source = 'Ai')
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($IntervalMs)
    $timer.Tag = @{ Target = $Target; Poll = $Poll; Source = $Source }
    # No .GetNewClosure() (CLAUDE.md gotcha 2): the state rides on .Tag, and
    # $Poll is a function name resolved when the timer fires.
    $timer.Add_Tick({
        param($sender, $eventArgs)
        $t = $sender.Tag
        $j = $t.Target
        $r = & $t.Poll $j
        if (-not $r) { return }
        $sender.Stop()
        if ($j.Delivered) { return }
        $j.Delivered = $true
        try { & $j.OnComplete $r $j.Context }
        catch {
            if (Get-Command Write-TrueHireLog -ErrorAction SilentlyContinue) {
                Write-TrueHireLog -Level ERROR -Source $t.Source -Message ('OnComplete handler failed: ' + $_.Exception.Message) -Exception $_.Exception
            }
        }
    })
    $timer.Start()
    $timer
}

function _AiFinish {
    param($Job, [string]$Status, [string]$Text = '', [string]$ErrorText = '', $Value)
    $Job.Clock.Stop()
    $Job.Result = [pscustomobject]@{
        Status = $Status; Text = $Text; Error = $ErrorText; Engine = $Job.Engine
        Model = $(if ($Value) { $Value.model } else { $null })
        Usage = $(if ($Value) { $Value.usage } else { $null })
    }
    $Job.Result
}

function _AiReleaseJob {
    <#
    Frees a stopped turn's PowerShell and runspace without blocking the UI
    thread: a thread-pool work item waits for the pipeline to stop (the CLI
    was killed / the HTTP request aborted by Stop-AiTurn), then disposes both.
    A PowerShell callback cannot do this - it would run on a thread with no
    runspace - so the work item is a tiny compiled helper. Safe to call twice.
    #>
    param([Parameter(Mandatory)]$Job)
    if ($Job.Released) { return }
    $Job.Released = $true
    if (-not ('TrueHire.AiRunspaceReaper' -as [type])) {
        Add-Type -TypeDefinition @'
namespace TrueHire {
    public static class AiRunspaceReaper {
        public static void Release(System.Management.Automation.PowerShell ps, System.Management.Automation.Runspaces.Runspace rs) {
            System.Threading.ThreadPool.QueueUserWorkItem(delegate {
                try { ps.Stop(); } catch { }
                try { ps.Dispose(); } catch { }
                try { rs.Dispose(); } catch { }
            });
        }
    }
}
'@
    }
    [TrueHire.AiRunspaceReaper]::Release($Job.PowerShell, $Job.Runspace)
}

function Get-AiTurnResult {
    <#
    Non-blocking. $null while the turn is running; otherwise its result.
    Enforces the deadline: past TimeoutSec the turn is stopped and reported
    as 'timeout'. A cancelled or timed-out turn reports at once; its runspace
    is stopped and disposed in the background (_AiReleaseJob).
    #>
    param([Parameter(Mandatory)]$Job)
    if ($Job.Result) { return $Job.Result }
    $st = $Job.State
    if (-not $Job.Async.IsCompleted) {
        if (-not $st.Cancel -and $Job.Clock.Elapsed.TotalSeconds -ge $Job.TimeoutSec) {
            $st.TimedOut = $true
            Stop-AiTurn $Job
        }
        if (-not $st.Cancel) { return $null }
        _AiReleaseJob $Job
        if ($st.TimedOut) {
            return _AiFinish $Job 'timeout' -ErrorText ("The AI did not answer within {0} seconds, so the request was stopped. Try again, or pick another engine in Settings > AI." -f $Job.TimeoutSec)
        }
        return _AiFinish $Job 'cancelled' -ErrorText 'Cancelled.'
    }
    $out = $null
    try { $out = @($Job.PowerShell.EndInvoke($Job.Async)) | Select-Object -Last 1 } catch { $out = @{ ok = $false; error = $_.Exception.Message } }
    try { $Job.PowerShell.Dispose(); $Job.Runspace.Dispose() } catch {}
    $Job.Released = $true
    if ($st.TimedOut) { return _AiFinish $Job 'timeout' -ErrorText ("The AI did not answer within {0} seconds, so the request was stopped." -f $Job.TimeoutSec) }
    if ($st.Cancel)   { return _AiFinish $Job 'cancelled' -ErrorText 'Cancelled.' }
    if ($out -and $out.ok) { return _AiFinish $Job 'ok' -Text ([string]$out.value.text) -Value $out.value }
    $msg = if ($out -and $out.error) { [string]$out.error } else { 'The AI request failed for an unknown reason.' }
    _AiFinish $Job 'error' -ErrorText $msg
}

function Stop-AiTurn {
    <# Cancels a running turn: flags it and kills the CLI process tree / aborts the HTTP request. Safe to call twice. #>
    param([Parameter(Mandatory)]$Job)
    if ($Job.Result) { return }
    $Job.State.Cancel = $true
    Stop-AiHandle $Job.State.Handle
}

function Wait-AiTurn {
    <# Blocks until the turn finishes (or hits its deadline) and returns the result. For tests and non-UI callers. #>
    param([Parameter(Mandatory)]$Job, [int]$PollMs = 100)
    while (-not ($r = Get-AiTurnResult $Job)) { Start-Sleep -Milliseconds $PollMs }
    $r
}
