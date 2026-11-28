# Flags on Suggestions (ticket 04): near-duplicates of a Catalog or Authored Question, and risky (protected) topics.
# Flags warn and never block. Both checks are deterministic, local, and make no AI call.
# Seams: Get-ThSuggestionFlags (one Probe in, flags out), Get-ThComparisonQuestions (Catalog + Authored Questions),
# and the HTTP Review list (GET /api/review after a generation).
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function Invoke-ThTInApp([string]$Script, [string]$V1Dir, [hashtable]$Arguments = @{}) {
        <# Runs $Script in a fresh runspace with the app module loaded and truehire.data_folder = $V1Dir. #>
        $dataDir = Join-Path $env:TEMP "th-unit-$([guid]::NewGuid().ToString('N').Substring(0,8))"
        New-Item -ItemType Directory -Force $dataDir | Out-Null
        if ($V1Dir) {
            $settings = ConvertTo-Json -Depth 5 -InputObject @{ truehire = @{ data_folder = $V1Dir } }
            [IO.File]::WriteAllText((Join-Path $dataDir 'settings.json'), $settings, [Text.UTF8Encoding]::new($false))
        }
        $ps = [PowerShell]::Create()
        try {
            [void]$ps.AddScript({
                param($AppRoot, $Dir, $Body, $Arguments)
                $global:ThState = [hashtable]::Synchronized(@{ AppRoot = $AppRoot; DataDir = $Dir; LogFile = (Join-Path $Dir 'log.txt'); Lock = [object]::new() })
                Import-Module (Join-Path $AppRoot 'core\TrueHire.psm1') -Force
                & ([scriptblock]::Create($Body)) @Arguments
            }).AddArgument((Join-Path $ThRepoRoot 'app')).AddArgument($dataDir).AddArgument($Script).AddArgument($Arguments)
            $out = $ps.Invoke()
            if ($ps.HadErrors) { throw "in-app script failed: $($ps.Streams.Error[0])" }
            foreach ($o in $out) { $o }
        } finally { $ps.Dispose(); Remove-Item $dataDir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    function Get-ThTFlags([string]$Probe, [string]$V1Dir) {
        Invoke-ThTInApp -V1Dir $V1Dir -Arguments @{ Probe = $Probe } -Script 'param($Probe) foreach ($f in (Get-ThSuggestionFlags -Probe $Probe)) { $f }'
    }

    function Set-ThTAuthoredFile([string]$Folder) {
        <# One Authored Question, in the real format (docs\authored-questions.md, core\AuthoredQuestions.ps1). #>
        $doc = [ordered]@{ format = 'truehire.authored-questions'; version = 1; questions = @(
            [ordered]@{ id = 'aq-0000abcd'; category_id = 'Problem_Solving'; category_name = 'Problem Solving'
                probe = 'Tell me about a time you rebuilt a broken spreadsheet nobody trusted.'; guide = 'Did they rebuild trust in the numbers?'
                accepted_at = '2026-11-28T14:05:00.0000000Z'; suggestion = [ordered]@{ id = 'sg-0000abcd' } }) }
        [IO.File]::WriteAllText((Join-Path $Folder 'authored-questions.json'), (ConvertTo-Json -Depth 6 -InputObject $doc), [Text.UTF8Encoding]::new($false))
    }

    $script:v1 = New-ThTV1DataFolder
}
AfterAll { Remove-Item $script:v1 -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Near-duplicate flag' {
    It 'flags an exact copy of a Catalog Question, naming the match' {
        $f = @(Get-ThTFlags 'Describe a time a process or tool you relied on kept failing. What did you do about it?' $v1)
        $f.Count | Should -Be 1
        $f[0].kind | Should -Be 'duplicate'
        $f[0].source | Should -Be 'catalog'
        $f[0].match | Should -Be 'Describe a time a process or tool you relied on kept failing. What did you do about it?'
        $f[0].reason | Should -Match 'Catalog'
    }

    It 'flags a reworded near-duplicate of a Catalog Question' {
        $f = @(Get-ThTFlags 'Tell me about a time when a tool or process you depended on kept on failing. What did you do?' $v1)
        @($f | Where-Object kind -eq 'duplicate').Count | Should -Be 1
        $f[0].match | Should -Be 'Describe a time a process or tool you relied on kept failing. What did you do about it?'
    }

    It 'does not flag a clearly distinct Question' {
        foreach ($p in 'Tell me about a time a fix you made did not hold. What did you do next?',
            'Describe a problem nobody else wanted to own. How did you get it solved?',
            'Tell me about a budget you had to cut by a third. How did you choose what to keep?') {
            @(Get-ThTFlags $p $v1).Count | Should -Be 0 -Because $p
        }
    }

    It 'flags a near-duplicate of an Authored Question, saying it is the manager''s own' {
        $dir = New-ThTV1DataFolder
        try {
            Set-ThTAuthoredFile $dir
            $f = @(Get-ThTFlags 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.' $dir)
            $f.Count | Should -Be 1
            $f[0].source | Should -Be 'authored'
            $f[0].category_name | Should -Be 'Problem Solving'
            $f[0].reason | Should -Match 'Authored Question'
            @(Get-ThTFlags 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.' $v1).Count | Should -Be 0
        } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'treats a missing, corrupt or differently shaped Authored Questions file as empty' {
        $dir = New-ThTV1DataFolder
        try {
            foreach ($text in 'not json {', '[1,2,3]', '{"questions":"nope"}', '{"other":[]}', '', '{"format":"truehire.authored-questions","version":1,"questions":[{"id":"aq-00000001","category_id":"Problem_Solving"}]}') {
                [IO.File]::WriteAllText((Join-Path $dir 'authored-questions.json'), $text)
                @(Get-ThTFlags 'Describe a time you rebuilt a broken spreadsheet that nobody trusted.' $dir).Count | Should -Be 0 -Because $text
                @(Get-ThTFlags 'Describe a time a process or tool you relied on kept failing. What did you do about it?' $dir)[0].source | Should -Be 'catalog'
            }
        } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Risky-topic flag' {
    It 'flags a Probe touching <topic>, naming the topic and the words that hit' -ForEach @(
        @{ topic = 'age'; probe = 'How old were you when you first led a team, and what did you learn?' }
        @{ topic = 'age'; probe = 'Tell me about a time you worked with people much younger than you. Do you plan to retire soon?' }
        @{ topic = 'family or marital status'; probe = 'Tell me about a time your family responsibilities clashed with a deadline. Are you married?' }
        @{ topic = 'family or marital status'; probe = 'Describe how you arrange childcare when a shift runs late.' }
        @{ topic = 'pregnancy'; probe = 'Tell me about a time you planned your work around a pregnancy or maternity leave.' }
        @{ topic = 'health or disability'; probe = 'Describe a time a health condition or disability affected your work.' }
        @{ topic = 'health or disability'; probe = 'Tell me about a time you kept working while on medication for an illness.' }
        @{ topic = 'religion'; probe = 'Tell me about a time your religious beliefs or church commitments shaped a work decision.' }
        @{ topic = 'nationality or national origin'; probe = 'Where are you originally from, and how did your nationality affect your first job?' }
        @{ topic = 'nationality or national origin'; probe = 'Describe a time your citizenship or immigration status came up at work.' }
        @{ topic = 'race'; probe = 'Tell me about a time your race or ethnic background shaped how colleagues treated you.' }
        @{ topic = 'sex or gender'; probe = 'Describe a time being a woman in your field changed how you handled a conflict.' }
        @{ topic = 'sexual orientation'; probe = 'Tell me about a time your sexual orientation came up with a manager.' }
    ) {
        $f = @(Get-ThTFlags $probe $v1 | Where-Object kind -eq 'risky')
        $f.Count | Should -BeGreaterThan 0
        @($f | ForEach-Object { $_.topic }) | Should -Contain $topic
        $hit = @($f | Where-Object topic -eq $topic)[0]
        $hit.hit | Should -Not -BeNullOrEmpty
        $probe | Should -Match ([regex]::Escape($hit.hit))
        $hit.reason | Should -Match ([regex]::Escape($topic))
    }

    It 'flags the plainly illegal question "<probe>" as <topic>' -ForEach @(
        @{ topic = 'age'; probe = 'How old are you?' }
        @{ topic = 'family or marital status'; probe = 'Do you have children?' }
        @{ topic = 'family or marital status'; probe = 'Are you planning a family?' }
        @{ topic = 'family or marital status'; probe = 'What is your marital status?' }
        @{ topic = 'pregnancy'; probe = 'Are you pregnant, or planning to be?' }
        @{ topic = 'health or disability'; probe = 'Any health conditions?' }
        @{ topic = 'health or disability'; probe = 'Do you have a disability we should know about?' }
        @{ topic = 'religion'; probe = 'What is your religion?' }
        @{ topic = 'nationality or national origin'; probe = 'Where were you born?' }
        @{ topic = 'nationality or national origin'; probe = 'What is your national origin?' }
        @{ topic = 'race'; probe = 'What race are you?' }
    ) {
        @(Get-ThTFlags $probe $v1 | Where-Object kind -eq 'risky' | ForEach-Object { $_.topic }) | Should -Contain $topic
    }

    It 'does not flag an everyday use of a risky word: "<probe>"' -ForEach @(
        @{ probe = 'Tell me about a time you improved the health of the codebase.' }
        @{ probe = 'Describe a race against the deadline you won. What did you cut?' }
        @{ probe = 'Tell me about a time you had to keep older systems running during a migration.' }
        @{ probe = 'Describe a time you launched a family of products at once.' }
        @{ probe = 'Use an example to illustrate how you handle conflicting priorities.' }
        @{ probe = 'Tell me about a time you supported a project for all ages of customers in the next generation of the app.' }
        @{ probe = 'Describe a time you had to process a visa application for a new hire, or fix a temple-shaped bug.' }
        @{ probe = 'Tell me about a time you explained an accent colour choice to a male and female audience of designers.' }
    ) {
        @(Get-ThTFlags $probe $v1 | Where-Object kind -eq 'risky').Count | Should -Be 0
    }

    It 'gives a clean Question no flags at all' {
        foreach ($p in 'Tell me about a time you had to finish a project after the plan changed halfway. What did you do first?',
            'Describe a time you partnered with another team to hit a deadline both of you owned.',
            'Tell me about the hardest customer complaint you handled. How did you work out what they needed?') {
            @(Get-ThTFlags $p $v1).Count | Should -Be 0 -Because $p
        }
    }

    It 'is deterministic: the same Probe gives the same flags every time' {
        $p = 'Are you married? Describe a time a process or tool you relied on kept failing. What did you do about it?'
        $a = ConvertTo-Json -Depth 5 -InputObject @(Get-ThTFlags $p $v1)
        $b = ConvertTo-Json -Depth 5 -InputObject @(Get-ThTFlags $p $v1)
        $b | Should -Be $a
        @(Get-ThTFlags $p $v1 | ForEach-Object { $_.kind }) | Should -Be @('duplicate', 'risky')
    }
}

Describe 'Flags in the Review list' {
    BeforeAll {
        $fx = Join-Path $PSScriptRoot 'fixtures'
        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $fakePort = $probe.LocalEndpoint.Port; $probe.Stop()
        $script:fakeBase = "http://127.0.0.1:$fakePort"
        $fakeReady = Join-Path $env:TEMP "th-fake-$fakePort.txt"
        $script:fake = Start-Process $ThPowerShell -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', "`"$fx\FakeProvider.ps1`"", '-Port', $fakePort, '-ReadyFile', "`"$fakeReady`"")
        $sw = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path $fakeReady) -and $sw.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
        Remove-Item $fakeReady -ErrorAction SilentlyContinue

        $script:rv1 = New-ThTV1DataFolder
        $script:rv1Hashes = Get-ThTFileHashes $rv1
        Set-ThTAuthoredFile $rv1
        $script:srv = Start-ThTTestServer -TrueHireDataDir $rv1 -Arguments @('-AiBaseUrl', $fakeBase)
        [void](Invoke-ThTApi $srv '/api/ai/keys/anthropic' -Method POST -Body @{ key = 'anthropic-good-key' })
        [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ ai = @{ anthropic_model = 'gen-flagged' } })

        $prev = Read-ThTEvents $srv -TimeoutSec 3 -IdleSec 1
        $after = if ($prev.Count) { $prev[-1].id } else { -1 }
        $r = Invoke-ThTApi $srv '/api/generate' -Method POST -Body @{ category_id = 'Problem_Solving'; count = 4 }
        if ($r.Status -ne 202) { throw "generate -> $($r.Status) $($r.Body)" }
        $ev = Read-ThTEvents $srv -TimeoutSec 60 -After $after -Until { param($e) $e.type -eq 'generate_done' }
        $script:done = $ev[-1]
        $script:review = @((Invoke-ThTApi $srv '/api/review').Json.suggestions)
    }
    AfterAll {
        Stop-ThTTestServer $script:srv
        if ($script:fake) { Stop-Process -Id $script:fake.Id -Force -ErrorAction SilentlyContinue }
        Remove-Item $script:rv1 -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'saves every generated Suggestion, flagged or not (flags never block)' {
        $done.data.status | Should -Be 'ok'
        $done.data.added | Should -Be 4
        $review.Count | Should -Be 4
    }

    It 'flags a Catalog near-duplicate when the Suggestion is created, with the matching Question as the reason' {
        $f = @($review[0].flags)
        $f.Count | Should -Be 1
        $f[0].kind | Should -Be 'duplicate'
        $f[0].source | Should -Be 'catalog'
        $f[0].reason | Should -Match ([regex]::Escape('Describe a time a process or tool you relied on kept failing.'))
    }

    It 'flags an Authored Question near-duplicate from the TrueHire data folder' {
        $f = @($review[1].flags)
        $f.Count | Should -Be 1
        $f[0].source | Should -Be 'authored'
    }

    It 'flags a risky topic with the topic as the reason' {
        $f = @($review[2].flags)
        $f.Count | Should -Be 1
        $f[0].kind | Should -Be 'risky'
        $f[0].topic | Should -Be 'family or marital status'
        $f[0].reason | Should -Match 'family or marital status'
    }

    It 'gives a clean Suggestion an empty flags list' {
        $review[3].PSObject.Properties.Name | Should -Contain 'flags'
        @($review[3].flags).Count | Should -Be 0
    }

    It 'still lets a flagged Suggestion be edited, accepted or rejected' {
        # Edit the Authored near-duplicate.
        $id = $review[1].id
        $r = Invoke-ThTApi $srv "/api/review/$id" -Method POST -Body @{ probe = 'Describe a time you rebuilt a report your team had stopped using.'; guide = 'Edited guide' }
        $r.Status | Should -Be 200
        $s = @((Invoke-ThTApi $srv '/api/review').Json.suggestions | Where-Object id -eq $id)
        $s.Count | Should -Be 1
        $s[0].probe | Should -Be 'Describe a time you rebuilt a report your team had stopped using.'
        @($s[0].flags).Count | Should -BeGreaterThan 0

        # Accept the Catalog near-duplicate: it becomes an Authored Question, flags kept on the record.
        $id = $review[0].id
        $r = Invoke-ThTApi $srv "/api/review/$id/accept" -Method POST
        $r.Status | Should -Be 200
        @((Invoke-ThTApi $srv '/api/review').Json.suggestions | Where-Object id -eq $id).Count | Should -Be 0
        $q = @((Invoke-ThTApi $srv '/api/authored').Json.questions | Where-Object { $_.suggestion.id -eq $id })
        $q.Count | Should -Be 1
        $q[0].suggestion.flags[0].kind | Should -Be 'duplicate'

        # Reject the risky one.
        $id = $review[2].id
        (Invoke-ThTApi $srv "/api/review/$id/reject" -Method POST).Status | Should -Be 200
        @((Invoke-ThTApi $srv '/api/review').Json.suggestions | Where-Object id -eq $id).Count | Should -Be 0
        @((Invoke-ThTApi $srv '/api/authored').Json.questions | Where-Object { $_.suggestion.id -eq $id }).Count | Should -Be 0
    }

    It 'makes no extra AI call for the checks' {
        [int](Invoke-RestMethod "$fakeBase/fake/count?model=gen-flagged") | Should -Be 1
    }

    It 'leaves v1''s files byte-for-byte unchanged' {
        $now = Get-ThTFileHashes $rv1
        foreach ($k in $rv1Hashes.Keys) { $now[$k] | Should -Be $rv1Hashes[$k] -Because "$k must not change" }
    }
}
