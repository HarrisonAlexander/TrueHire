# Example action: send a one-off test prompt to an AI engine and stream the reply into the job card, line by line.
# Separate from the chat: no history. Cancel kills the CLI's process tree, or (API engines) stops at the next streamed chunk.
Register-ThAction -Name ai-prompt -Label 'Test AI prompt' `
    -Description 'Sends one prompt to the chosen engine (blank = the default in Settings > AI) and streams the reply.' `
    -Parameters @(
        @{ name = 'prompt'; label = 'Prompt'; type = 'string'; default = 'In one sentence, what can you help me with?' }
        @{ name = 'engine'; label = 'Engine'; type = 'string'; default = ''; options = @('') + (Get-ThAiEngineNames) }
    ) `
    -Run {
        param($Job, $A)
        if (-not $A.prompt.Trim()) { throw 'Enter a prompt.' }
        $engine = Resolve-ThAiEngine $A.engine
        if (-not $engine) { throw 'No AI engine is available. Sign in to Claude Code or Codex, or add an API key in Settings.' }
        Write-ThJobOutput $Job "[$((Get-ThAiEngineDef $engine).Label)]"
        $buf = [Text.StringBuilder]::new()
        $r = Invoke-ThAiTurn -Engine $engine -Messages @(@{ role = 'user'; content = $A.prompt }) `
            -OnStart { param($h) if ($h -is [Diagnostics.Process]) { $Job.process_id = $h.Id } } `
            -IsCancelled { [bool]$Job.cancel_requested } `
            -OnText {
                param($d)
                [void]$buf.Append($d)
                $s = $buf.ToString(); $i = $s.LastIndexOf("`n")
                if ($i -ge 0) { foreach ($l in ($s.Substring(0, $i) -split "`r?`n")) { Write-ThJobOutput $Job $l }; [void]$buf.Clear().Append($s.Substring($i + 1)) }
            }
        if ($buf.Length) { Write-ThJobOutput $Job $buf.ToString() }
        $u = $r.usage
        $cost = if ($null -ne $u.cost_usd) { ', $' + ([double]$u.cost_usd).ToString('0.0000') } else { '' }
        Write-ThJobOutput $Job "[$($r.model) - $($u.input_tokens) in / $($u.output_tokens) out tokens$cost]"
        0
    }
