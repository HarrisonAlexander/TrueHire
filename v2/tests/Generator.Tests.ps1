# The question generator (ticket 02): Catalog Category (+ optional Requisition) -> Suggestions in the Review list.
# Driven over HTTP against the fake provider (tests\fixtures\FakeProvider.ps1); its gen-* models script the replies.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $fx = Join-Path $PSScriptRoot 'fixtures'
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $fakePort = $probe.LocalEndpoint.Port; $probe.Stop()
    $script:fakeBase = "http://127.0.0.1:$fakePort"
    $fakeReady = Join-Path $env:TEMP "th-fake-$fakePort.txt"
    $script:fake = Start-Process $ThPowerShell -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$fx\FakeProvider.ps1`"", '-Port', $fakePort, '-ReadyFile', "`"$fakeReady`"")
    $sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path $fakeReady) -and $sw.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
    Remove-Item $fakeReady -ErrorAction SilentlyContinue

    $script:v1 = New-ThTV1DataFolder
    $script:v1Hashes = Get-ThTFileHashes $v1
    $script:srvArgs = @('-AiBaseUrl', $fakeBase)
    $script:srv = Start-ThTTestServer -TrueHireDataDir $v1 -Arguments $srvArgs
    [void](Invoke-ThTApi $srv '/api/ai/keys/anthropic' -Method POST -Body @{ key = 'anthropic-good-key' })

    function Set-ThTModel($Server, [string]$Model) {
        [void](Invoke-ThTApi $Server '/api/settings' -Method POST -Body @{ ai = @{ anthropic_model = $Model } })
    }
    function Invoke-ThTGenerate($Server, [hashtable]$Body, [int]$TimeoutSec = 60) {
        <# Starts a generation and returns its generate_done event. #>
        $after = Get-ThTLastEventId $Server
        $r = Invoke-ThTApi $Server '/api/generate' -Method POST -Body $Body
        if ($r.Status -ne 202) { throw "generate -> $($r.Status) $($r.Body)" }
        Wait-ThTGenerateDone $Server $after $TimeoutSec
    }
    function Get-ThTLastEventId($Server) {
        $prev = Read-ThTEvents $Server -TimeoutSec 3 -IdleSec 1
        if ($prev.Count) { $prev[-1].id } else { -1 }
    }
    function Wait-ThTGenerateDone($Server, [int]$After, [int]$TimeoutSec = 60) {
        $ev = Read-ThTEvents $Server -TimeoutSec $TimeoutSec -After $After -Until { param($e) $e.type -eq 'generate_done' }
        if (-not $ev.Count -or $ev[-1].type -ne 'generate_done') { throw 'no generate_done event' }
        $ev[-1]
    }
    function Get-ThTReview($Server) { @((Invoke-ThTApi $Server '/api/review').Json.suggestions) }
    function Get-ThTFakeCount([string]$Model) { [int](Invoke-RestMethod "$fakeBase/fake/count?model=$Model") }
}
AfterAll {
    Stop-ThTTestServer $script:srv
    if ($script:fake) { Stop-Process -Id $script:fake.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item $script:v1 -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Generating Suggestions' {
    It 'saves a good reply as pending Suggestions tagged with their Category' {
        Set-ThTModel $srv 'gen-good'
        $done = Invoke-ThTGenerate $srv @{ category_id = 'Problem_Solving'; count = 2 }
        $done.data.status | Should -Be 'ok'
        $done.data.added | Should -Be 2
        $s = Get-ThTReview $srv
        $s.Count | Should -Be 2
        $s[0].category_id | Should -Be 'Problem_Solving'
        $s[0].category_name | Should -Be 'Problem Solving'
        $s[0].status | Should -Be 'pending'
        $s[0].probe | Should -Be 'Tell me about a time a fix you made did not hold. What did you do next?'
        $s[1].guide | Should -Match '^Did the candidate take ownership'
        $s[0].id | Should -Not -Be $s[1].id
    }

    It 'asks in the Catalog''s style: Category name, description, its Questions as examples, the Requisition title, evidence-seeking Guides' {
        Set-ThTModel $srv 'gen-good'
        $done = Invoke-ThTGenerate $srv @{ category_id = 'Problem_Solving'; requisition_id = 'req-a1b2c3d4'; count = 3 }
        $done.data.status | Should -Be 'ok'
        $prompt = (Invoke-RestMethod "$fakeBase/fake/last").messages[0].content
        $prompt | Should -Match 'exactly 3 new Questions'
        $prompt | Should -Match 'Problem Solving'
        $prompt | Should -Match ([regex]::Escape('Breaks a problem down, finds the real cause'))
        $prompt | Should -Match ([regex]::Escape('Walk me through how you figured out what was really going on.'))
        $prompt | Should -Match ([regex]::Escape('Did the candidate gather facts'))
        $prompt | Should -Match 'Senior Data Analyst'
        $prompt | Should -Match ([regex]::Escape('("Did the candidate...?"), then the weak evidence ("Was there...?")'))
        $last = (Get-ThTReview $srv)[-1]
        $last.requisition_id | Should -Be 'req-a1b2c3d4'
        $last.requisition_title | Should -Be 'Senior Data Analyst'
    }

    It 'leaves the Requisition out of the prompt when none is chosen' {
        Set-ThTModel $srv 'gen-good'
        [void](Invoke-ThTGenerate $srv @{ category_id = 'Problem_Solving'; count = 1 })
        $prompt = (Invoke-RestMethod "$fakeBase/fake/last").messages[0].content
        $prompt | Should -Match 'exactly 1 new Question for'
        $prompt | Should -Not -Match 'Requisition'
    }

    It 'cuts a reply with more Questions than asked for down to the count' {
        Set-ThTModel $srv 'gen-good'
        $before = (Get-ThTReview $srv).Count
        (Invoke-ThTGenerate $srv @{ category_id = 'Problem_Solving'; count = 1 }).data.added | Should -Be 1
        (Get-ThTReview $srv).Count | Should -Be ($before + 1)
    }

    It 'retries a malformed reply once, and saves the fixed one' {
        Set-ThTModel $srv 'gen-bad-once'
        $before = (Get-ThTReview $srv).Count
        $after = Get-ThTLastEventId $srv
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; count = 2 }).Status | Should -Be 202
        $ev = Read-ThTEvents $srv -After $after -Until { param($e) $e.type -eq 'generate_done' }
        @($ev | Where-Object type -eq 'generate_retry').Count | Should -Be 1
        $ev[-1].data.status | Should -Be 'ok'
        Get-ThTFakeCount 'gen-bad-once' | Should -Be 2
        (Get-ThTReview $srv).Count | Should -Be ($before + 2)
    }

    It 'gives up after one retry with a plain-English error and saves nothing' {
        Set-ThTModel $srv 'gen-bad'
        $before = (Get-ThTReview $srv).Count
        $done = Invoke-ThTGenerate $srv @{ category_id = 'Problem_Solving'; count = 2 }
        $done.data.status | Should -Be 'error'
        $done.data.error | Should -Match 'could not be read as Questions, even after one retry'
        $done.data.error | Should -Match 'Nothing was saved'
        Get-ThTFakeCount 'gen-bad' | Should -Be 2
        (Get-ThTReview $srv).Count | Should -Be $before
    }

    It 'stops a generation that runs past the time limit and says so' {
        # -GenerateTimeoutSec is a test-only seam on Start-TrueHire.ps1; the real limit is a fixed 120 seconds.
        $s = Start-ThTTestServer -TrueHireDataDir $v1 -Arguments ($srvArgs + @('-GenerateTimeoutSec', 2))
        try {
            [void](Invoke-ThTApi $s '/api/ai/keys/anthropic' -Method POST -Body @{ key = 'anthropic-good-key' })
            Set-ThTModel $s 'gen-slow'
            $before = (Get-ThTReview $s).Count
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $done = Invoke-ThTGenerate $s @{ category_id = 'Problem_Solving'; count = 2 }
            $sw.Elapsed.TotalSeconds | Should -BeLessThan 9
            $done.data.status | Should -Be 'timeout'
            $done.data.error | Should -Match 'did not finish within 2 seconds'
            (Get-ThTReview $s).Count | Should -Be $before
            (Invoke-ThTApi $s '/api/generate').Json.busy | Should -BeFalse
        } finally { Stop-ThTTestServer $s; Start-Sleep -Seconds 5 }   # let the fake finish the slow reply
    }

    It 'counts the retry against the same deadline: one limit for the whole generation' {
        # gen-bad-slow takes 2 s per reply and is always malformed. With a 3 s limit, a per-attempt timer would let the
        # retry finish (at about 4 s) and report a bad reply; one deadline for the whole generation stops the retry.
        $s = Start-ThTTestServer -TrueHireDataDir $v1 -Arguments ($srvArgs + @('-GenerateTimeoutSec', 3))
        try {
            [void](Invoke-ThTApi $s '/api/ai/keys/anthropic' -Method POST -Body @{ key = 'anthropic-good-key' })
            Set-ThTModel $s 'gen-bad-slow'
            $done = Invoke-ThTGenerate $s @{ category_id = 'Problem_Solving'; count = 1 }
            $done.data.status | Should -Be 'timeout'
            $done.data.error | Should -Match 'did not finish within 3 seconds'
        } finally { Stop-ThTTestServer $s; Start-Sleep -Seconds 2 }
    }

    It 'stops a generation on an agent engine too' {
        $s = Start-ThTTestServer -TrueHireDataDir $v1 -Arguments @('-GenerateTimeoutSec', 2)
        try {
            [void](Invoke-ThTApi $s '/api/settings' -Method POST -Body @{ ai = @{ claude_path = (Join-Path $PSScriptRoot 'fixtures\fake-claude.ps1'); claude_code_model = 'slow-model' } })
            $done = Invoke-ThTGenerate $s @{ category_id = 'Problem_Solving'; count = 1; engine = 'claude_code' }
            $done.data.status | Should -Be 'timeout'
        } finally { Stop-ThTTestServer $s }
    }

    It 'has no time-limit setting for the manager to change' {
        $settings = (Invoke-ThTApi $srv '/api/settings').Json
        $settings.values.PSObject.Properties.Name | Should -Not -Contain 'generator'
        (Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ generator = @{ timeout_sec = 2 } }).Status | Should -Be 400
    }

    It 'can be cancelled while it runs, saving nothing' {
        Set-ThTModel $srv 'gen-slow'
        Start-Sleep -Seconds 5   # let the fake finish the previous slow reply
        $before = (Get-ThTReview $srv).Count
        $after = Get-ThTLastEventId $srv
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; count = 2 }).Status | Should -Be 202
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; count = 2 }).Status | Should -Be 409
        Start-Sleep -Milliseconds 500
        (Invoke-ThTApi $srv '/api/generate/cancel' -Method POST).Status | Should -Be 200
        $done = Wait-ThTGenerateDone $srv $after 30
        $done.data.status | Should -Be 'cancelled'
        (Get-ThTReview $srv).Count | Should -Be $before
        (Invoke-ThTApi $srv '/api/generate/cancel' -Method POST).Status | Should -Be 409
        Start-Sleep -Seconds 6   # let the fake finish
    }

    It 'rejects a bad request' {
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; count = 0 }).Status | Should -Be 400
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; count = 11 }).Status | Should -Be 400
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving' }).Status | Should -Be 400
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'No_Such'; count = 2 }).Json.error | Should -Match 'unknown Category'
        (Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; requisition_id = 'req-nope'; count = 2 }).Json.error | Should -Match 'unknown Requisition'
    }
}

