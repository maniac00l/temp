#Requires -Version 7.0
<#
VI Repack - graphics candidate audit (read-only)
Reads the latest ttdb_graphics one-pack census, then:
Selects textures larger than 854x480 from OpenRage's text inventory.
Exports only those selected hashes from SixNG as native DDS files.
The SixNG DDS result reports its corrected mip count from store layout.
Indexes levels.rpf (reuse if already indexed), builds SixNG material-use data,
and queries which materials/models use each candidate hash.
Writes one compact JSON report plus the raw command outputs.
It does NOT resize, rewrite, replace, or install any TTPF, and does not write to
GameRoot. DDS files and indexes are written only under C:\VI\Repack.
Run:
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File C:\VI\Repack\RUN-GRAPHICS-CANDIDATE-AUDIT.ps1
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = 'C:\VI\Repack'
$SixNG = Join-Path $Root 'tools\SixNG\sixng.exe'
$WorkDir = Join-Path $Root 'working\sixng'
$ReportRoot = Join-Path $Root 'reports\texture-census'
$AuditRoot = Join-Path $Root 'reports\candidate-audit'
$DdsRoot = Join-Path $Root 'exports\audit\SixNG'

function Ensure-Directory([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Invoke-CapturedProcess {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$StdOutPath,
        [Parameter(Mandatory)][string]$StdErrPath,
        [string]$WorkingDirectory = ''
    )
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) {
        throw "Executable not found: $Exe"
    }
    Ensure-Directory (Split-Path -Parent $StdOutPath)
    Ensure-Directory (Split-Path -Parent $StdErrPath)
    
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    foreach ($arg in $Arguments) { [void]$psi.ArgumentList.Add([string]$arg) }
    
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        if (-not $proc.Start()) { throw "Could not start: $Exe" }
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        [System.IO.File]::WriteAllText($StdOutPath, $stdout, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($StdErrPath, $stderr, [System.Text.UTF8Encoding]::new($false))
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOutPath = $StdOutPath
            StdErrPath = $StdErrPath
            StdOut = $stdout
            StdErr = $stderr
        }
    }
    finally { $proc.Dispose() }
}

function Write-Step([string]$Message) {
    Write-Host "`n[$(Get-Date -Format 'HH:mm:ss')] $Message" -ForegroundColor Cyan
}

# --- Locate the previous completed census ------------------------------------
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Workspace not found: $Root" }
if (-not (Test-Path -LiteralPath $SixNG -PathType Leaf)) { throw "SixNG executable not found: $SixNG" }

$report = Get-ChildItem -LiteralPath $ReportRoot -Directory -Filter 'ttdb_graphics_*' -ErrorAction Stop |
    Sort-Object LastWriteTime -Descending |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'one-pack-summary.json') -PathType Leaf } |
    Select-Object -First 1

if (-not $report) { throw "No ttdb_graphics census folder found under $ReportRoot" }

$SummaryPath = Join-Path $report.FullName 'one-pack-summary.json'
$InfoPath = Join-Path $report.FullName 'openrage-info.txt'
if (-not (Test-Path -LiteralPath $InfoPath -PathType Leaf)) { throw "Missing report: $InfoPath" }

$summary = Get-Content -LiteralPath $SummaryPath -Raw | ConvertFrom-Json
$GameRoot = [string]$summary.game_root
$StoreId = [string]$summary.sixng_store_id

if ([string]::IsNullOrWhiteSpace($GameRoot) -or -not (Test-Path -LiteralPath $GameRoot -PathType Container)) {
    throw "The census summary has no valid game_root. Correct game_root in $SummaryPath first."
}
if ([string]::IsNullOrWhiteSpace($StoreId)) { throw "The census summary has no sixng_store_id: $SummaryPath" }

