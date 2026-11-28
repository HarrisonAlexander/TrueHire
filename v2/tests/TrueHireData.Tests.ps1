BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:v1 = New-ThTV1DataFolder
    $script:v1Hashes = Get-ThTFileHashes $v1
    $script:srv = Start-ThTTestServer -TrueHireDataDir $v1
}
AfterAll {
    Stop-ThTTestServer $script:srv
    Remove-Item $script:v1 -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Catalog' {
    It 'lists the 13 shipped Catalog Categories with their name and description' {
        $r = Invoke-ThTApi $srv '/api/catalog'
        $r.Status | Should -Be 200
        $cats = @($r.Json.categories)
        $cats.Count | Should -Be 13
        $ps = $cats | Where-Object id -eq 'Problem_Solving'
        $ps.name | Should -Be 'Problem Solving'
        $ps.description | Should -Be 'Breaks a problem down, finds the real cause, weighs options and fixes it in a way that lasts.'
        @($cats | Where-Object { -not $_.name -or -not $_.description }).Count | Should -Be 0
    }
}

Describe 'Requisitions' {
    It 'lists the Requisitions in the configured TrueHire data folder' {
        $r = Invoke-ThTApi $srv '/api/requisitions'
        $r.Status | Should -Be 200
        $r.Json.data_folder | Should -Be $v1
        $r.Json.folder_exists | Should -BeTrue
        $reqs = @($r.Json.requisitions)
        $reqs.Count | Should -Be 2
        $a = $reqs | Where-Object id -eq 'req-a1b2c3d4'
        $a.title | Should -Be 'Senior Data Analyst'
        $a.req_number | Should -Be '#R412'
        $a.status | Should -Be 'Open'
        $a.openings | Should -Be 2
        ($reqs | Where-Object id -eq 'req-e5f6a7b8').title | Should -Be 'Field Technician'
    }

    It 'follows a change of the data folder setting without a restart, with an empty state when there is nothing' {
        $empty = New-ThTV1DataFolder -Empty
        $missing = Join-Path $env:TEMP "th-missing-$([guid]::NewGuid().ToString('N').Substring(0,8))"
        try {
            (Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $empty } }).Status | Should -Be 200
            $r = (Invoke-ThTApi $srv '/api/requisitions').Json
            $r.data_folder | Should -Be $empty
            $r.folder_exists | Should -BeTrue
            @($r.requisitions).Count | Should -Be 0

            [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $missing } })
            $r = (Invoke-ThTApi $srv '/api/requisitions').Json
            $r.folder_exists | Should -BeFalse
            @($r.requisitions).Count | Should -Be 0
            Test-Path $missing | Should -BeFalse   # reading never creates v1's folder

            [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $v1 } })
            @((Invoke-ThTApi $srv '/api/requisitions').Json.requisitions).Count | Should -Be 2
        } finally {
            [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $v1 } })
            Remove-Item $empty -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'reports an unreadable jobs.json plainly instead of failing' {
        $bad = New-ThTV1DataFolder -Empty
        try {
            Set-Content -LiteralPath (Join-Path $bad 'jobs.json') -Value '{ not json'
            [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $bad } })
            $r = Invoke-ThTApi $srv '/api/requisitions'
            $r.Status | Should -Be 200
            @($r.Json.requisitions).Count | Should -Be 0
            $r.Json.error | Should -Match 'jobs.json'
        } finally {
            [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $v1 } })
            Remove-Item $bad -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Template demo removed' {
    It 'serves no demo routes, actions or screens' {
        (Invoke-ThTApi $srv '/api/system').Status | Should -Be 404
        @((Invoke-ThTApi $srv '/api/actions').Json.actions).Count | Should -Be 0
        foreach ($f in 'jobs.js', 'system.js', 'chat.js') { (Invoke-ThTApi $srv "/$f").Status | Should -Be 404 }
        # No chat (ADR 0001, ticket 01): the framework's chat routes are not shipped.
        (Invoke-ThTApi $srv '/api/chat').Status | Should -Be 404
        foreach ($r in '/api/chat', '/api/chat/stop', '/api/chat/clear') { (Invoke-ThTApi $srv $r -Method POST -Body @{ text = 'hi' }).Status | Should -Be 404 -Because $r }
        $html = (Invoke-ThTApi $srv '/index.html').Body
        $html | Should -Match 'id="view-catalog"'
        $html | Should -Match 'id="view-requisitions"'
        $html | Should -Not -Match 'Chat|Jobs|This machine'
    }
}

