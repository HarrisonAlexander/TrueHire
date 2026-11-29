# The app window with and without the WebView2 Runtime, seen from a real launch. The server is started with stub programs
# for the window host and the default browser (-WindowHostPath / -BrowserPath), so nothing real opens: each stub writes
# the arguments it was started with to a file next to it.
BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    $script:work = Join-Path $env:TEMP "th-win-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    New-Item -ItemType Directory -Force $work | Out-Null

    function New-ThTStubProgram([string]$Name) {
        $dir = Join-Path $work "$Name-$([guid]::NewGuid().ToString('N').Substring(0,6))"
        New-Item -ItemType Directory -Force $dir | Out-Null
        $stub = Join-Path $dir "$Name.cmd"
        [IO.File]::WriteAllText($stub, "@echo %*>`"$dir\args.txt`"`r`n", [Text.Encoding]::ASCII)
        [pscustomobject]@{ Path = $stub; ArgsFile = Join-Path $dir 'args.txt' }
    }
    function Wait-ThTStubArgs($Stub, [int]$TimeoutSec = 20) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path $Stub.ArgsFile) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec) { Start-Sleep -Milliseconds 100 }
        Start-Sleep -Milliseconds 300
        if (Test-Path $Stub.ArgsFile) { (Get-Content $Stub.ArgsFile -Raw).Trim() }
    }
    function Start-ThTWindowServer([string]$Window, [string]$WebView2Version, $WindowHost, $Browser) {
        Start-ThTTestServer -Window $Window -Arguments @('-WebView2Version', $WebView2Version,
            '-WindowHostPath', "`"$($WindowHost.Path)`"", '-BrowserPath', "`"$($Browser.Path)`"")
    }
}
AfterAll { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Opening the app window' {
    BeforeEach {
        $script:windowHost = New-ThTStubProgram 'windowhost'
        $script:browser = New-ThTStubProgram 'browser'
    }
    AfterEach { Stop-ThTTestServer $srv }

    It 'opens its own window on the tokened URL when the WebView2 Runtime is present' {
        $script:srv = Start-ThTWindowServer App '131.0.2903.70' $windowHost $browser
        $a = Wait-ThTStubArgs $windowHost
        $a | Should -Match '-STA'
        $a | Should -Match ([regex]::Escape((Join-Path $ThRepoRoot 'app\window\Show-ThWindow.ps1')))
        $a | Should -Match ([regex]::Escape("-Url `"$($srv.Url)`""))
        $a | Should -Match ([regex]::Escape("-Icon `"$(Join-Path $ThRepoRoot 'app\ui\icon.ico')`""))
        $a | Should -Match ([regex]::Escape("-DataDir `"$(Join-Path $srv.DataDir "webview-$($srv.Port)")`""))
        Test-Path $browser.ArgsFile | Should -BeFalse
    }

    It 'falls back to the default browser when the WebView2 Runtime is missing' {
        $script:srv = Start-ThTWindowServer App 'None' $windowHost $browser
        Wait-ThTStubArgs $browser | Should -Be $srv.Url
        Test-Path $windowHost.ArgsFile | Should -BeFalse
    }

    It 'uses the default browser when asked to' {
        $script:srv = Start-ThTWindowServer Browser '131.0.2903.70' $windowHost $browser
        Wait-ThTStubArgs $browser | Should -Be $srv.Url
        Test-Path $windowHost.ArgsFile | Should -BeFalse
    }
}

Describe 'Window host prerequisites' {
    It 'ships the WebView2 SDK assemblies and a loader per architecture' {
        foreach ($f in 'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll', 'x64\WebView2Loader.dll', 'x86\WebView2Loader.dll', 'arm64\WebView2Loader.dll') {
            Join-Path $ThRepoRoot "app\window\lib\$f" | Should -Exist
        }
    }

    It 'has an icon that .NET Framework can load at small sizes' {
        $out = & $ThPowerShell -NoProfile -Command "Add-Type -AssemblyName System.Drawing; (New-Object Drawing.Icon '$ThRepoRoot\app\ui\icon.ico', 16, 16).ToBitmap().Width"
        $out | Should -Be '16'
    }
}

Describe 'Window host script' {
    It 'declares its native helpers under the namespace it calls them by' {
        # A scaffold rename once left "-Namespace Nw" beside [Th.WindowNative] calls: the host threw on start and the
        # app silently fell back to the browser. The window tests inject a fake host, so check the real one's source.
        $src = Get-Content (Join-Path $PSScriptRoot '..\app\window\Show-ThWindow.ps1') -Raw
        $declared = [regex]::Match($src, 'Add-Type -Namespace (\w+) -Name WindowNative').Groups[1].Value
        $declared | Should -Not -BeNullOrEmpty
        $used = @([regex]::Matches($src, '\[(\w+)\.WindowNative\]') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $used | Should -Be @($declared)
    }
}
