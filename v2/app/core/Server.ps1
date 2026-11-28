# Server host: listener, request runspace pool, background-runspace reaping, heartbeat shutdown, log, scratch.

function New-ThToken {
    $bytes = [byte[]]::new(32); [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    ([BitConverter]::ToString($bytes) -replace '-').ToLower()
}

function Start-ThListener {
    <# Binds http://127.0.0.1:<random free port>/ ; retries if the port is taken between probe and bind. #>
    for ($i = 0; $i -lt 10; $i++) {
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $l = [Net.HttpListener]::new()
        $l.Prefixes.Add("http://127.0.0.1:$port/")
        $l.IgnoreWriteExceptions = $true
        try { $l.Start(); return @{ Listener = $l; Port = $port } } catch { $l.Close() }
    }
    throw 'Could not bind a loopback port'
}

function New-ThSessionState {
    <# The InitialSessionState every pool/background runspace uses: core module + $ThState. #>
    $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::RemoteSigned
    $iss.ImportPSModule(@(Join-Path $script:ThAppRoot 'core\TrueHire.psm1'))
    $iss.Variables.Add([Management.Automation.Runspaces.SessionStateVariableEntry]::new('ThState', $ThState, 'TrueHire shared state'))
    $iss
}

function Start-ThBackground {
    <# Runs a command in its own runspace (long work must not hold a request runspace). Reaped by the main loop.
       -Key registers it in $ThState.Work so it can be found again (e.g. by job id). #>
    param([Parameter(Mandatory)][string]$Command, [hashtable]$Parameters = @{}, [string]$Key)
    $rs = [RunspaceFactory]::CreateRunspace($ThState.Iss); $rs.Open()
    $ps = [PowerShell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddCommand($Command).AddParameters($Parameters)
    $h = @{ PowerShell = $ps; Runspace = $rs; Async = $ps.BeginInvoke(); Key = $Key }
    [void]$ThState.Background.Add($h)
    if ($Key) { $ThState.Work[$Key] = $h }
    $h
}

function Invoke-ThServerLoop {
    param([Parameter(Mandatory)]$Listener, [int]$HeartbeatSec = 15, [scriptblock]$OnTick)
    # Max 48: every open SSE connection holds one pool runspace for its lifetime.
    $pool = [RunspaceFactory]::CreateRunspacePool(2, 48, $ThState.Iss, $Host)
    $pool.Open()
    $inflight = [Collections.Generic.List[object]]::new()
    try {
        $pending = $Listener.GetContextAsync()
        while (-not $ThState.Stop) {
            if ($pending.Wait(250)) {
                $ps = [PowerShell]::Create(); $ps.RunspacePool = $pool
                [void]$ps.AddCommand('Invoke-ThRequest').AddParameter('Context', $pending.Result)
                $inflight.Add(@{ ps = $ps; ar = $ps.BeginInvoke() })
                $pending = $Listener.GetContextAsync()
            }
            for ($i = $inflight.Count - 1; $i -ge 0; $i--) {
                if ($inflight[$i].ar.IsCompleted) { $inflight[$i].ps.Dispose(); $inflight.RemoveAt($i) }
            }
            for ($i = $ThState.Background.Count - 1; $i -ge 0; $i--) {
                $h = $ThState.Background[$i]
                if ($h.Async.IsCompleted) {
                    if ($h.PowerShell.HadErrors) { foreach ($e in $h.PowerShell.Streams.Error) { Write-ThLog "background error: $e" } }
                    $h.PowerShell.Dispose(); $h.Runspace.Dispose(); $ThState.Background.RemoveAt($i)
                    if ($h.Key -and $ThState.Work[$h.Key] -eq $h) { $ThState.Work.Remove($h.Key) }
                }
            }
            if (([DateTime]::UtcNow - $ThState.LastBeat).TotalSeconds -gt $HeartbeatSec) {
                Write-ThLog 'Heartbeat lost - stopping'; $ThState.Stop = $true
            }
            if ($OnTick) { & $OnTick }
        }
    } finally {
        $ThState.Stop = $true
        foreach ($h in @($ThState.Background)) { try { $h.PowerShell.Stop() } catch {} }
        Start-Sleep -Milliseconds 300   # let SSE loops notice Stop
        try { $Listener.Stop(); $Listener.Close() } catch {}
        try { $pool.Close() } catch {}
    }
}

function Write-ThLog([string]$Message) {
    if (-not $ThState.LogFile) { return }
    try { [IO.File]::AppendAllText($ThState.LogFile, ("{0:s} {1}`r`n" -f (Get-Date), $Message)) } catch {}
}

function Get-ThScratchDir([Parameter(Mandatory)][string]$Name) {
    <# Short-lived scratch inside the app folder: <DataDir>\t\<Name>. Callers delete it; launch empties t\. #>
    Join-Path $ThState.DataDir "t\$Name"
}

function Clear-ThScratch {
    <# At launch (this instance holds the data folder lock): scratch left by a crash or a kill. #>
    $t = Join-Path $ThState.DataDir 't'
    if (Test-Path -LiteralPath $t) { Get-ChildItem -LiteralPath $t -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
}

function Write-ThFileAtomic([string]$Path, [string]$Text) {
    <# Temp file then swap, so a crash mid-write never leaves a half-written file. UTF-8, no BOM.
       Refuses v1's own files (core\TrueHireData.ps1, ADR 0002): every v2 file write goes through here. #>
    Assert-ThNotV1File $Path
    [IO.File]::WriteAllText("$Path.tmp", $Text, [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace("$Path.tmp", $Path, [NullString]::Value) } else { [IO.File]::Move("$Path.tmp", $Path) }
}