Describe 'Default TrueHire data folder' {
    It 'is v1''s default, %APPDATA%\TrueHire, when no folder is set' {
        $appData = Join-Path $env:TEMP "th-appdata-$([guid]::NewGuid().ToString('N').Substring(0,8))"
        New-ThTV1DataFolder -Path (Join-Path $appData 'TrueHire') | Out-Null
        $s = Start-ThTTestServer -AppDataDir $appData
        try {
            (Invoke-ThTApi $s '/api/settings').Json.values.truehire.data_folder | Should -Be ''
            $r = (Invoke-ThTApi $s '/api/requisitions').Json
            $r.data_folder | Should -Be (Join-Path $appData 'TrueHire')
            @($r.requisitions).Count | Should -Be 2
        } finally {
            Stop-ThTTestServer $s
            Remove-Item $appData -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'keeps v2''s own settings, secrets and lock in v2''s data folder, not in v1''s' {
        $s = Start-ThTTestServer -TrueHireDataDir $v1
        try {
            [void](Invoke-ThTApi $s '/api/secrets/probe' -Method POST -Body @{ value = 'x' })
            Join-Path $s.DataDir 'settings.json' | Should -Exist
            Join-Path $s.DataDir 'secrets.json' | Should -Exist
            Join-Path $s.DataDir 'truehire.lock' | Should -Exist
            @(Get-ChildItem -LiteralPath $v1 -Force).Name | Sort-Object | Should -Be @('candidates.json', 'jobs.json', 'kits.json')
        } finally { Stop-ThTTestServer $s }
    }
}

Describe 'One writer per file (ADR 0002)' {
    It 'leaves v1''s Requisition, Kit and Candidate files byte-for-byte unchanged after v2 has run and served requests' {
        foreach ($p in '/api/bootstrap', '/api/catalog', '/api/requisitions', '/api/settings', '/api/secrets', '/api/ai', '/') {
            (Invoke-ThTApi $srv $p).Status | Should -BeLessThan 400
        }
        [void](Invoke-ThTApi $srv '/api/settings' -Method POST -Body @{ truehire = @{ data_folder = $v1 } })
        [void](Invoke-ThTApi $srv '/api/secrets/probe' -Method POST -Body @{ value = 'x' })
        [void](Invoke-ThTApi $srv '/api/quit' -Method POST)
        $srv.Process.WaitForExit(20000) | Should -BeTrue
        $after = Get-ThTFileHashes $v1
        @($after.Keys | Sort-Object) | Should -Be @('candidates.json', 'jobs.json', 'kits.json')
        foreach ($k in $v1Hashes.Keys) { $after[$k] | Should -Be $v1Hashes[$k] -Because "$k must not change" }
    }

    It 'refuses, in code, to write a file named like one of v1''s' {
        $dir = New-ThTV1DataFolder -Empty
        $ps = [PowerShell]::Create()
        try {
            [void]$ps.AddScript({
                param($AppRoot, $Dir)
                $global:ThState = [hashtable]::Synchronized(@{ AppRoot = $AppRoot; DataDir = $Dir; LogFile = (Join-Path $Dir 'log.txt'); Lock = [object]::new() })
                Import-Module (Join-Path $AppRoot 'core\TrueHire.psm1') -Force
                foreach ($n in 'jobs.json', 'Kits.json', 'candidates.json') {
                    try { Write-ThFileAtomic (Join-Path $Dir $n) '[]'; "wrote $n" } catch { "refused $n" }
                }
                try { Write-ThFileAtomic (Join-Path $Dir 'review.json') '[]'; 'wrote review.json' } catch { "refused review.json: $_" }
            }).AddArgument((Join-Path $ThRepoRoot 'app')).AddArgument($dir)
            $out = @($ps.Invoke())
            $out | Should -Be @('refused jobs.json', 'refused Kits.json', 'refused candidates.json', 'wrote review.json')
            @(Get-ChildItem -LiteralPath $dir -Name) | Should -Be @('review.json')
        } finally { $ps.Dispose(); Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
