# Reading TrueHire (v1) data: the shipped Catalog and the files in v1's data folder.
#
# One writer per file (docs\adr\0002): v1 owns jobs.json, kits.json and candidates.json. v2 only ever READS them, for
# context. Nothing in v2 may write them - Write-ThFileAtomic refuses those names (Assert-ThNotV1File).

$script:ThV1OwnedFiles = @('jobs.json', 'kits.json', 'candidates.json')

# The TrueHire (v1) data folder. Empty = v1's default, %APPDATA%\TrueHire. No auto-detection of portable or exe
# data folders: point this at one by hand.
Register-ThSetting -Section truehire -Name data_folder -Default ''

function Get-ThTrueHireDataFolder {
    $set = [string](Get-ThSetting truehire data_folder)
    if ($set.Trim()) { return [Environment]::ExpandEnvironmentVariables($set.Trim()) }
    Join-Path $env:APPDATA 'TrueHire'
}

function Get-ThRequisitions {
    <# { data_folder, folder_exists, requisitions[], error } from v1's jobs.json. Only Requisition fields leave here. #>
    $folder = Get-ThTrueHireDataFolder
    $out = [ordered]@{ data_folder = $folder; folder_exists = [IO.Directory]::Exists($folder); requisitions = @(); error = $null }
    if (-not $out.folder_exists) { return $out }
    try { $jobs = Read-ThJsonFile (Join-Path $folder 'jobs.json') }
    catch { $out.error = "jobs.json could not be read: $($_.Exception.Message)"; return $out }
    # An old v1 save bug could wrap the array as { value: [...], Count: n }.
    if ($jobs -and -not ($jobs -is [array]) -and $jobs.PSObject.Properties.Name -contains 'value') { $jobs = $jobs.value }
    $out.requisitions = @(foreach ($j in @($jobs)) {
        if (-not $j -or -not $j.id) { continue }
        [ordered]@{
            id = [string]$j.id; req_number = [string]$j.reqNumber; title = [string]$j.title; status = [string]$j.status
            department = [string]$j.department; location = [string]$j.location; openings = $j.openings
            target_hire_date = [string]$j.targetHireDate
        }
    })
    $out
}

function Assert-ThNotV1File([string]$Path) {
    <# Throws when $Path names a file v1 owns. Called by every v2 file write. #>
    $leaf = [IO.Path]::GetFileName($Path)
    if ($script:ThV1OwnedFiles -contains $leaf.ToLowerInvariant()) {
        throw [InvalidOperationException]"v2 never writes v1's $leaf (one writer per file, ADR 0002): $Path"
    }
}

function Read-ThJsonList([string]$Path, [string]$Property) {
    <# The non-empty items of a v2 file's list property ($doc.<Property>), or an empty array when the file is missing.
       Throws when it is unreadable. Shared by the Review list and Authored Questions. #>
    $doc = Read-ThJsonFile $Path
    if (-not $doc) { return , @() }
    , @(@($doc.$Property) | Where-Object { $_ })
}

function Write-ThJsonDocument([string]$Path, $Document, [int]$Depth = 10) {
    <# Writes one of v2's own JSON files whole, creating its folder, through Write-ThFileAtomic (which refuses v1's
       files). Callers hold $ThState.Lock around their read-modify-write. #>
    $dir = Split-Path $Path -Parent
    if (-not [IO.Directory]::Exists($dir)) { [void][IO.Directory]::CreateDirectory($dir) }
    Write-ThFileAtomic $Path (ConvertTo-Json -InputObject $Document -Depth $Depth)
}

function Get-ThCatalogPath {
    <# The shipped Catalog: v1's data\categories.json, next to the v2 folder. #>
    Join-Path (Split-Path (Split-Path $ThState.AppRoot -Parent) -Parent) 'data\categories.json'
}

function Read-ThJsonFile([string]$Path) {
    <# Parsed JSON, or $null when the file is missing. Read-only: opened with FileShare.ReadWrite so v1 can keep
       working on it, and never written back. Throws on unreadable JSON. #>
    if (-not [IO.File]::Exists($Path)) { return $null }
    $fs = [IO.FileStream]::new($Path, 'Open', 'Read', 'ReadWrite')
    try { $text = [IO.StreamReader]::new($fs, [Text.Encoding]::UTF8, $true).ReadToEnd() } finally { $fs.Dispose() }
    if (-not $text.Trim()) { return $null }
    $text | ConvertFrom-Json
}

function Read-ThCatalog {
    <# The parsed Catalog (data\categories.json). Throws when it is missing or unreadable. Read it once per request
       and pass it to the Get-ThCatalog* / Get-ThComparisonQuestions helpers through -Catalog. #>
    $cat = Read-ThJsonFile (Get-ThCatalogPath)
    if (-not $cat) { throw "The Catalog was not found at $(Get-ThCatalogPath)" }
    $cat
}

function Get-ThCatalogCategories($Catalog) {
    <# The Catalog's Categories as { id, name, description }, in Catalog order. -Catalog defaults to Read-ThCatalog. #>
    $cat = if ($Catalog) { $Catalog } else { Read-ThCatalog }
    $out = foreach ($c in @($cat.categories)) {
        $name = if ($c.displayName) { $c.displayName } else { $c.name }
        [ordered]@{ id = [string]$c.id; name = [string]$name; description = [string]$c.description }
    }
    , @($out)
}

function Get-ThCatalogCategory([string]$Id, $Catalog) {
    <# One Catalog Category with its Questions: { id, name, description, questions[{probe, guide}] }, or $null.
       -Catalog defaults to Read-ThCatalog. #>
    $cat = if ($Catalog) { $Catalog } else { Read-ThCatalog }
    $c = @($cat.categories) | Where-Object { [string]$_.id -eq $Id } | Select-Object -First 1
    if (-not $c) { return $null }
    $name = if ($c.displayName) { $c.displayName } else { $c.name }
    [ordered]@{ id = [string]$c.id; name = [string]$name; description = [string]$c.description
        questions = @(foreach ($q in @($c.questions)) { if ($q.probe) { [ordered]@{ probe = [string]$q.probe; guide = [string]$q.guide } } }) }
}

function Get-ThRequisition([string]$Id) {
    <# One of v1's Requisitions by id (the fields Get-ThRequisitions exposes), or $null. #>
    @((Get-ThRequisitions).requisitions) | Where-Object { $_.id -eq $Id } | Select-Object -First 1
}
