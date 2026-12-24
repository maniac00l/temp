#Requires -Version 7.0
<#
VI Repack - graphics candidate audit (read-only)
Reads the latest completed ttdb_graphics census, validates the OpenRage
inventory, exports only selected hashes as native DDS, and records material
usage in levels.rpf. No TTPF or game file is modified.
Run from C:\VI\Repack using the companion CMD launcher.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Configuration ---
$Root = 'C:\VI\Repack'
$SixNG = Join-Path $Root 'tools\SixNG\sixng.exe'
$WorkDir = Join-Path $Root 'working\sixng'
$ReportRoot = Join-Path $Root 'reports\texture-census'
$AuditRoot = Join-Path $Root 'reports\candidate-audit'
$DdsRoot = Join-Path $Root 'exports\audit\SixNG'

# --- Overall Progress Bar Setup ---
$ProgressActivity = 'VI Repack Graphics Candidate Audit'
function Set-Progress([int]$Percent, [string]$Status) {
    Write-Progress -Activity $ProgressActivity -Status $Status -PercentComplete $Percent
}

function Ensure-Directory([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

# Safely captures external process output without deadlocking on large streams
function Invoke-CapturedProcess {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][string]$StdOutPath,
        [Parameter(Mandatory)][string]$StdErrPath,
        [string]$WorkingDirectory = ''
    )
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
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
        # Async read prevents deadlocks if SixNG outputs massive amounts of text
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        
        [System.IO.File]::WriteAllText($StdOutPath, $stdout, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($StdErrPath, $stderr, [System.Text.UTF8Encoding]::new($false))
        
        return [pscustomobject]@{ 
            ExitCode=$proc.ExitCode
            StdOutPath=$StdOutPath
            StdErrPath=$StdErrPath
            StdOut=$stdout
            StdErr=$stderr 
        }
    }
    finally { $proc.Dispose() }
}

function Write-Step([string]$Message) {
    Write-Host "`n[$(Get-Date -Format 'HH:mm:ss')] $Message" -ForegroundColor Cyan
}

