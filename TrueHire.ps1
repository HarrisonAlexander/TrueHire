<#
TrueHire.ps1 - entry point for TrueHire.

Loads WPF assemblies, dot-sources the library + view scripts, hydrates the
data model from %APPDATA%\TrueHire\* (seeded on first run from .\data),
then shows the main shell. Run from a PowerShell prompt:

    powershell -ExecutionPolicy Bypass -File .\TrueHire.ps1

The script is intentionally tiny - everything view-related lives under .\views
and the shared resources / data layer under .\lib.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
# Strict-mode "Latest" trips on JSON-loaded objects with absent optional
# properties (e.g. a kit without a `type` field, partial settings). The view
# code was built to tolerate those - leave strict mode off so missing
# properties read as $null instead of throwing.

# ---------- Locate root and load WPF assemblies ----------
$Script:RootDir = Split-Path -Parent $PSCommandPath

# Writable base for logs\ and outputs\. The MSI ships installed.flag next to
# this script because Program Files is read-only for normal users, so an
# installed copy writes them under %APPDATA%\TrueHire\ instead.
$Script:StateDir = if (Test-Path -LiteralPath (Join-Path $Script:RootDir 'installed.flag')) {
    Join-Path $env:APPDATA 'TrueHire'
} else { $Script:RootDir }

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml
Add-Type -AssemblyName System.Windows.Forms

# Pin a stable AppUserModelID so the taskbar groups our window separately
# from other PowerShell hosts.
try {
    Add-Type -Namespace _SM -Name Shell -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll", SetLastError=true)]
public static extern int SetCurrentProcessExplicitAppUserModelID(
    [System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.LPWStr)] string AppID);
'@ -ErrorAction SilentlyContinue
    [void][_SM.Shell]::SetCurrentProcessExplicitAppUserModelID('TrueHire.App.v3')
} catch { }

# No console window. Started directly (e.g. "Run with PowerShell"), this
# process owns a console of its own, which Windows 11 shows as a Windows
# Terminal tab that cannot be hidden from inside. So restart once with
# Start-Process -WindowStyle Hidden (a hidden start is never handed to Windows
# Terminal) and exit. Skipped when the console is shared with another process
# (a terminal the user typed the command into), when there is no console
# (TrueHire.exe starts PowerShell with CreateNoWindow), and when
# TRUEHIRE_HIDDEN_HOST is set (Run-TrueHire.cmd and the restart itself).
if (-not $env:TRUEHIRE_HIDDEN_HOST) {
    try {
        Add-Type -Namespace _SM -Name Console -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern System.IntPtr GetConsoleWindow();
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern uint GetConsoleProcessList(uint[] list, uint count);
'@ -ErrorAction SilentlyContinue
        if ([_SM.Console]::GetConsoleWindow() -ne [IntPtr]::Zero -and
            [_SM.Console]::GetConsoleProcessList((New-Object UInt32[] 4), 4) -le 1) {   # no [uint] accelerator in 5.1
            $env:TRUEHIRE_HIDDEN_HOST = '1'   # inherited by the restart
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ('"{0}"' -f $PSCommandPath))
            exit
        }
    } catch { }
}

# ---------- Dot-source library + views ----------
. (Join-Path $Script:RootDir 'lib\Logging.ps1')
. (Join-Path $Script:RootDir 'lib\Theme.ps1')
. (Join-Path $Script:RootDir 'lib\Data.ps1')
. (Join-Path $Script:RootDir 'lib\Export.ps1')
. (Join-Path $Script:RootDir 'lib\Helpers.ps1')
. (Join-Path $Script:RootDir 'lib\HtmlOutput.ps1')
. (Join-Path $Script:RootDir 'lib\ReportExcel.ps1')
. (Join-Path $Script:RootDir 'lib\Secrets.ps1')
. (Join-Path $Script:RootDir 'lib\Ai.ps1')
. (Join-Path $Script:RootDir 'lib\Generator.ps1')
. (Join-Path $Script:RootDir 'views\Shell.ps1')
. (Join-Path $Script:RootDir 'views\Dashboard.ps1')
. (Join-Path $Script:RootDir 'views\JobReqs.ps1')
. (Join-Path $Script:RootDir 'views\InterviewKits.ps1')
. (Join-Path $Script:RootDir 'views\Candidates.ps1')
. (Join-Path $Script:RootDir 'views\Analytics.ps1')
. (Join-Path $Script:RootDir 'views\QuestionLibrary.ps1')
. (Join-Path $Script:RootDir 'views\Settings.ps1')
. (Join-Path $Script:RootDir 'views\GenerateQuestions.ps1')

# Before any module autoloads: drop PowerShell 7's module folders inherited from
# a pwsh window (see Get-WindowsPowerShellModulePath), or Import fails to unzip.
$env:PSModulePath = Get-WindowsPowerShellModulePath $env:PSModulePath

# ---------- Boot ----------
Initialize-TrueHireApp
Write-TrueHireSessionBanner
Register-TrueHireExceptionHandlers

try {
    $Data = Load-TrueHireData
    Write-TrueHireLog -Level INFO -Source 'Boot' -Message (
        "Loaded {0} jobs, {1} kits, {2} candidates from {3}" -f `
        $Data.Jobs.Count, $Data.Kits.Count, $Data.Candidates.Count, $Script:UserDataDir
    )
} catch {
    Write-TrueHireLog -Level FATAL -Source 'Boot' -Message 'Data load failed' -Exception $_.Exception
    throw
}

# Friendly first-run message in the console
Write-Host ""
Write-Host "  TrueHire" -ForegroundColor Cyan
Write-Host "  Loaded $($Data.Jobs.Count) job requisitions, $($Data.Candidates.Count) candidates, $($Data.Kits.Count) interview kits."
Write-Host "  User data: $Script:UserDataDir"
Write-Host "  Log file:  $(Get-TrueHireLogPath)"
Write-Host ""

try {
    Show-TrueHireShell -Data $Data
    Write-TrueHireLog -Level INFO -Source 'Boot' -Message 'Shell closed cleanly.'
} catch {
    Write-TrueHireLog -Level FATAL -Source 'Boot' -Message 'Shell threw on ShowDialog' -Exception $_.Exception
    throw
}
