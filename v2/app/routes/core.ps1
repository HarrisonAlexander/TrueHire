# Core routes: heartbeat (keeps the server alive), event stream, bootstrap info for the UI, quit.

Register-ThRoute GET '^/api/heartbeat$' {
    param($Http)
    $ThState.LastBeat = [DateTime]::UtcNow
    Send-ThJson $Http 200 @{ ok = $true }
}

Register-ThRoute GET '^/api/events$' {
    param($Http)
    $from = 0
    $last = $Http.Request.Headers['Last-Event-ID']
    if ($last -match '^\d+$') { $from = [int]$last + 1 }
    Write-ThEventStream $Http $from
}

# The UI cannot read the HttpOnly cookie, but needs the token for the X-TH-Token header on POSTs.
Register-ThRoute GET '^/api/bootstrap$' {
    param($Http)
    $mode = if ($ThState.WindowInfo) { $ThState.WindowInfo.Mode } else { 'None' }
    Send-ThJson $Http 200 @{ token = $ThState.Token; title = $ThState.Title; version = $ThState.Version; window = $mode }
}

# Quit from the UI: the server loop ends, then the window host is stopped (Start-TrueHire.ps1 finally block).
Register-ThRoute POST '^/api/quit$' {
    param($Http)
    Send-ThJson $Http 200 @{ ok = $true }
    Write-ThLog 'Quit requested by the UI'
    $ThState.Stop = $true
}
