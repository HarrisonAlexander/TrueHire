# The question generator and the Review list (core\Generator.ps1, core\ReviewList.ps1).

# Seconds one AI turn of a generation may take before it is stopped (every engine).
Register-ThSetting -Section generator -Name timeout_sec -Default 120

Register-ThRoute GET '^/api/review$' {
    param($Http)
    $out = [ordered]@{ data_folder = (Get-ThTrueHireDataFolder); suggestions = @(); error = $null }
    try { $out.suggestions = Read-ThReviewList }
    catch { $out.error = "The Review list could not be read: $($_.Exception.Message)" }
    Send-ThJson $Http 200 $out
}

Register-ThRoute GET '^/api/generate$' {
    param($Http)
    Send-ThJson $Http 200 @{ busy = [bool]$ThState.Generator.Busy }
}

# 202: progress arrives as generate_started / generate_retry / generate_done events.
Register-ThRoute POST '^/api/generate$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    try {
        $r = Start-ThGeneration -CategoryId ([string]$body.category_id) -RequisitionId ([string]$body.requisition_id) `
            -Count $body.count -Engine ([string]$body.engine)
    }
    catch [ArgumentException] { return Send-ThJson $Http 400 @{ error = $_.Exception.Message } }
    catch [InvalidOperationException] { return Send-ThJson $Http 409 @{ error = $_.Exception.Message } }
    Send-ThJson $Http 202 $r
}

Register-ThRoute POST '^/api/generate/cancel$' {
    param($Http)
    if (Stop-ThGeneration) { Send-ThJson $Http 200 @{ cancelling = $true } } else { Send-ThJson $Http 409 @{ error = 'no generation is running' } }
}
