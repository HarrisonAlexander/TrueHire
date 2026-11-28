# Working the Review list and Authored Questions (core\ReviewActions.ps1, core\AuthoredQuestions.ps1).
# GET /api/review lives in routes\generator.ps1.

Register-ThRoute POST '^/api/review/(sg-[0-9a-f]+)$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    try { $s = Set-ThSuggestionText -Id $Http.Match[1] -Probe $body.probe -Guide $body.guide }
    catch [ArgumentException] { return Send-ThJson $Http 400 @{ error = $_.Exception.Message } }
    if (-not $s) { return Send-ThJson $Http 404 @{ error = 'That Suggestion is no longer in the Review list.' } }
    Send-ThJson $Http 200 @{ suggestion = $s }
}

# Body optional: { probe?, guide? } saves an edit in the same step.
Register-ThRoute POST '^/api/review/(sg-[0-9a-f]+)/accept$' {
    param($Http)
    $body = Read-ThJsonBody $Http
    $names = @($body.PSObject.Properties.Name)
    try {
        $q = Approve-ThSuggestion -Id $Http.Match[1] -Probe $body.probe -Guide $body.guide `
            -HasProbe:($names -contains 'probe') -HasGuide:($names -contains 'guide')
    }
    catch [ArgumentException] { return Send-ThJson $Http 400 @{ error = $_.Exception.Message } }
    if (-not $q) { return Send-ThJson $Http 404 @{ error = 'That Suggestion is no longer in the Review list.' } }
    Send-ThJson $Http 200 @{ question = $q }
}

Register-ThRoute POST '^/api/review/(sg-[0-9a-f]+)/reject$' {
    param($Http)
    if (Remove-ThSuggestion $Http.Match[1]) { Send-ThJson $Http 200 @{ rejected = $Http.Match[1] } }
    else { Send-ThJson $Http 404 @{ error = 'That Suggestion is no longer in the Review list.' } }
}

Register-ThRoute POST '^/api/authored/(aq-[0-9a-f]+)/delete$' {
    param($Http)
    if (Remove-ThAuthoredQuestion $Http.Match[1]) { Send-ThJson $Http 200 @{ deleted = $Http.Match[1] } }
    else { Send-ThJson $Http 404 @{ error = 'That Authored Question was already deleted.' } }
}

Register-ThRoute GET '^/api/authored$' {
    param($Http)
    Send-ThJson $Http 200 (Get-ThAuthoredQuestionGroups)
}