Describe 'First run' {
    It 'defaults to the Anthropic API and stores its key in the encrypted secret store' {
        $s = Start-ThTTestServer
        try {
            $ai = (Invoke-ThTApi $s '/api/ai').Json
            $ai.setting | Should -Be 'anthropic'
            $ai.engine | Should -Be 'anthropic'
            (Invoke-ThTApi $s '/api/ai/keys/anthropic' -Method POST -Body @{ key = 'sk-ant-good-123456' }).Status | Should -Be 200
            $raw = Get-Content (Join-Path $s.DataDir 'secrets.json') -Raw
            $raw | Should -Match 'anthropic_api_key'
            $raw | Should -Not -Match 'sk-ant-good-123456'
            ((Invoke-ThTApi $s '/api/ai/keys').Json.providers | Where-Object provider -eq 'anthropic').has_key | Should -BeTrue
        } finally { Stop-ThTTestServer $s }
    }
}

Describe 'The Review list' {
    It 'lives in the TrueHire data folder and survives a restart' {
        $before = Get-ThTReview $srv
        $before.Count | Should -BeGreaterThan 0
        Join-Path $v1 'review-list.json' | Should -Exist
        $doc = Get-Content (Join-Path $v1 'review-list.json') -Raw | ConvertFrom-Json
        $doc.version | Should -Be 1
        $s = Start-ThTTestServer -TrueHireDataDir $v1
        try {
            $again = Get-ThTReview $s
            $again.Count | Should -Be $before.Count
            $again[0].probe | Should -Be $before[0].probe
            $again[0].category_id | Should -Be 'Problem_Solving'
        } finally { Stop-ThTTestServer $s }
    }

    It 'is empty when the file does not exist yet' {
        $empty = New-ThTV1DataFolder
        $s = Start-ThTTestServer -TrueHireDataDir $empty
        try { @(Get-ThTReview $s).Count | Should -Be 0 }
        finally { Stop-ThTTestServer $s; Remove-Item $empty -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'One writer per file (ADR 0002)' {
    It 'leaves v1''s files byte-for-byte unchanged after generating' {
        $after = Get-ThTFileHashes $v1
        foreach ($k in $v1Hashes.Keys) { $after[$k] | Should -Be $v1Hashes[$k] -Because "$k must not change" }
        @($after.Keys | Sort-Object) | Should -Be @('candidates.json', 'jobs.json', 'kits.json', 'review-list.json')
    }
}
