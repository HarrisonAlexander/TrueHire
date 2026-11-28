# Working the Review list (ticket 03): edit, accept and reject Suggestions; list and delete Authored Questions.
# The Review list is seeded as a file (no AI call); everything else is driven over HTTP.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')

    function New-ThTSuggestion([string]$Id, [string]$CategoryId = 'Problem_Solving', [string]$CategoryName = 'Problem Solving') {
        [ordered]@{ id = $Id; kind = 'question'; status = 'pending'; category_id = $CategoryId; category_name = $CategoryName
            probe = "Probe for $Id"; guide = "Guide for $Id"; requisition_id = 'req-a1b2c3d4'; requisition_title = 'Senior Data Analyst'
            engine = 'anthropic'; model = 'gen-good'; created_at = '2026-11-28T14:00:00.0000000Z'
            # A field this ticket does not know about (ticket 04 adds flags): it must survive edits and accepts.
            flags = @(@{ kind = 'near_duplicate'; reason = 'close to a Catalog Question' }) }
    }
    function Set-ThTReviewFile([string]$Folder, $Suggestions) {
        $doc = [ordered]@{ version = 1; suggestions = @($Suggestions) }
        [IO.File]::WriteAllText((Join-Path $Folder 'review-list.json'), (ConvertTo-Json -InputObject $doc -Depth 10), [Text.UTF8Encoding]::new($false))
    }
    function Get-ThTReview($Server) { @((Invoke-ThTApi $Server '/api/review').Json.suggestions) }
    function Get-ThTAuthored($Server) { (Invoke-ThTApi $Server '/api/authored').Json }

    $script:v1 = New-ThTV1DataFolder
    $script:v1Hashes = Get-ThTFileHashes $v1
    Set-ThTReviewFile $v1 @(
        (New-ThTSuggestion 'sg-00000001'), (New-ThTSuggestion 'sg-00000002'), (New-ThTSuggestion 'sg-00000003'),
        (New-ThTSuggestion 'sg-00000004' 'Communication' 'Communication'), (New-ThTSuggestion 'sg-00000005'))
    $script:srv = Start-ThTTestServer -TrueHireDataDir $v1
}
AfterAll {
    Stop-ThTTestServer $script:srv
    Remove-Item $script:v1 -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Editing a Suggestion' {
    It 'saves a new Probe and Guide, keeping every other field' {
        $r = Invoke-ThTApi $srv '/api/review/sg-00000001' -Method POST -Body @{ probe = '  Tell me about a time you were wrong.  '; guide = 'Did the candidate own it?' }
        $r.Status | Should -Be 200
        $r.Json.suggestion.probe | Should -Be 'Tell me about a time you were wrong.'
        $s = (Get-ThTReview $srv) | Where-Object id -eq 'sg-00000001'
        $s.probe | Should -Be 'Tell me about a time you were wrong.'
        $s.guide | Should -Be 'Did the candidate own it?'
        $s.status | Should -Be 'pending'
        $s.requisition_title | Should -Be 'Senior Data Analyst'
        $s.flags[0].kind | Should -Be 'near_duplicate'
    }

    It 'refuses an empty Probe or Guide, and an unknown Suggestion' {
        (Invoke-ThTApi $srv '/api/review/sg-00000002' -Method POST -Body @{ probe = '   '; guide = 'g' }).Status | Should -Be 400
        (Invoke-ThTApi $srv '/api/review/sg-00000002' -Method POST -Body @{ probe = 'p' }).Json.error | Should -Match 'Guide'
        (Invoke-ThTApi $srv '/api/review/sg-0badbad0' -Method POST -Body @{ probe = 'p'; guide = 'g' }).Status | Should -Be 404
        ((Get-ThTReview $srv) | Where-Object id -eq 'sg-00000002').probe | Should -Be 'Probe for sg-00000002'
    }
}

