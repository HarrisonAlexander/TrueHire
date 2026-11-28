# Actions and jobs (core\Jobs.ps1).

Register-ThRoute GET '^/api/actions$' {
    param($Http)
    $list = @(Get-ThAction | ForEach-Object {
        @{ name = $_.Name; label = $_.Label; description = $_.Description; confirm = $_.Confirm; parameters = @($_.Parameters) } })
    Send-ThJson $Http 200 @{ actions = $list }
}

Register-ThRoute GET '^/api/jobs$' {
    param($Http)
    Send-ThJson $Http 200 @{ jobs = @($ThState.Jobs.Values | Sort-Object { $_.started } | ForEach-Object { Get-ThJobView $_ }) }
}

# 202: the job runs in its own runspace; follow it on the event stream.
Register-ThRoute POST '^/api/jobs$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    try { $rec = New-ThJob -ActionName ([string]$body.action) -Arguments $body.arguments }
    catch [ArgumentException] { return Send-ThJson $Http 400 @{ error = $_.Exception.Message } }
    Send-ThJson $Http 202 (Get-ThJobView $rec)
}

Register-ThRoute POST '^/api/jobs/(\w+)/(approve|deny|cancel)$' {
    param($Http)
    $r = Set-ThJobDecision -Id $Http.Match[1] -Action $Http.Match[2]
    Send-ThJson $Http $r.Status $r.Body
}
