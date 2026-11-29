<#
AiWorker.ps1 - the code that actually talks to an AI Engine. Self-contained:
it reads no app state, no settings and no files besides the CLI it runs.
Everything it needs arrives in one request hashtable.

lib\Ai.ps1 loads this file's TEXT into a background runspace for every turn
(Start-AiTurn), so it must not depend on any other TrueHire function. It is
also dot-sourced into the app so Find-AiCli and Stop-AiHandle are callable
on the UI thread.

Engines
  claude_code  Claude Code CLI the user is signed in to (claude -p --output-format stream-json,
               no tools, no MCP servers, no saved transcript)
  codex        Codex CLI the user is signed in to (codex exec --json, read-only sandbox, no shell)
  anthropic    Anthropic Messages API with an API key (POST /v1/messages, SSE)
  openai       OpenAI Chat Completions with an API key (POST /v1/chat/completions, SSE)
  openrouter   OpenRouter with an API key (POST /api/v1/chat/completions, SSE)

Request (built by New-AiTurnRequest in lib\Ai.ps1):
  @{ Mode='turn'|'test'; Engine; Prompt; System; Model; Key; CliPath; BaseUrl; MaxTokens; WorkDir }
State (a synchronized hashtable shared with the UI thread):
  @{ Cancel=$false; TimedOut=$false; Handle=$null }
  Handle is the child Process (CLIs) or the HttpWebRequest (APIs); Stop-AiHandle stops either.

Invoke-AiWorker returns @{ text; model; usage=@{ input_tokens; output_tokens; cost_usd } } or
throws a plain-English error. A key never appears in an error message.
#>

function Get-AiEngineNames { 'claude_code', 'codex', 'anthropic', 'openai', 'openrouter' }   # display order