# --- Main Execution Block (Wrapped in try/finally to guarantee UI cleanup) ---
try {
    Set-Progress 0 'Starting preflight checks...'

    # ---- Preflight: locate census and verify all source copies -------------------
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Workspace not found: $Root" }
    if (-not (Test-Path -LiteralPath $SixNG -PathType Leaf)) { throw "SixNG executable not found: $SixNG" }
    if (-not (Test-Path -LiteralPath $ReportRoot -PathType Container)) { throw "Census folder not found: $ReportRoot" }

    $report = Get-ChildItem -LiteralPath $ReportRoot -Directory -Filter 'ttdb_graphics_*' -ErrorAction Stop |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'one-pack-summary.json') -PathType Leaf } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1

    if (-not $report) { throw "No completed ttdb_graphics census found under $ReportRoot" }

    $SummaryPath = Join-Path $report.FullName 'one-pack-summary.json'
    $InfoPath = Join-Path $report.FullName 'openrage-info.txt'
    if (-not (Test-Path -LiteralPath $InfoPath -PathType Leaf)) { throw "Missing OpenRage inventory: $InfoPath" }

    $summary = Get-Content -LiteralPath $SummaryPath -Raw | ConvertFrom-Json
    $GameRoot = [string]$summary.game_root
    $StoreId = [string]$summary.sixng_store_id
    $InputPath = [string]$summary.input_path
    $ExpectedHash = ([string]$summary.input_sha256).ToUpperInvariant()

    if ([string]::IsNullOrWhiteSpace($GameRoot) -or -not (Test-Path -LiteralPath $GameRoot -PathType Container)) { throw "Invalid game_root in $SummaryPath" }
    if ([string]::IsNullOrWhiteSpace($StoreId)) { throw "Missing sixng_store_id in $SummaryPath" }
    if ($ExpectedHash -notmatch '^[0-9A-Fa-f]{64}$') { throw "Invalid input_sha256 in $SummaryPath" }
    if (-not (Test-Path -LiteralPath $InputPath -PathType Leaf)) { throw "Census test copy not found: $InputPath" }

    $SourceStorePath = Join-Path $GameRoot ($StoreId.Replace('/', ''))
    if (-not (Test-Path -LiteralPath $SourceStorePath -PathType Leaf)) { throw "Original game store not found: $SourceStorePath" }
    if ((Get-FileHash -LiteralPath $InputPath -Algorithm SHA256).Hash.ToUpperInvariant() -ne $ExpectedHash) { throw 'Census test-copy SHA256 mismatch. Stopping.' }
    if ((Get-FileHash -LiteralPath $SourceStorePath -Algorithm SHA256).Hash.ToUpperInvariant() -ne $ExpectedHash) { throw 'Original game-store SHA256 mismatch. Stopping.' }
    if (-not [string]::IsNullOrWhiteSpace([string]$summary.backup_path)) {
        if (-not (Test-Path -LiteralPath ([string]$summary.backup_path) -PathType Leaf)) { throw 'Recorded source backup is missing. Stopping.' }
        if ((Get-FileHash -LiteralPath ([string]$summary.backup_path) -Algorithm SHA256).Hash.ToUpperInvariant() -ne $ExpectedHash) { throw 'Source-backup SHA256 mismatch. Stopping.' }
    }

    Set-Progress 10 'Validating OpenRage inventory and selecting textures...'

    # ---- Parse inventory. DXGI is parenthesized in OpenRage output: (0x313). ----
    Write-Step 'Validating OpenRage inventory and selecting textures above 854x480.'
    $inventoryText = Get-Content -LiteralPath $InfoPath
    $headerMatch = [regex]::Match(($inventoryText -join "`n"), '(?m)^.?:\s(?<count>\d+)\s+texture(s)\s+for\s+')
    if (-not $headerMatch.Success) { throw 'Could not read the texture count from the OpenRage inventory header.' }
    $expectedRows = [int]$headerMatch.Groups['count'].Value

    # Strict regex matching the exact OpenRage column layout. 
    # Uses greedy '.+' for body to prevent early stopping if body text contains 'yes' or 'no'.
    $pattern = '^\s*(?<index>\d+)\s+(?<hash>hash_[0-9A-Fa-f]{16})\s+(?<width>\d+)x(?<height>\d+)\s+(?<format>\S+)\s+\((?<dxgi>0x[0-9A-Fa-f]+)\)\s+(?<body>.+)\s+(?<read>yes|no),\s*(?<miptext>.*)$'
    $rows = [System.Collections.Generic.List[object]]::new()
    $unparsed = [System.Collections.Generic.List[string]]::new()

    foreach ($line in $inventoryText) {
        if ($line -notmatch '^\s*\d+\s+hash_[0-9A-Fa-f]{16}\s+') { continue }
        $m = [regex]::Match($line, $pattern)
        if (-not $m.Success) { $unparsed.Add($line); continue }
        
        $w = [int]$m.Groups['width'].Value
        $h = [int]$m.Groups['height'].Value
        $mm = [regex]::Match($m.Groups['miptext'].Value, '(?<mips>\d+)\s+mip(s)')
        if (-not $mm.Success) { $unparsed.Add($line); continue }
        
        $body = $m.Groups['body'].Value.Trim()
        $rows.Add([pscustomobject]@{
            index=[int]$m.Groups['index'].Value
            hash=$m.Groups['hash'].Value.ToLowerInvariant()
            hash64=$m.Groups['hash'].Value.Substring(5).ToLowerInvariant()
            width=$w; height=$h; format=$m.Groups['format'].Value; dxgi=$m.Groups['dxgi'].Value
            body=$body; openrage_read=$m.Groups['read'].Value; openrage_mips=[int]$mm.Groups['mips'].Value
            has_bcpack_coder=($body -match 'BC[1-7] coder')
            requires_bc7_encode=($m.Groups['format'].Value -match '^Bc7')
        })
    }

    if ($unparsed.Count -gt 0) { throw "Inventory validation failed: $($unparsed.Count) texture rows could not be parsed. No export was started." }
    if ($rows.Count -ne $expectedRows) { throw "Inventory row-count mismatch: header says $expectedRows, parser found $($rows.Count). No export was started." }

    $candidates = @($rows | Where-Object { $_.width -gt 854 -or $_.height -gt 480 } | Sort-Object index)
    if ($candidates.Count -eq 0) { throw 'No textures meet the >854x480 profile. No export was started.' }

    $hashes = @($candidates | ForEach-Object { $_.hash64 })
    if (@($hashes | Sort-Object -Unique).Count -ne $hashes.Count) { throw 'Duplicate candidate hashes detected. No export was started.' }
    $hashArg = $hashes -join ','

    # ---- Begin output only after all source and parser gates have passed ----------
    $JobId = 'ttdb_graphics_candidate_audit_{0}' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
    $AuditDir = Join-Path $AuditRoot $JobId
    $DdsDir = Join-Path $DdsRoot $JobId
    Ensure-Directory $AuditDir
    Ensure-Directory $DdsDir
    Ensure-Directory $WorkDir

    $env:SIXNG_GAME = $GameRoot
    $env:SIXNG_WORK = $WorkDir

    Set-Progress 25 'Exporting selected hashes as native DDS...'
    Write-Step "SixNG: exporting $($candidates.Count) selected hashes as native DDS."
    $dds = Invoke-CapturedProcess -Exe $SixNG -Arguments @('ttpf', $StoreId, '--hash', $hashArg, '--tex', 'dds', '--out', $DdsDir) `
        -StdOutPath (Join-Path $AuditDir 'sixng-candidate-dds.stdout.json') `
        -StdErrPath (Join-Path $AuditDir 'sixng-candidate-dds.stderr.txt') -WorkingDirectory $Root
        
    if ($dds.ExitCode -ne 0) { throw "SixNG DDS export failed (exit $($dds.ExitCode)). Review $($dds.StdErrPath)" }

    try { $ddsResults = @($dds.StdOut | ConvertFrom-Json) } catch { throw "SixNG DDS output was not valid JSON. Review $($dds.StdOutPath)" }
    if ($ddsResults.Count -ne $candidates.Count) { throw "DDS result count mismatch: requested $($candidates.Count), received $($ddsResults.Count). Stop; do not use these exports." }

    $ddsByHash = @{}
    foreach ($item in $ddsResults) {
        if (-not $item.hash) { throw 'A DDS result has no hash field. Stop; exports are not validated.' }
        $key = ([string]$item.hash).ToLowerInvariant() -replace '^hash_',''
        if ($ddsByHash.ContainsKey($key)) { throw "Duplicate DDS result for hash $key. Stop." }
        if ($null -eq $item.partial -or $null -eq $item.undecoded_bytes -or $null -eq $item.dds -or $null -eq $item.mips) {
            throw "DDS result $key lacks required validation metadata (partial/undecoded_bytes/dds/mips). Stop."
        }
        if ([bool]$item.partial) { throw "DDS result $key is partial. Stop; do not use these exports." }
        if ([long]$item.undecoded_bytes -ne 0) { throw "DDS result $key has undecoded bytes. Stop; do not use these exports." }
        if ([int]$item.mips -lt 1) { throw "DDS result $key reports an invalid mip count. Stop." }
        
        $ddsPath = [string]$item.dds
        if (-not [System.IO.Path]::IsPathRooted($ddsPath)) { $ddsPath = Join-Path $DdsDir $ddsPath }
        if (-not (Test-Path -LiteralPath $ddsPath -PathType Leaf)) { throw "DDS file missing for $key`: $ddsPath" }
        $ddsByHash[$key] = $item
    }
    foreach ($candidate in $candidates) {
        if (-not $ddsByHash.ContainsKey($candidate.hash64)) { throw "SixNG did not return candidate $($candidate.hash). Stop." }
    }

    # ---- Material-use indexing and queries --------------------------------------
    Set-Progress 45 'Indexing levels.rpf (this may take a while)...'
    Write-Step 'SixNG: indexing levels.rpf.'
    $index = Invoke-CapturedProcess -Exe $SixNG -Arguments @('index', 'levels') `
        -StdOutPath (Join-Path $AuditDir 'sixng-index-levels.stdout.json') `
        -StdErrPath (Join-Path $AuditDir 'sixng-index-levels.stderr.txt') -WorkingDirectory $Root
    if ($index.ExitCode -ne 0) { throw "SixNG index levels failed (exit $($index.ExitCode)). Review $($index.StdErrPath)" }

    Set-Progress 65 'Building levels.rpf material-use data...'
    Write-Step 'SixNG: building levels.rpf material-use data.'
    $usersBuild = Invoke-CapturedProcess -Exe $SixNG -Arguments @('texture-users', 'levels') `
        -StdOutPath (Join-Path $AuditDir 'sixng-texture-users-build.stdout.json') `
        -StdErrPath (Join-Path $AuditDir 'sixng-texture-users-build.stderr.txt') -WorkingDirectory $Root
    if ($usersBuild.ExitCode -ne 0) { throw "SixNG texture-users build failed (exit $($usersBuild.ExitCode)). Review $($usersBuild.StdErrPath)" }

    $usageByHash = [ordered]@{}
    $counter = 0
    $totalCandidates = $candidates.Count

    Set-Progress 80 'Querying texture users in levels.rpf...'
    foreach ($candidate in $candidates) {
        $counter++
        
        # Throttle UI updates to prevent PowerShell rendering lag. 
        # Updates every 10 items, or on the very last item.
        if ($counter % 10 -eq 0 -or $counter -eq $totalCandidates) {
            $pct = 80 + [math]::Round((($counter / $totalCandidates) * 15), 0)
            Write-Progress -Activity $ProgressActivity -Status "Processing candidates" -PercentComplete $pct
        }
        
        $safeHash = $candidate.hash64
        $query = Invoke-CapturedProcess -Exe $SixNG -Arguments @('texture-users', '--texture', $safeHash) `
            -StdOutPath (Join-Path $AuditDir "texture-users-$safeHash.stdout.json") `
            -StdErrPath (Join-Path $AuditDir "texture-users-$safeHash.stderr.txt") -WorkingDirectory $Root
            
        if ($query.ExitCode -eq 0) {
            try { $usageByHash[$safeHash] = ($query.StdOut | ConvertFrom-Json -AsHashtable) }
            catch { $usageByHash[$safeHash] = @{ parse_error='Texture-users output was not valid JSON'; stdout_file=$query.StdOutPath } }
        } else { 
            $usageByHash[$safeHash] = @{ exit_code=$query.ExitCode; stdout_file=$query.StdOutPath; stderr_file=$query.StdErrPath } 
        }
    }

    Set-Progress 95 'Generating final reports...'
    $joined = foreach ($candidate in $candidates) {
        $item = $ddsByHash[$candidate.hash64]
        $ddsPath = [string]$item.dds
        if (-not [System.IO.Path]::IsPathRooted($ddsPath)) { $ddsPath = Join-Path $DdsDir $ddsPath }
        
        [pscustomobject]@{
            index=$candidate.index; hash=$candidate.hash; width=$candidate.width; height=$candidate.height
            format=$candidate.format; dxgi=$candidate.dxgi; openrage_body=$candidate.body
            openrage_mips=$candidate.openrage_mips; sixng_mips=[int]$item.mips
            mip_count_differs=($candidate.openrage_mips -ne [int]$item.mips)
            sixng_partial=[bool]$item.partial; sixng_undecoded_bytes=[long]$item.undecoded_bytes
            sixng_dds=$ddsPath; has_bcpack_coder=$candidate.has_bcpack_coder
            requires_bc7_encode=$candidate.requires_bc7_encode
            conversion_gate=if ($candidate.has_bcpack_coder) { 'EXCLUDE_BCPACK_CODED_UNTIL_DECODE_IS_PROVEN' } elseif ($candidate.requires_bc7_encode) { 'BC7_ENCODER_AND_ROUNDTRIP_VALIDATION_REQUIRED' } else { 'LOSSLESS_SOURCE_EXPORT; REVIEW MATERIAL ROLE BEFORE CONVERSION' }
            levels_material_users=if ($usageByHash.Contains($candidate.hash64)) { $usageByHash[$candidate.hash64].materials } else { $null }
        }
    }

    $audit = [ordered]@{
        format='vi-repack-graphics-candidate-audit-v2'; created_local=(Get-Date).ToString('o')
        source_census_dir=$report.FullName; input_path=$InputPath; input_sha256=$ExpectedHash
        game_root=$GameRoot; sixng_store_id=$StoreId
        candidate_profile=[ordered]@{ max_width=854; max_height=480; rule='width > 854 OR height > 480'; preserve_aspect_ratio=$true }
        inventory_rows=$rows.Count; candidate_count=$candidates.Count
        zlib_only_candidate_count=@($candidates | Where-Object { -not $_.has_bcpack_coder }).Count
        bcpack_coded_candidate_count=@($candidates | Where-Object { $_.has_bcpack_coder }).Count
        bc7_encoder_candidate_count=@($candidates | Where-Object { $_.requires_bc7_encode }).Count
        all_candidate_dds_exports_validated=$true; candidates=@($joined)
        sixng_index_levels_exit_code=$index.ExitCode; sixng_texture_users_build_exit_code=$usersBuild.ExitCode
        sixng_dds_exit_code=$dds.ExitCode; sixng_usage_by_hash=$usageByHash
        dds_export_dir=$DdsDir
        scope_note='Material-use results cover levels.rpf only; no result does not prove globally unused.'
        safety_note='No TTPF was resized, rewritten, replaced, or installed. Game files were not modified by this script.'
    }

    $AuditPath = Join-Path $AuditDir 'graphics-candidate-audit.json'
    $audit | ConvertTo-Json -Depth 80 | Set-Content -LiteralPath $AuditPath -Encoding utf8
    $csvPath = Join-Path $AuditDir 'graphics-candidates.csv'
    $joined | Select-Object index,hash,width,height,format,dxgi,openrage_body,openrage_mips,sixng_mips,mip_count_differs,sixng_partial,sixng_undecoded_bytes,has_bcpack_coder,requires_bc7_encode,conversion_gate,levels_material_users | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding utf8

    Set-Progress 100 'Audit complete.'
    Write-Host "`nAUDIT COMPLETE" -ForegroundColor Green
    Write-Host "Validated inventory rows: $($rows.Count)"
    Write-Host "Candidates: $($candidates.Count)"
    Write-Host "Validated DDS exports: $($ddsByHash.Count)"
    Write-Host "JSON: $AuditPath"
    Write-Host "CSV: $csvPath"
    Write-Host "DDS: $DdsDir"
    Write-Host 'Commit only the JSON and CSV reports to the GitHub handoff. DDS files remain local source evidence.' -ForegroundColor Yellow
}
finally {
    # This guarantees the progress bar is cleared from the console even if a fatal error occurs
    Write-Progress -Activity $ProgressActivity -Completed
}