# TrueHire core module. Imported into the main runspace, every request-pool runspace and every background runspace.
# Load order: core\*.ps1 (registries + helpers) first, then the extension folders, which register themselves:
#   routes\*.ps1   Register-ThRoute    (HTTP API)
#   actions\*.ps1  Register-ThAction   (jobs the UI can run, core\Jobs.ps1)
# Shared state lives in $global:ThState (a synchronized hashtable created by Start-TrueHire.ps1). Keep only data in it:
# scriptblocks are bound to the runspace that created them, so registries are rebuilt per runspace by this loader.
$script:ThAppRoot = Split-Path $PSScriptRoot -Parent

foreach ($f in Get-ChildItem (Join-Path $PSScriptRoot '*.ps1') | Sort-Object Name) { . $f.FullName }
foreach ($dir in 'routes', 'actions') {
    foreach ($f in Get-ChildItem (Join-Path $script:ThAppRoot "$dir\*.ps1") -ErrorAction SilentlyContinue | Sort-Object Name) { . $f.FullName }
}

Export-ModuleMember -Function *