function Get-AiEngineDef {
    <#
    Everything that differs between the Engines, in one place. A new hashtable
    per call, so callers may not change a shared copy.
      All     Name; Label; Kind = 'cli'|'api'; DefaultModel ('' = the CLI's own default / the manager picks)
      CLIs    PathSetting   the Get-AiConfig key holding a saved path override
              Command       the name looked up on PATH
              ShimExe       regex for the native exe an npm .cmd/.ps1 shim launches ($null: don't read shims)
              KnownPaths    usual install locations (environment variables expanded)
              VendorDirs    extra folders (besides the PATH folders of Command and every fnm-installed Node,
                            see Get-AiNodeGlobalDirs) to look for VendorPaths under
              VendorPaths   the native exe relative to those folders
              StatusArgs    the sign-in status command (no model call); StatusFormat says how to read its output
              NotSignedIn   the plain-English fix when that command fails
              TurnArgs      fixed arguments for a turn; SystemArg / ModelArg the flags for the system prompt and
                            model ($null SystemArg: the system prompt goes in front of the prompt instead)
              StreamFormat  how to read the turn's JSON lines
      APIs    Base; TestPath; ChatPath; Protocol = 'anthropic'|'openai' (request and stream shape)
              AuthHeader + AuthPrefix (the key's header); Headers (extra headers); BodyExtra (extra body fields)
    #>
    param([Parameter(Mandatory)][string]$Engine)
    switch ($Engine) {
        'claude_code' { return @{ Name = 'claude_code'; Label = 'Claude Code CLI'; Kind = 'cli'; DefaultModel = ''
            PathSetting = 'ClaudePath'; Command = 'claude'; ShimExe = 'claude\.exe'
            KnownPaths = @('%USERPROFILE%\.local\bin\claude.exe')
            VendorDirs = @('%APPDATA%\npm'); VendorPaths = @('node_modules\@anthropic-ai\claude-code\bin\claude.exe')
            StatusArgs = @('auth', 'status'); StatusFormat = 'claude'
            NotSignedIn = 'Claude Code is installed but not signed in. Run "claude" once in a terminal and sign in.'
            # No tools, no MCP servers, no transcript written under ~\.claude\projects.
            TurnArgs = @('-p', '--output-format', 'stream-json', '--verbose', '--include-partial-messages', '--no-session-persistence',
                '--strict-mcp-config', '--tools', '')
            SystemArg = '--append-system-prompt'; ModelArg = '--model'; StreamFormat = 'claude' } }
        'codex' { return @{ Name = 'codex'; Label = 'Codex CLI'; Kind = 'cli'; DefaultModel = ''
            PathSetting = 'CodexPath'; Command = 'codex'; ShimExe = $null
            KnownPaths = @()
            # npm's codex shim runs `node codex.js`, which starts this bundled native exe.
            VendorDirs = @('%APPDATA%\npm')
            VendorPaths = @('node_modules\@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe',
                'node_modules\@openai\codex\node_modules\@openai\codex-win32-arm64\vendor\aarch64-pc-windows-msvc\bin\codex.exe')
            StatusArgs = @('login', 'status'); StatusFormat = 'codex'
            NotSignedIn = 'Codex is installed but not signed in. Run "codex login" once in a terminal.'
            # Read-only sandbox and no shell: Codex can only answer. --ignore-user-config skips ~\.codex\config.toml.
            TurnArgs = @('exec', '--ephemeral', '--json', '--skip-git-repo-check', '--ignore-user-config',
                '-c', 'sandbox_mode="read-only"', '-c', 'approval_policy="never"', '--disable', 'shell_tool', '--disable', 'unified_exec')
            SystemArg = $null; ModelArg = '-m'; StreamFormat = 'codex' } }
        'anthropic' { return @{ Name = 'anthropic'; Label = 'Anthropic API'; Kind = 'api'; DefaultModel = 'claude-opus-5-5'
            Base = 'https://api.anthropic.com'; TestPath = '/v1/models'; ChatPath = '/v1/messages'; Protocol = 'anthropic'
            AuthHeader = 'x-api-key'; AuthPrefix = ''; Headers = @{ 'anthropic-version' = '2023-06-01' }; BodyExtra = @{} } }
        'openai' { return @{ Name = 'openai'; Label = 'OpenAI API'; Kind = 'api'; DefaultModel = 'gpt-5'
            Base = 'https://api.openai.com'; TestPath = '/v1/models'; ChatPath = '/v1/chat/completions'; Protocol = 'openai'
            AuthHeader = 'Authorization'; AuthPrefix = 'Bearer '; Headers = @{}; BodyExtra = @{} } }
        'openrouter' { return @{ Name = 'openrouter'; Label = 'OpenRouter API'; Kind = 'api'; DefaultModel = ''
            Base = 'https://openrouter.ai'; TestPath = '/api/v1/key'; ChatPath = '/api/v1/chat/completions'; Protocol = 'openai'
            AuthHeader = 'Authorization'; AuthPrefix = 'Bearer '; Headers = @{ 'X-Title' = 'TrueHire' }; BodyExtra = @{ usage = @{ include = $true } } } }
    }
    throw [ArgumentException]"Unknown AI engine '$Engine'."
}

# ---- CLIs: find, start, stop ---------------------------------------------------

function Get-AiNodeGlobalDirs {
    <#
    The global npm folder of every Node that fnm installed, newest version first.
    fnm puts a CLI on PATH only inside a shell where fnm is active (a per-shell
    fnm_multishells link), so an app started from Explorer would otherwise miss it.
    fnm's folder is %FNM_DIR%, else %APPDATA%\fnm, else %LOCALAPPDATA%\fnm.
    #>
    $roots = @($env:FNM_DIR, (Join-Path ([string]$env:APPDATA) 'fnm'), (Join-Path ([string]$env:LOCALAPPDATA) 'fnm')) |
        Where-Object { $_ } | ForEach-Object { Join-Path $_ 'node-versions' } | Select-Object -Unique
    foreach ($r in $roots) {
        if (-not [IO.Directory]::Exists($r)) { continue }
        $vers = foreach ($d in [IO.Directory]::GetDirectories($r)) {
            $v = $null; [void][version]::TryParse(([IO.Path]::GetFileName($d) -replace '^v', ''), [ref]$v)
            [pscustomobject]@{ Dir = Join-Path $d 'installation'; Ver = $(if ($v) { $v } else { [version]'0.0' }) }
        }
        @($vers | Sort-Object Ver -Descending | ForEach-Object Dir)
    }
}

function Find-AiCli {
    <#
    Full path of the Claude Code or Codex CLI, or $null when not installed.
    -Override (a saved path) is used alone. Otherwise PATH, preferring a real
    .exe; an npm .cmd/.ps1 shim is read for the native exe it launches; then
    well-known install locations, including every fnm-installed Node. A .ps1
    runs under Windows PowerShell (that is how the tests inject a fake CLI).
    #>
    param([Parameter(Mandatory)][string]$Engine, [string]$Override)
    if ($Override) { if ([IO.File]::Exists($Override)) { return [IO.Path]::GetFullPath($Override) } else { return $null } }
    $def = Get-AiEngineDef $Engine
    $found = @(Get-Command $def.Command -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object Source)
    # An unset variable stays as literal %NAME% text, so that path simply never exists.
    $expand = { param($p) [Environment]::ExpandEnvironmentVariables($p) }
    $candidates = @(foreach ($p in $def.KnownPaths) { & $expand $p })
    if (@($def.VendorPaths).Count) {
        $dirs = @($found | ForEach-Object { Split-Path $_ -Parent }) + @(foreach ($d in $def.VendorDirs) { & $expand $d }) + @(Get-AiNodeGlobalDirs)
        $candidates += @(foreach ($d in ($dirs | Select-Object -Unique)) { foreach ($v in $def.VendorPaths) { Join-Path $d $v } })
    }
    $exe = $found | Where-Object { $_ -like '*.exe' } | Select-Object -First 1
    if ($exe) { return $exe }
    if ($def.ShimExe) {
        foreach ($shim in ($found | Where-Object { $_ -match '\.(cmd|bat|ps1)$' })) {
            $dir = Split-Path $shim -Parent
            foreach ($m in [regex]::Matches([IO.File]::ReadAllText($shim), '"([^"]*' + $def.ShimExe + ')"')) {
                $p = $m.Groups[1].Value -replace '%~?dp0%?\\?', ($dir + '\') -replace '\$basedir[/\\]?', ($dir + '\')
                $p = [Environment]::ExpandEnvironmentVariables(($p -replace '/', '\'))
                if ([IO.File]::Exists($p)) { return [IO.Path]::GetFullPath($p) }
            }
        }
    }
    foreach ($c in $candidates) { if ($c -and [IO.File]::Exists($c)) { return $c } }
    $null
}

function ConvertTo-AiArgumentString {
    <# Quotes an argv for ProcessStartInfo using the Windows command-line rules (empty args survive as ""). #>
    param([string[]]$ArgumentList)
    $parts = foreach ($a in @($ArgumentList)) {
        if ($null -eq $a) { $a = '' }
        if ($a -ne '' -and $a -notmatch '[\s"]') { $a; continue }
        $sb = [Text.StringBuilder]::new('"'); $bs = 0
        foreach ($ch in $a.ToCharArray()) {
            if ($ch -eq '\') { $bs++; continue }
            if ($ch -eq '"') { [void]$sb.Append('\', 2 * $bs + 1).Append('"'); $bs = 0; continue }
            if ($bs) { [void]$sb.Append('\', $bs); $bs = 0 }
            [void]$sb.Append($ch)
        }
        if ($bs) { [void]$sb.Append('\', 2 * $bs) }
        [void]$sb.Append('"'); $sb.ToString()
    }
    $parts -join ' '
}

function Start-AiCliProcess {
    <#
    Starts a CLI hidden with UTF-8 stdin/stdout, writes -Stdin and closes it.
    Drops the variables that make Claude Code think it is nested inside
    another Claude Code session. Returns { Process; ErrTask }.
    #>
    param([Parameter(Mandatory)][string]$Path, [string[]]$ArgumentList = @(), [Parameter(Mandatory)][string]$WorkingDirectory,
        [AllowEmptyString()][string]$Stdin = '')
    if ($Path -like '*.ps1') {
        $file = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $ArgumentList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Path) + $ArgumentList
    } else { $file = $Path }
    $psi = [Diagnostics.ProcessStartInfo]::new($file, (ConvertTo-AiArgumentString $ArgumentList))
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.WorkingDirectory = $WorkingDirectory
    $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.UTF8Encoding]::new($false); $psi.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($k in 'CLAUDECODE', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CODE_SSE_PORT', 'CLAUDE_PID') {
        if ($psi.EnvironmentVariables.ContainsKey($k)) { $psi.EnvironmentVariables.Remove($k) }
    }
    # .NET Framework builds the stdin writer from Console.InputEncoding and flushes its preamble at once, so a
    # UTF-8-with-BOM console encoding would put a BOM in front of the prompt. Use BOM-less UTF-8 while starting.
    $prevIn = $null
    try { $prevIn = [Console]::InputEncoding; [Console]::InputEncoding = [Text.UTF8Encoding]::new($false) } catch { $prevIn = $null }
    try { $p = [Diagnostics.Process]::Start($psi) }
    finally { if ($prevIn) { try { [Console]::InputEncoding = $prevIn } catch {} } }
    $h = [pscustomobject]@{ Process = $p; ErrTask = $p.StandardError.ReadToEndAsync() }
    try { $b = [Text.UTF8Encoding]::new($false).GetBytes($Stdin); $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.BaseStream.Flush(); $p.StandardInput.BaseStream.Close() } catch {}   # BaseStream, not the writer: closing the StreamWriter would emit a UTF-8 BOM
    $h
}

function Stop-AiHandle {
    <# Stops a running turn's handle: kills a CLI's whole process tree, or aborts an HTTP request. Never throws. #>
    param($Handle)
    if ($Handle -is [Diagnostics.Process]) {
        try { if (-not $Handle.HasExited) { & "$env:SystemRoot\System32\taskkill.exe" /PID $Handle.Id /T /F 2>&1 | Out-Null } } catch {}
        try { if (-not $Handle.HasExited) { $Handle.Kill() } } catch {}
    } elseif ($Handle -is [Net.HttpWebRequest]) {
        try { $Handle.Abort() } catch {}
    }
}

function _AiCancelled { param($State) ($State -and $State.Cancel) }

function _AiSetHandle {
    # Publishes the running handle so the UI thread can stop it; stops it at once if a cancel already arrived.
    param($State, $Handle)
    if (-not $State) { return }
    $State.Handle = $Handle
    if ($State.Cancel) { Stop-AiHandle $Handle }
}

function Test-AiCli {
    <# Runs the CLI's own sign-in status command (no model call). Returns a one-line detail or throws. #>
    param([hashtable]$Request, $State)
    $def = Get-AiEngineDef $Request.Engine
    $label = $def.Label
    if (-not $Request.CliPath) { throw "$label is not installed on this PC." }
    $h = Start-AiCliProcess -Path $Request.CliPath -ArgumentList $def.StatusArgs -WorkingDirectory $Request.WorkDir
    _AiSetHandle $State $h.Process
    $out = $h.Process.StandardOutput.ReadToEndAsync()
    $h.Process.WaitForExit()
    if (_AiCancelled $State) { throw 'cancelled' }
    $stdout = if ($out.Wait(2000)) { [string]$out.Result } else { '' }
    $stderr = if ($h.ErrTask.Wait(2000)) { [string]$h.ErrTask.Result } else { '' }
    if ($h.Process.ExitCode -ne 0) { throw $def.NotSignedIn }
    if ($def.StatusFormat -eq 'claude') {
        $o = try { $stdout | ConvertFrom-Json } catch { $null }
        if ($o -and $o.authMethod) { return "Claude Code is signed in ($($o.authMethod))." }
        return 'Claude Code is signed in.'
    }
    $said = [string](("$stdout`n$stderr" -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
    if ($said -match 'ChatGPT') { return "Codex: $($said.Trim())." }
    'Codex is signed in with an API key (billed per token).'
}

function Invoke-AiCliTurn {
    param([hashtable]$Request, $State)
    $def = Get-AiEngineDef $Request.Engine
    $label = $def.Label
    if (-not $Request.CliPath) { throw "$label is not installed on this PC. Install it, or pick another engine in Settings > AI." }
    $prompt = [string]$Request.Prompt
    $system = [string]$Request.System
    $model = [string]$Request.Model
    $argv = @($def.TurnArgs)
    if ($system) { if ($def.SystemArg) { $argv += @($def.SystemArg, $system) } else { $prompt = "$system`n`n$prompt" } }
    if ($model) { $argv += @($def.ModelArg, $model) }
    $result = @{ text = ''; model = $model; usage = @{ input_tokens = $null; output_tokens = $null; cost_usd = $null } }
    $text = [Text.StringBuilder]::new(); $failure = $null
    $h = Start-AiCliProcess -Path $Request.CliPath -ArgumentList $argv -WorkingDirectory $Request.WorkDir -Stdin $prompt
    _AiSetHandle $State $h.Process
    $sawDelta = $false
    while ($null -ne ($line = $h.Process.StandardOutput.ReadLine())) {
        if (-not $line.StartsWith('{')) { continue }
        $o = try { $line | ConvertFrom-Json } catch { $null }
        if (-not $o) { continue }
        if ($def.StreamFormat -eq 'claude') {
            if ($o.type -eq 'stream_event' -and $o.event.type -eq 'content_block_delta' -and $o.event.delta.type -eq 'text_delta') {
                $sawDelta = $true; [void]$text.Append($o.event.delta.text)
            } elseif ($o.type -eq 'assistant') {
                if (-not $sawDelta) { foreach ($c in @($o.message.content | Where-Object { $_.type -eq 'text' })) { [void]$text.Append($c.text) } }
                if ($o.message.model) { $result.model = $o.message.model }
            } elseif ($o.type -eq 'result') {
                if ($o.is_error) { $failure = [string]$o.result }
                $result.usage = @{ input_tokens = $o.usage.input_tokens; output_tokens = $o.usage.output_tokens; cost_usd = $o.total_cost_usd }
            }
        } else {
            if ($o.type -eq 'item.completed' -and $o.item.type -eq 'agent_message') {
                $t = [string]$o.item.text
                if ($text.Length) { $t = "`n`n$t" }   # Codex sends whole messages, not deltas
                [void]$text.Append($t)
            } elseif ($o.type -eq 'turn.completed') {
                $result.usage = @{ input_tokens = $o.usage.input_tokens; output_tokens = $o.usage.output_tokens; cost_usd = $null }
            } elseif ($o.type -eq 'turn.failed') { $failure = [string]$o.error.message }
            elseif ($o.type -eq 'error') { $failure = [string]$o.message }
        }
    }
    $h.Process.WaitForExit()
    if (_AiCancelled $State) { throw 'cancelled' }
    if ($failure) { throw "$label reported an error: $failure" }
    if ($h.Process.ExitCode -ne 0) {
        $err = if ($h.ErrTask.Wait(2000)) { ([string]$h.ErrTask.Result).Trim() } else { '' }
        if ($err.Length -gt 600) { $err = $err.Substring($err.Length - 600) }
        throw "$label stopped with an error (exit code $($h.Process.ExitCode)). $err".Trim()
    }
    $result.text = $text.ToString()
    $result
}

# ---- APIs: streamed HTTP ---------------------------------------------------------

function _AiInitNet {
    # Windows PowerShell 5.1 may default to TLS 1.0/1.1.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    [Net.ServicePointManager]::Expect100Continue = $false
}

function _AiHeaders {
    param([string]$Engine, [string]$Key)
    $def = Get-AiEngineDef $Engine
    $h = @{}
    foreach ($k in $def.Headers.Keys) { $h[$k] = $def.Headers[$k] }
    $h[$def.AuthHeader] = $def.AuthPrefix + $Key
    $h
}

function _AiUrl {
    param([hashtable]$Request, [string]$PathPart)
    $base = if ($Request.BaseUrl) { ([string]$Request.BaseUrl).TrimEnd('/') } else { (Get-AiEngineDef $Request.Engine).Base }
    $base + $PathPart
}

function _AiErrorText {
    param([string]$Body, [string]$Fallback, [string]$Key)
    $msg = try { $j = $Body | ConvertFrom-Json; if ($j.error.message) { $j.error.message } elseif ($j.error -is [string]) { $j.error } else { $null } } catch { $null }
    if (-not $msg) { $msg = $Fallback }
    if ($Key -and $msg) { $msg = $msg.Replace($Key, '***') }
    $msg
}

function _AiHint { param([int]$Status)
    switch ($Status) {
        401 { ' Check the API key.' }
        403 { ' The key may not have access to this model.' }
        404 { ' Check the model name in Settings > AI.' }
        429 { ' Rate limited: try again shortly.' }
        default { '' }
    }
}

function Test-AiApiKey {
    <# The cheapest authenticated call (lists models / key info). Returns a detail string or throws. #>
    param([hashtable]$Request, $State)
    $label = (Get-AiEngineDef $Request.Engine).Label
    $key = [string]$Request.Key
    if (-not $key) { throw "No API key saved for $label. Add one in Settings > AI." }
    _AiInitNet
    $r = [Net.HttpWebRequest]::Create((_AiUrl $Request (Get-AiEngineDef $Request.Engine).TestPath))
    $r.Method = 'GET'; $r.Timeout = 20000; $r.ReadWriteTimeout = 20000; $r.Accept = 'application/json'
    $h = _AiHeaders $Request.Engine $key
    foreach ($k in $h.Keys) { $r.Headers[$k] = $h[$k] }
    _AiSetHandle $State $r
    try { $resp = $r.GetResponse(); $resp.Close() }
    catch [Net.WebException] {
        if (_AiCancelled $State) { throw 'cancelled' }
        $er = $_.Exception.Response
        if (-not $er) { throw ("Could not reach $label`: " + $_.Exception.Message.Replace($key, '***')) }
        $status = [int]$er.StatusCode
        $text = try { [IO.StreamReader]::new($er.GetResponseStream()).ReadToEnd() } catch { '' } finally { $er.Close() }
        throw ("$label said HTTP ${status}: " + (_AiErrorText $text $er.StatusDescription $key) + (_AiHint $status))
    }
    "$label accepted the key."
}

function Invoke-AiSseRequest {
    <# POST JSON and read the Server-Sent Events reply as it arrives. -OnEvent { param($Name, $Data) }. #>
    param([string]$Url, [hashtable]$Headers, [string]$Body, [scriptblock]$OnEvent, $State, [string]$Key, [string]$Label)
    _AiInitNet
    $r = [Net.HttpWebRequest]::Create($Url)
    $r.Method = 'POST'; $r.ContentType = 'application/json'; $r.Accept = 'text/event-stream'; $r.Timeout = 30000; $r.ReadWriteTimeout = 300000
    foreach ($k in $Headers.Keys) { $r.Headers[$k] = $Headers[$k] }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($Body); $r.ContentLength = $bytes.Length
    _AiSetHandle $State $r
    try { $s = $r.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close(); $resp = $r.GetResponse() }
    catch [Net.WebException] {
        if (_AiCancelled $State) { throw 'cancelled' }
        $er = $_.Exception.Response
        if (-not $er) { throw ("Could not reach $Label`: " + $_.Exception.Message.Replace($Key, '***')) }
        $text = try { [IO.StreamReader]::new($er.GetResponseStream(), [Text.Encoding]::UTF8).ReadToEnd() } catch { '' }
        $status = [int]$er.StatusCode; $er.Close()
        throw ("$Label said HTTP ${status}: " + (_AiErrorText $text 'request failed' $Key) + (_AiHint $status))
    }
    $sr = [IO.StreamReader]::new($resp.GetResponseStream(), [Text.Encoding]::UTF8)
    $evt = $null; $data = [Text.StringBuilder]::new()
    try {
        while ($null -ne ($line = $sr.ReadLine())) {
            if ($line -eq '') { if ($data.Length) { & $OnEvent $evt $data.ToString() }; $evt = $null; [void]$data.Clear(); continue }
            if ($line.StartsWith(':')) { continue }
            if ($line.StartsWith('event:')) { $evt = $line.Substring(6).Trim() }
            elseif ($line.StartsWith('data:')) { if ($data.Length) { [void]$data.Append("`n") }; [void]$data.Append($line.Substring(5).TrimStart()) }
        }
        if ($data.Length) { & $OnEvent $evt $data.ToString() }
    } finally { $sr.Dispose(); $resp.Close() }
}

function Invoke-AiApiTurn {
    param([hashtable]$Request, $State)
    $engine = $Request.Engine
    $def = Get-AiEngineDef $engine
    $label = $def.Label
    $key = [string]$Request.Key
    if (-not $key) { throw "No API key saved for $label. Add one in Settings > AI." }
    $model = [string]$Request.Model
    if (-not $model) { throw "Set a model for $label in Settings > AI." }
    $system = [string]$Request.System
    $msgs = @(@{ role = 'user'; content = [string]$Request.Prompt })
    $st = @{ Text = [Text.StringBuilder]::new(); Model = $model; In = $null; Out = $null; Cost = $null; Error = $null }
    if ($def.Protocol -eq 'anthropic') {
        $maxTokens = if ($Request.MaxTokens) { [int]$Request.MaxTokens } else { 8192 }
        $body = @{ model = $model; max_tokens = $maxTokens; messages = $msgs; stream = $true }
        if ($system) { $body.system = $system }
        $onEvent = {
            param($Name, $Data)
            if (_AiCancelled $State) { throw 'cancelled' }
            $o = $Data | ConvertFrom-Json
            switch ($o.type) {
                'message_start'       { $st.In = $o.message.usage.input_tokens; if ($o.message.model) { $st.Model = $o.message.model } }
                'content_block_delta' { if ($o.delta.type -eq 'text_delta') { [void]$st.Text.Append($o.delta.text) } }
                'message_delta'       { if ($o.usage.output_tokens) { $st.Out = $o.usage.output_tokens } }
                'error'               { $st.Error = [string]$o.error.message }
            }
        }
    } else {
        $all = @(); if ($system) { $all += @{ role = 'system'; content = $system } }
        $body = @{ model = $model; messages = @($all + $msgs); stream = $true; stream_options = @{ include_usage = $true } }
        $onEvent = {
            param($Name, $Data)
            if (_AiCancelled $State) { throw 'cancelled' }
            if ($Data -eq '[DONE]') { return }
            $o = $Data | ConvertFrom-Json
            if ($o.error) { $st.Error = [string]$o.error.message; return }
            if ($o.model) { $st.Model = $o.model }
            foreach ($ch in @($o.choices | Where-Object { $_ })) {
                $d = [string]$ch.delta.content
                if ($d) { [void]$st.Text.Append($d) }
            }
            if ($o.usage) { $st.In = $o.usage.prompt_tokens; $st.Out = $o.usage.completion_tokens; if ($null -ne $o.usage.cost) { $st.Cost = $o.usage.cost } }
        }
    }
    foreach ($k in $def.BodyExtra.Keys) { $body[$k] = $def.BodyExtra[$k] }
    $url = _AiUrl $Request $def.ChatPath
    try {
        Invoke-AiSseRequest -Url $url -Headers (_AiHeaders $engine $key) -Body (ConvertTo-Json -InputObject $body -Depth 10 -Compress) `
            -OnEvent $onEvent -State $State -Key $key -Label $label
    } catch {
        if (_AiCancelled $State) { throw 'cancelled' }
        throw ([string]$_.Exception.Message).Replace($key, '***')
    }
    if ($st.Error) { throw ("$label reported an error: " + $st.Error.Replace($key, '***')) }
    @{ text = $st.Text.ToString(); model = $st.Model; usage = @{ input_tokens = $st.In; output_tokens = $st.Out; cost_usd = $st.Cost } }
}

# ---- the one entry point ----------------------------------------------------------

function Invoke-AiWorker {
    <# Runs one request synchronously on the current thread. See the header for shapes. #>
    param([Parameter(Mandatory)][hashtable]$Request, $State)
    $def = Get-AiEngineDef $Request.Engine
    $made = $false
    if (-not $Request.WorkDir) {
        $Request.WorkDir = Join-Path ([IO.Path]::GetTempPath()) ('truehire-ai-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        $made = $true
    }
    if (-not (Test-Path -LiteralPath $Request.WorkDir)) { New-Item -ItemType Directory -Path $Request.WorkDir -Force | Out-Null; $made = $true }
    try {
        if ($Request.Mode -eq 'test') {
            $detail = if ($def.Kind -eq 'cli') { Test-AiCli $Request $State } else { Test-AiApiKey $Request $State }
            return @{ text = $detail; model = $Request.Model; usage = @{ input_tokens = $null; output_tokens = $null; cost_usd = $null } }
        }
        if ($def.Kind -eq 'cli') { Invoke-AiCliTurn $Request $State } else { Invoke-AiApiTurn $Request $State }
    } finally {
        if ($made) { Remove-Item -LiteralPath $Request.WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