# Verify the original game store still matches the copied test pack.
$SourceStorePath = Join-Path $GameRoot ($StoreId.Replace('/', '\'))
if (-not (Test-Path -LiteralPath $SourceStorePath -PathType Leaf)) { throw "Original store not found: $SourceStorePath" }

$SourceStoreHash = (Get-FileHash -LiteralPath $SourceStorePath -Algorithm SHA256).Hash
if ($SourceStoreHash -ne [string]$summary.input_sha256) { throw 'Original game store no longer matches the recorded SHA256. Stopping.' }

# Guard against accidentally auditing a different test pack.
$InputPath = [string]$summary.input_path
if (-not (Test-Path -LiteralPath $InputPath -PathType Leaf)) { throw "Original test copy not found: $InputPath" }

$CurrentHash = (Get-FileHash -LiteralPath $InputPath -Algorithm SHA256).Hash
if ($CurrentHash -ne [string]$summary.input_sha256) {
    throw 'The current test copy no longer matches the recorded census SHA256. Stopping.'
}

if (Test-Path -LiteralPath ([string]$summary.backup_path) -PathType Leaf) {
    $BackupHash = (Get-FileHash -LiteralPath ([string]$summary.backup_path) -Algorithm SHA256).Hash
    if ($BackupHash -ne $CurrentHash) { throw 'The source backup SHA256 does not match the test copy. Stopping.' }
}

# --- Read OpenRage inventory and select high-resolution 2D candidates ---------
Write-Step 'Parsing OpenRage inventory and selecting textures above the 854x480 profile.'
$rows = [System.Collections.Generic.List[object]]::new()

$pattern = '^\s*(?<index>\d+)\s+(?<hash>hash_[0-9A-Fa-f]{16})\s+(?<width>\d+)x(?<height>\d+)\s+(?<format>\S+)\s+(?<dxgi>0x[0-9A-Fa-f]+)\s+(?<body>.+?)\s+(?<read>yes|no),?\s*(?<miptext>.*)$'

foreach ($line in Get-Content -LiteralPath $InfoPath) {
    $m = [regex]::Match($line, $pattern)
    if (-not $m.Success) { continue }
    
    $w = [int]$m.Groups['width'].Value
    $h = [int]$m.Groups['height'].Value
    if ($w -le 854 -and $h -le 480) { continue }
    
    $mipCount = $null
    $mm = [regex]::Match($m.Groups['miptext'].Value, '(?<mips>\d+)\s+mip\(s\)')
    if ($mm.Success) { $mipCount = [int]$mm.Groups['mips'].Value }
    
    $body = $m.Groups['body'].Value.Trim()
    $rows.Add([pscustomobject]@{
        index = [int]$m.Groups['index'].Value
        hash = $m.Groups['hash'].Value.ToLowerInvariant()
        hash64 = $m.Groups['hash'].Value.Substring(5).ToLowerInvariant()
        width = $w
        height = $h
        format = $m.Groups['format'].Value
        dxgi = $m.Groups['dxgi'].Value
        body = $body
        openrage_read = $m.Groups['read'].Value
        openrage_mips = $mipCount
        has_bcpack_coder = ($body -match 'BC[1-7] coder')
        requires_bc7_encode = ($m.Groups['format'].Value -match '^Bc7')
    })
}

$candidates = @($rows | Sort-Object index)
if ($candidates.Count -eq 0) { throw 'No textures above 854x480 were parsed. Check the OpenRage info format.' }

$hashArg = (($candidates | ForEach-Object { $_.hash64 }) -join ',')

$JobId = 'ttdb_graphics_candidate_audit_{0}' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
$AuditDir = Join-Path $AuditRoot $JobId
$DdsDir = Join-Path $DdsRoot $JobId

Ensure-Directory $AuditDir
Ensure-Directory $DdsDir
Ensure-Directory $WorkDir

$env:SIXNG_GAME = $GameRoot
$env:SIXNG_WORK = $WorkDir

# --- SixNG: exact stored mip count and lossless source DDS --------------------
Write-Step "SixNG: exporting $($candidates.Count) candidate hashes as native DDS (all stored mips)."
$dds = Invoke-CapturedProcess -Exe $SixNG `
    -Arguments @('ttpf', $StoreId, '--hash', $hashArg, '--tex', 'dds', '--out', $DdsDir) `
    -StdOutPath (Join-Path $AuditDir 'sixng-candidate-dds.stdout.json') `
    -StdErrPath (Join-Path $AuditDir 'sixng-candidate-dds.stderr.txt') `
    -WorkingDirectory $Root

if ($dds.ExitCode -ne 0) { throw "SixNG targeted DDS export failed with exit code $($dds.ExitCode). See $($dds.StdErrPath)" }
try { $ddsResults = @($dds.StdOut | ConvertFrom-Json) }
catch { throw "SixNG DDS output was not valid JSON. See $($dds.StdOutPath)" }

# --- SixNG: build material/model usage for levels.rpf --------------------------
Write-Step 'SixNG: indexing levels.rpf (reuses a current index if present).'
$index = Invoke-CapturedProcess -Exe $SixNG `
    -Arguments @('index', 'levels') `
    -StdOutPath (Join-Path $AuditDir 'sixng-index-levels.stdout.json') `
    -StdErrPath (Join-Path $AuditDir 'sixng-index-levels.stderr.txt') `
    -WorkingDirectory $Root

if ($index.ExitCode -ne 0) { throw "SixNG index levels failed with exit code $($index.ExitCode). See $($index.StdErrPath)" }

Write-Step 'SixNG: building material-to-texture usage index for levels.rpf.'
$usersBuild = Invoke-CapturedProcess -Exe $SixNG `
    -Arguments @('texture-users', 'levels') `
    -StdOutPath (Join-Path $AuditDir 'sixng-texture-users-build.stdout.json') `
    -StdErrPath (Join-Path $AuditDir 'sixng-texture-users-build.stderr.txt') `
    -WorkingDirectory $Root

if ($usersBuild.ExitCode -ne 0) { throw "SixNG texture-users build failed with exit code $($usersBuild.ExitCode). See $($usersBuild.StdErrPath)" }

# --- Query material slots and example model names for every candidate ----------
Write-Step "SixNG: querying material/model uses for $($candidates.Count) texture hashes."
$usageByHash = [ordered]@{}
$counter = 0

foreach ($candidate in $candidates) {
    $counter++
    Write-Progress -Activity 'Querying texture users' -Status "$counter / $($candidates.Count): $($candidate.hash)" -PercentComplete (($counter / $candidates.Count) * 100)
    
    $safeHash = $candidate.hash64
    $query = Invoke-CapturedProcess -Exe $SixNG `
        -Arguments @('texture-users', '--texture', $safeHash) `
        -StdOutPath (Join-Path $AuditDir "texture-users-$safeHash.stdout.json") `
        -StdErrPath (Join-Path $AuditDir "texture-users-$safeHash.stderr.txt") `
        -WorkingDirectory $Root

    if ($query.ExitCode -eq 0) {
        try { $usageByHash[$safeHash] = ($query.StdOut | ConvertFrom-Json -AsHashtable) }
        catch { $usageByHash[$safeHash] = @{ parse_error = 'Texture-users output was not valid JSON'; stdout_file = $query.StdOutPath } }
    }
    else {
        $usageByHash[$safeHash] = @{ exit_code = $query.ExitCode; stdout_file = $query.StdOutPath; stderr_file = $query.StdErrPath }
    }
}
Write-Progress -Activity 'Querying texture users' -Completed

# Join the SixNG corrected mip-count results to the OpenRage inventory.
$ddsByHash = @{}
foreach ($item in $ddsResults) {
    if ($item.hash) { $ddsByHash[[string]$item.hash] = $item }
}

$joined = foreach ($candidate in $candidates) {
    $ddsItem = $ddsByHash[$candidate.hash64]
    [pscustomobject]@{
        index = $candidate.index
        hash = $candidate.hash
        width = $candidate.width
        height = $candidate.height
        format = $candidate.format
        dxgi = $candidate.dxgi
        openrage_body = $candidate.body
        openrage_mips = $candidate.openrage_mips
        sixng_mips = if ($ddsItem) { $ddsItem.mips } else { $null }
        mip_count_differs = if ($ddsItem -and $candidate.openrage_mips -ne $null) { ([int]$candidate.openrage_mips -ne [int]$ddsItem.mips) } else { $null }
        sixng_partial = if ($ddsItem) { $ddsItem.partial } else { $null }
        sixng_undecoded_bytes = if ($ddsItem) { $ddsItem.undecoded_bytes } else { $null }
        sixng_dds = if ($ddsItem) { $ddsItem.dds } else { $null }
        has_bcpack_coder = $candidate.has_bcpack_coder
        requires_bc7_encode = $candidate.requires_bc7_encode
        conversion_gate = if ($candidate.has_bcpack_coder) { 'EXCLUDE_BCPACK_CODED_UNTIL_DECODE_IS_PROVEN' } elseif ($candidate.requires_bc7_encode) { 'ZLIB_ONLY_BUT_BC7_ENCODER_FEATURE_MUST_BE_CHECKED' } else { 'ZLIB_ONLY_CANDIDATE_REQUIRES_MATERIAL_ROLE_REVIEW' }
        material_users = if ($usageByHash.Contains($candidate.hash64)) { $usageByHash[$candidate.hash64].materials } else { $null }
    }
}

$audit = [ordered]@{
    format = 'vi-repack-graphics-candidate-audit-v1'
    created_local = (Get-Date).ToString('o')
    source_census_dir = $report.FullName
    input_path = $InputPath
    input_sha256 = $CurrentHash
    game_root = $GameRoot
    sixng_store_id = $StoreId
    candidate_profile = [ordered]@{ max_width = 854; max_height = 480; preserve_aspect_ratio = $true }
    candidate_count = $candidates.Count
    zlib_only_candidate_count = @($candidates | Where-Object { -not $_.has_bcpack_coder }).Count
    bcpack_coded_candidate_count = @($candidates | Where-Object { $_.has_bcpack_coder }).Count
    bc7_encoder_candidate_count = @($candidates | Where-Object { $_.requires_bc7_encode }).Count
    candidates = @($joined)
    sixng_index_levels_exit_code = $index.ExitCode
    sixng_texture_users_build_exit_code = $usersBuild.ExitCode
    sixng_dds_exit_code = $dds.ExitCode
    sixng_usage_by_hash = $usageByHash
    dds_export_dir = $DdsDir
    note = 'Read-only audit. No texture was resized and no TTPF or game file was changed.'
}

$AuditPath = Join-Path $AuditDir 'graphics-candidate-audit.json'
$audit | ConvertTo-Json -Depth 80 | Set-Content -LiteralPath $AuditPath -Encoding utf8

$csvPath = Join-Path $AuditDir 'graphics-candidates.csv'
$joined | Select-Object index,hash,width,height,format,dxgi,openrage_body,openrage_mips,sixng_mips,mip_count_differs,has_bcpack_coder,requires_bc7_encode,conversion_gate |
    Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8

Write-Host ''
Write-Host 'CANDIDATE AUDIT COMPLETE' -ForegroundColor Green
Write-Host "Candidates: $($candidates.Count)"
Write-Host "Audit JSON: $AuditPath"
Write-Host "Candidate CSV: $csvPath"
Write-Host "DDS exports: $DdsDir"
Write-Host ''
Write-Host 'Commit only graphics-candidate-audit.json and graphics-candidates.csv to the GitHub handoff.' -ForegroundColor Yellow
Write-Host 'The DDS files can remain local; they are source evidence, not converted game assets.' -ForegroundColor Yellow
Write-Host 'No texture was resized, no TTPF was rebuilt, and no game file was changed.' -ForegroundColor Green