Describe 'Accepting a Suggestion' {
    It 'moves it out of the Review list into Authored Questions with its Category, Probe, Guide and acceptance date' {
        $r = Invoke-ThTApi $srv '/api/review/sg-00000001/accept' -Method POST
        $r.Status | Should -Be 200
        @(Get-ThTReview $srv | Where-Object id -eq 'sg-00000001').Count | Should -Be 0
        $q = @((Get-ThTAuthored $srv).questions | Where-Object { $_.suggestion.id -eq 'sg-00000001' })
        $q.Count | Should -Be 1
        $q[0].id | Should -Match '^aq-[0-9a-f]{8}$'
        $q[0].category_id | Should -Be 'Problem_Solving'
        $q[0].category_name | Should -Be 'Problem Solving'
        $q[0].probe | Should -Be 'Tell me about a time you were wrong.'
        $q[0].guide | Should -Be 'Did the candidate own it?'
        # PS 7's ConvertFrom-Json already yields a UTC DateTime; PS 5.1 leaves the ISO string.
        $at = $q[0].accepted_at
        if ($at -isnot [DateTime]) { $at = [DateTime]::Parse($at, $null, [Globalization.DateTimeStyles]::RoundtripKind) }
        ($at.ToUniversalTime() - [DateTime]::UtcNow).Duration().TotalMinutes | Should -BeLessThan 5
        # The Suggestion as it was, unknown fields included, rides along for the record.
        $q[0].suggestion.requisition_title | Should -Be 'Senior Data Analyst'
        $q[0].suggestion.flags[0].kind | Should -Be 'near_duplicate'
    }

    It 'can save an edit and accept in one step' {
        $r = Invoke-ThTApi $srv '/api/review/sg-00000002/accept' -Method POST -Body @{ probe = 'Edited probe'; guide = 'Edited guide' }
        $r.Status | Should -Be 200
        $r.Json.question.probe | Should -Be 'Edited probe'
        $q = (Get-ThTAuthored $srv).questions | Where-Object { $_.suggestion.id -eq 'sg-00000002' }
        $q.guide | Should -Be 'Edited guide'
    }

    It 'applies an edit sent with accept when a crash left its Authored Question already written' {
        $folder = New-ThTV1DataFolder
        try {
            $s = New-ThTSuggestion 'sg-0000c0de'
            Set-ThTReviewFile $folder @($s)
            # The state after a crash between the two writes: the Authored Question exists, the Suggestion is still pending.
            $q = [ordered]@{ id = 'aq-0000c0de'; category_id = 'Problem_Solving'; category_name = 'Problem Solving'
                probe = $s.probe; guide = $s.guide; accepted_at = '2026-11-28T14:05:00.0000000Z'; suggestion = $s }
            $doc = [ordered]@{ format = 'truehire.authored-questions'; version = 1; questions = @($q) }
            [IO.File]::WriteAllText((Join-Path $folder 'authored-questions.json'), (ConvertTo-Json -InputObject $doc -Depth 10), [Text.UTF8Encoding]::new($false))
            $srv2 = Start-ThTTestServer -TrueHireDataDir $folder
            try {
                $r = Invoke-ThTApi $srv2 '/api/review/sg-0000c0de/accept' -Method POST -Body @{ probe = 'Recovered probe'; guide = 'Recovered guide' }
                $r.Status | Should -Be 200
                $r.Json.question.probe | Should -Be 'Recovered probe'
                $all = @((Get-ThTAuthored $srv2).questions)
                $all.Count | Should -Be 1
                $all[0].probe | Should -Be 'Recovered probe'
                $all[0].guide | Should -Be 'Recovered guide'
                @(Get-ThTReview $srv2).Count | Should -Be 0
            } finally { Stop-ThTTestServer $srv2 }
        } finally { Remove-Item $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'says 404 for a Suggestion that is gone' {
        (Invoke-ThTApi $srv '/api/review/sg-00000001/accept' -Method POST).Status | Should -Be 404
        @((Get-ThTAuthored $srv).questions | Where-Object { $_.suggestion.id -eq 'sg-00000001' }).Count | Should -Be 1
    }
}

Describe 'Rejecting a Suggestion' {
    It 'deletes it permanently, without making an Authored Question' {
        $before = @((Get-ThTAuthored $srv).questions).Count
        (Invoke-ThTApi $srv '/api/review/sg-00000003/reject' -Method POST).Status | Should -Be 200
        @(Get-ThTReview $srv | Where-Object id -eq 'sg-00000003').Count | Should -Be 0
        @((Get-ThTAuthored $srv).questions).Count | Should -Be $before
        (Get-Content (Join-Path $v1 'review-list.json') -Raw) | Should -Not -Match 'sg-00000003'
        (Invoke-ThTApi $srv '/api/review/sg-00000003/reject' -Method POST).Status | Should -Be 404
    }
}

Describe 'The Authored Questions view' {
    It 'lists them grouped by Category, in Catalog order' {
        (Invoke-ThTApi $srv '/api/review/sg-00000004/accept' -Method POST).Status | Should -Be 200
        $a = Get-ThTAuthored $srv
        $a.error | Should -BeNullOrEmpty
        @($a.groups).Count | Should -Be 2
        # Catalog order (data\categories.json): Problem Solving, then Communication.
        $a.groups[0].category_name | Should -Be 'Problem Solving'
        @($a.groups[0].questions | ForEach-Object { $_.suggestion.id }) | Should -Be @('sg-00000001', 'sg-00000002')
        $a.groups[1].category_id | Should -Be 'Communication'
        @($a.groups[1].questions).Count | Should -Be 1
    }

    It 'deletes one Authored Question and leaves the rest' {
        $q = (Get-ThTAuthored $srv).questions | Where-Object { $_.suggestion.id -eq 'sg-00000002' }
        (Invoke-ThTApi $srv "/api/authored/$($q.id)/delete" -Method POST).Status | Should -Be 200
        $left = @((Get-ThTAuthored $srv).questions)
        @($left | Where-Object id -eq $q.id).Count | Should -Be 0
        @($left).Count | Should -Be 2
        (Invoke-ThTApi $srv "/api/authored/$($q.id)/delete" -Method POST).Status | Should -Be 404
    }

    It 'is empty when the file does not exist yet' {
        $empty = New-ThTV1DataFolder
        $s = Start-ThTTestServer -TrueHireDataDir $empty
        try {
            $a = Get-ThTAuthored $s
            @($a.questions).Count | Should -Be 0
            @($a.groups).Count | Should -Be 0
            $a.error | Should -BeNullOrEmpty
        } finally { Stop-ThTTestServer $s; Remove-Item $empty -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'The Authored Questions file' {
    It 'is a versioned document in the TrueHire data folder that v1 can read on its own' {
        $doc = Get-Content (Join-Path $v1 'authored-questions.json') -Raw | ConvertFrom-Json
        $doc.format | Should -Be 'truehire.authored-questions'
        $doc.version | Should -Be 1
        foreach ($q in @($doc.questions)) {
            foreach ($f in 'id', 'category_id', 'category_name', 'probe', 'guide', 'accepted_at') { [string]$q.$f | Should -Not -BeNullOrEmpty -Because "every Question has $f" }
        }
    }

    It 'survives a restart, with the Review list' {
        $authored = @((Get-ThTAuthored $srv).questions)
        $review = @(Get-ThTReview $srv)
        $s = Start-ThTTestServer -TrueHireDataDir $v1
        try {
            $a2 = @((Get-ThTAuthored $s).questions)
            $a2.Count | Should -Be $authored.Count
            @($a2 | ForEach-Object id) | Should -Be @($authored | ForEach-Object id)
            $a2[0].probe | Should -Be 'Tell me about a time you were wrong.'
            @(Get-ThTReview $s | ForEach-Object id) | Should -Be @($review | ForEach-Object id)
        } finally { Stop-ThTTestServer $s }
    }
}

Describe 'Parallel requests' {
    It 'never lose or duplicate a Suggestion or an Authored Question' {
        $folder = New-ThTV1DataFolder
        $ids = @(1..30 | ForEach-Object { 'sg-{0:x8}' -f (0x100 + $_) })
        Set-ThTReviewFile $folder @($ids | ForEach-Object { New-ThTSuggestion $_ })
        $s = Start-ThTTestServer -TrueHireDataDir $folder
        $pool = [runspacefactory]::CreateRunspacePool(1, 16); $pool.Open()
        try {
            # Even ids are accepted, odd ones rejected, plus an edit of each accepted one racing alongside.
            $calls = foreach ($k in 0..($ids.Count - 1)) {
                if ($k % 2 -eq 0) { "/api/review/$($ids[$k])/accept"; "/api/review/$($ids[$k])" } else { "/api/review/$($ids[$k])/reject" }
            }
            $handles = foreach ($path in $calls) {
                $ps = [powershell]::Create(); $ps.RunspacePool = $pool
                [void]$ps.AddScript({
                    param($Base, $Token, $Path)
                    $r = [Net.HttpWebRequest]::Create("$Base$Path"); $r.Method = 'POST'; $r.Headers['X-TH-Token'] = $Token
                    $b = [Text.Encoding]::UTF8.GetBytes('{"probe":"raced","guide":"raced"}')
                    $r.ContentType = 'application/json'; $r.ContentLength = $b.Length
                    $st = $r.GetRequestStream(); $st.Write($b, 0, $b.Length); $st.Close()
                    try { $resp = $r.GetResponse() } catch [Net.WebException] { $resp = $_.Exception.Response }
                    $code = [int]$resp.StatusCode; $resp.Close(); $code
                }).AddArgument($s.Base).AddArgument($s.Token).AddArgument($path)
                [pscustomobject]@{ Ps = $ps; H = $ps.BeginInvoke() }
            }
            $codes = foreach ($h in $handles) { $h.Ps.EndInvoke($h.H); $h.Ps.Dispose() }
            @($codes | Where-Object { $_ -ne 200 -and $_ -ne 404 }).Count | Should -Be 0
            @(Get-ThTReview $s).Count | Should -Be 0
            $a = @((Get-ThTAuthored $s).questions)
            $a.Count | Should -Be 15
            @($a | ForEach-Object { $_.suggestion.id } | Sort-Object -Unique).Count | Should -Be 15
            Get-Content (Join-Path $folder 'review-list.json') -Raw | ConvertFrom-Json | Should -Not -BeNullOrEmpty
            Get-Content (Join-Path $folder 'authored-questions.json') -Raw | ConvertFrom-Json | Should -Not -BeNullOrEmpty
        } finally { $pool.Dispose(); Stop-ThTTestServer $s; Remove-Item $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'One writer per file (ADR 0002)' {
    It 'leaves v1''s files byte-for-byte unchanged after editing, accepting, rejecting and deleting' {
        $after = Get-ThTFileHashes $v1
        foreach ($k in $v1Hashes.Keys) { $after[$k] | Should -Be $v1Hashes[$k] -Because "$k must not change" }
        @($after.Keys | Sort-Object) | Should -Be @('authored-questions.json', 'candidates.json', 'jobs.json', 'kits.json', 'review-list.json')
    }
}
