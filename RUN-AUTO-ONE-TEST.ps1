#Requires -Version 7.0
<#
VI Repack - controlled one-texture TTPF / Vodka pilot

Actions:
  Build (default): create and verify a disposable resized TTPF; never changes the game.
  Deploy: back up the exact original store, then install the verified candidate.
  Rollback: restore the exact pre-deployment store after verifying both hashes.

Pilot selection:
  Largest validated, single-slice, single-mip, zlib BC4 candidate.
  Current audit selects index 297 / hash_5079016acda36979 (2048x2048 BC4).
  Target profile is max 854x480, aspect ratio preserved (this square texture becomes 480x480).
#>
[CmdletBinding()]
param(
    [ValidateSet('Build','Deploy','Rollback')]
    [string]$Action = 'Build',
    [switch]$ConfirmDeploy
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = 'C:\VI\Repack'
$AuditRoot = Join-Path $Root 'reports\candidate-audit'
$OpenRage = Join-Path $Root 'tools\openrage\build-main\openrage-cli-main.exe'
$TexConv = Join-Path $Root 'downloads\directxtex\texconv.exe'
$CandidateRoot = Join-Path $Root 'candidates\unvalidated'
$RollbackRoot = Join-Path $Root 'deploy\rollback'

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
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        [System.IO.File]::WriteAllText($StdOutPath, $stdout, [System.Text.UTF8Encoding]::new($false))
        [System.IO.File]::WriteAllText($StdErrPath, $stderr, [System.Text.UTF8Encoding]::new($false))
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut = $stdout
            StdErr = $stderr
            StdOutPath = $StdOutPath
            StdErrPath = $StdErrPath
        }
    }
    finally { $proc.Dispose() }
}

function Get-TtpfInfoRows([string]$Text) {
    $rows = @{}
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match '^\s*(?<index>\d+)\s+\S+\s+\d+x\d+\s+') {
            $rows[[int]$Matches['index']] = ($line.Trim() -replace '\s+',' ')
        }
    }
    return $rows
}

function Get-LatestCandidateManifest {
    $manifests = @(Get-ChildItem -LiteralPath $CandidateRoot -Filter 'candidate-manifest.json' -File -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($manifests.Count -eq 0) { throw "No candidate manifest found under $CandidateRoot. Run with -Action Build first." }
    return $manifests[0].FullName
}

if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Workspace not found: $Root" }

# ==============================================================================
# ACTION: ROLLBACK
# ==============================================================================
if ($Action -eq 'Rollback') {
    $latestDeployment = Join-Path $RollbackRoot 'latest-deployment.json'
    if (-not (Test-Path -LiteralPath $latestDeployment -PathType Leaf)) { throw "No deployment record found: $latestDeployment" }
    $deployment = Get-Content -LiteralPath $latestDeployment -Raw | ConvertFrom-Json
    $liveHash = (Get-FileHash -LiteralPath $deployment.game_store -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($liveHash -ne ([string]$deployment.deployed_sha256).ToUpperInvariant()) {
        throw 'Live game store no longer matches the deployed candidate. Refusing to overwrite an unexpected file.'
    }
    $backupHash = (Get-FileHash -LiteralPath $deployment.backup_path -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($backupHash -ne ([string]$deployment.original_sha256).ToUpperInvariant()) { throw 'Rollback backup hash mismatch. Refusing to restore it.' }
    
    $tempRestore = "$($deployment.game_store).virepack-rollback.tmp"
    Copy-Item -LiteralPath $deployment.backup_path -Destination $tempRestore -Force
    if ((Get-FileHash -LiteralPath $tempRestore -Algorithm SHA256).Hash.ToUpperInvariant() -ne $backupHash) {
        Remove-Item -LiteralPath $tempRestore -Force
        throw 'Temporary rollback copy failed hash verification.'
    }
    Move-Item -LiteralPath $tempRestore -Destination $deployment.game_store -Force
    $restoredHash = (Get-FileHash -LiteralPath $deployment.game_store -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($restoredHash -ne ([string]$deployment.original_sha256).ToUpperInvariant()) { throw 'Rollback completed but final SHA256 does not match the original.' }
    
    Write-Host "ROLLBACK COMPLETE. Original game store restored: $($deployment.game_store)" -ForegroundColor Green
    Write-Host "Original SHA256: $restoredHash"
    exit 0
}

# ==============================================================================
# ACTION: DEPLOY
# ==============================================================================
if ($Action -eq 'Deploy') {
    if (-not $ConfirmDeploy) { throw 'Deployment is disabled unless -ConfirmDeploy is supplied explicitly.' }
    $manifestPath = Get-LatestCandidateManifest
    $candidate = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if (-not (Test-Path -LiteralPath $candidate.candidate_path -PathType Leaf)) { throw "Candidate file missing: $($candidate.candidate_path)" }

    $candidateHash = (Get-FileHash -LiteralPath $candidate.candidate_path -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($candidateHash -ne ([string]$candidate.candidate_sha256).ToUpperInvariant()) { throw 'Candidate SHA256 mismatch. Refusing deployment.' }
    $gameHash = (Get-FileHash -LiteralPath $candidate.game_store -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($gameHash -ne ([string]$candidate.source_sha256).ToUpperInvariant()) { throw 'The live game store changed since the candidate was built. Refusing deployment.' }

    $jobId = [string]$candidate.job_id
    $backupDir = Join-Path $Root "backups\game-files\$jobId"
    Ensure-Directory $backupDir
    $backupPath = Join-Path $backupDir 'ttdb_graphics.ttpf'
    if (Test-Path -LiteralPath $backupPath -PathType Leaf) { throw "Backup already exists; refusing to overwrite: $backupPath" }
    Copy-Item -LiteralPath $candidate.game_store -Destination $backupPath
    $backupHash = (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($backupHash -ne ([string]$candidate.source_sha256).ToUpperInvariant()) { throw 'Pre-deployment backup hash mismatch. Refusing deployment.' }

    $tempDeploy = "$($candidate.game_store).virepack-deploy.tmp"
    if (Test-Path -LiteralPath $tempDeploy) { throw "Temporary deploy file already exists: $tempDeploy" }
    Copy-Item -LiteralPath $candidate.candidate_path -Destination $tempDeploy
    if ((Get-FileHash -LiteralPath $tempDeploy -Algorithm SHA256).Hash.ToUpperInvariant() -ne $candidateHash) {
        Remove-Item -LiteralPath $tempDeploy -Force
        throw 'Temporary deployment copy failed hash verification.'
    }
    Move-Item -LiteralPath $tempDeploy -Destination $candidate.game_store -Force
    $deployedHash = (Get-FileHash -LiteralPath $candidate.game_store -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($deployedHash -ne $candidateHash) { throw 'Deployment finished but live game-store SHA256 does not match the candidate.' }

    Ensure-Directory $RollbackRoot
    $deployment = [ordered]@{
        format = 'vi-repack-deployment-v1'
        deployed_local = (Get-Date).ToString('o')
        job_id = $jobId
        game_store = [string]$candidate.game_store
        backup_path = $backupPath
        candidate_path = [string]$candidate.candidate_path
        original_sha256 = ([string]$candidate.source_sha256).ToUpperInvariant()
        deployed_sha256 = $candidateHash
        texture_hash = [string]$candidate.texture_hash
        target_width = [int]$candidate.target_width
        target_height = [int]$candidate.target_height
    }
    $deploymentDir = Join-Path $RollbackRoot $jobId
    Ensure-Directory $deploymentDir
    $deployment | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $deploymentDir 'deployment-manifest.json') -Encoding utf8
    $deployment | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $RollbackRoot 'latest-deployment.json') -Encoding utf8

    Write-Host 'DEPLOYMENT COMPLETE. Launch Vodka 0.92-a and test the game.' -ForegroundColor Green
    Write-Host "Installed candidate: $($candidate.candidate_path)"
    Write-Host "Original backup: $backupPath"
    Write-Host 'Rollback command: pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-AUTO-ONE-TEST.ps1" -Action Rollback'
    exit 0
}

# ==============================================================================
# ACTION: BUILD (Default)
# ==============================================================================
if (-not (Test-Path -LiteralPath $OpenRage -PathType Leaf)) { throw "OpenRage CLI not found: $OpenRage" }
if (-not (Test-Path -LiteralPath $TexConv -PathType Leaf)) { throw "DirectXTex texconv not found: $TexConv" }
if (-not (Test-Path -LiteralPath $AuditRoot -PathType Container)) { throw "Candidate audit folder not found: $AuditRoot" }

$latestAudit = Get-ChildItem -LiteralPath $AuditRoot -Directory -Filter 'ttdb_graphics_candidate_audit_*' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $latestAudit) { throw "No candidate audit folders found under $AuditRoot" }

$auditPath = Join-Path $latestAudit.FullName 'graphics-candidate-audit.json'
$sixngExportPath = Join-Path $latestAudit.FullName 'sixng-candidate-dds.stdout.json'
if (-not (Test-Path -LiteralPath $auditPath -PathType Leaf)) { throw "Missing audit JSON: $auditPath" }
if (-not (Test-Path -LiteralPath $sixngExportPath -PathType Leaf)) { throw "Missing SixNG DDS validation log: $sixngExportPath" }

$audit = Get-Content -LiteralPath $auditPath -Raw | ConvertFrom-Json
if (-not $audit.all_candidate_dds_exports_validated) { throw 'Audit did not validate all candidate DDS exports. Stopping.' }
$ddsRows = @(Get-Content -LiteralPath $sixngExportPath -Raw | ConvertFrom-Json)

$eligible = foreach ($row in $audit.candidates) {
    if ($row.format -ne 'Bc4Unorm' -or $row.openrage_body -ne 'zlib' -or [int]$row.sixng_mips -ne 1 -or [bool]$row.has_bcpack_coder -or [bool]$row.sixng_partial -or [long]$row.sixng_undecoded_bytes -ne 0) { continue }
    $hashKey = ([string]$row.hash).ToLowerInvariant() -replace '^hash_',''
    $exportRow = $ddsRows | Where-Object { ([string]$_.hash).ToLowerInvariant() -eq $hashKey } | Select-Object -First 1
    if (-not $exportRow) { continue }
    if ([bool]$exportRow.partial -or [long]$exportRow.undecoded_bytes -ne 0 -or [int]$exportRow.slices -ne 1 -or [int]$exportRow.mips -ne 1) { continue }
    if ([int]$exportRow.w -ne [int]$row.width -or [int]$exportRow.h -ne [int]$row.height) { continue }
    [pscustomobject]@{ Candidate = $row; Export = $exportRow; PixelCount = ([long]$row.width * [long]$row.height) }
}
$eligible = @($eligible | Sort-Object -Property @{Expression='PixelCount';Descending=$true}, @{Expression={$_.Candidate.index};Descending=$false})
if ($eligible.Count -eq 0) { throw 'No validated single-slice, single-mip, zlib BC4 candidate is eligible. No files were changed.' }

$selected = $eligible[0]
$texture = $selected.Candidate
$sourceWidth = [int]$texture.width
$sourceHeight = [int]$texture.height
$scale = [Math]::Min((854.0 / $sourceWidth), (480.0 / $sourceHeight))
$targetWidth = [int][Math]::Max(1, [Math]::Round($sourceWidth * $scale))
$targetHeight = [int][Math]::Max(1, [Math]::Round($sourceHeight * $scale))

$gameRoot = [string]$audit.game_root
$storeId = [string]$audit.sixng_store_id
$sourceHash = ([string]$audit.input_sha256).ToUpperInvariant()
$gameStore = Join-Path $gameRoot ($storeId.Replace('/', '\'))
$testCopy = [string]$audit.input_path
if (-not (Test-Path -LiteralPath $gameStore -PathType Leaf)) { throw "Game texture store not found: $gameStore" }
if (-not (Test-Path -LiteralPath $testCopy -PathType Leaf)) { throw "Census test copy not found: $testCopy" }
if ((Get-FileHash -LiteralPath $gameStore -Algorithm SHA256).Hash.ToUpperInvariant() -ne $sourceHash) { throw 'Live game store SHA256 no longer matches the completed census. Stopping.' }
if ((Get-FileHash -LiteralPath $testCopy -Algorithm SHA256).Hash.ToUpperInvariant() -ne $sourceHash) { throw 'Census test copy SHA256 no longer matches the completed census. Stopping.' }

$jobId = 'ttdb_graphics_one_texture_{0}' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
$jobDir = Join-Path $Root "working\one-test\$jobId"
$candidateDir = Join-Path $CandidateRoot $jobId
$exportDir = Join-Path $jobDir 'openrage-export'
$pngDir = Join-Path $jobDir 'resized-png'
Ensure-Directory $jobDir
Ensure-Directory $candidateDir
Ensure-Directory $exportDir
Ensure-Directory $pngDir

$sourceCopy = Join-Path $jobDir 'source.ttpf'
$candidatePath = Join-Path $candidateDir 'ttdb_graphics.ttpf'
Copy-Item -LiteralPath $gameStore -Destination $sourceCopy
if ((Get-FileHash -LiteralPath $sourceCopy -Algorithm SHA256).Hash.ToUpperInvariant() -ne $sourceHash) { throw 'Isolated source copy SHA256 mismatch. Stopping.' }

Write-Host "[1/5] Selected $($texture.hash): $sourceWidth x $sourceHeight $($texture.format), 1 mip." -ForegroundColor Cyan
Write-Host "      Target: $targetWidth x $targetHeight (aspect ratio preserved)."
Write-Host '[2/6] Capturing source pack inventory and exporting the one texture with OpenRage...'
$sourceInfo = Invoke-CapturedProcess -Exe $OpenRage -Arguments @('ttpf','info',$sourceCopy) -StdOutPath (Join-Path $jobDir 'openrage-source-info.txt') -StdErrPath (Join-Path $jobDir 'openrage-source-info.stderr.txt') -WorkingDirectory $Root
if ($sourceInfo.ExitCode -ne 0) { throw "OpenRage could not inspect the source copy. Review $($sourceInfo.StdErrPath)" }
$sourceRows = Get-TtpfInfoRows $sourceInfo.StdOut
if ($sourceRows.Count -ne [int]$audit.inventory_rows) { throw "Source copy inventory count mismatch: expected $($audit.inventory_rows), parsed $($sourceRows.Count)." }
$export = Invoke-CapturedProcess -Exe $OpenRage -Arguments @('ttpf','export',$sourceCopy,$exportDir,'--format','dds','--index',[string]$texture.index) -StdOutPath (Join-Path $jobDir 'openrage-export.stdout.txt') -StdErrPath (Join-Path $jobDir 'openrage-export.stderr.txt') -WorkingDirectory $Root
if ($export.ExitCode -ne 0) { throw "OpenRage DDS export failed. Review $($export.StdErrPath)" }
$sourceDdsFiles = @(Get-ChildItem -LiteralPath $exportDir -File -Filter '*.dds')
if ($sourceDdsFiles.Count -ne 1) { throw "Expected exactly one exported DDS; found $($sourceDdsFiles.Count)." }
$sourceDds = $sourceDdsFiles[0]

Write-Host '[3/5] Resizing to PNG with DirectXTex...'
$resize = Invoke-CapturedProcess -Exe $TexConv -Arguments @('-w',[string]$targetWidth,'-h',[string]$targetHeight,'-ft','png','-y','-o',$pngDir,$sourceDds.FullName) -StdOutPath (Join-Path $jobDir 'texconv.stdout.txt') -StdErrPath (Join-Path $jobDir 'texconv.stderr.txt') -WorkingDirectory $Root
if ($resize.ExitCode -ne 0) { throw "DirectXTex resize failed. Review $($resize.StdErrPath)" }
$pngFiles = @(Get-ChildItem -LiteralPath $pngDir -File -Filter '*.png')
if ($pngFiles.Count -ne 1) { throw "Expected exactly one resized PNG; found $($pngFiles.Count)." }
$resizedPng = $pngFiles[0]

Write-Host '[4/5] Rebuilding one texture with OpenRage (BC4 preserved, one mip)...'
$replace = Invoke-CapturedProcess -Exe $OpenRage -Arguments @('ttpf','replace',$sourceCopy,[string]$texture.hash,$resizedPng.FullName,'-o',$candidatePath,'--mips','1','--quality','high','--filter','lanczos3','--allow-npot') -StdOutPath (Join-Path $jobDir 'openrage-replace.stdout.txt') -StdErrPath (Join-Path $jobDir 'openrage-replace.stderr.txt') -WorkingDirectory $Root
if ($replace.ExitCode -ne 0) { throw "OpenRage TTPF replacement failed. Review $($replace.StdOutPath) and $($replace.StdErrPath)" }
if (-not (Test-Path -LiteralPath $candidatePath -PathType Leaf)) { throw 'OpenRage reported success but candidate TTPF is missing.' }

Write-Host '[5/5] Verifying the rebuilt pack and source integrity...'
$verify = Invoke-CapturedProcess -Exe $OpenRage -Arguments @('ttpf','info',$candidatePath) -StdOutPath (Join-Path $jobDir 'openrage-verify-info.txt') -StdErrPath (Join-Path $jobDir 'openrage-verify-info.stderr.txt') -WorkingDirectory $Root
if ($verify.ExitCode -ne 0) { throw "OpenRage could not reopen the candidate. Review $($verify.StdErrPath)" }

$hashPattern = [regex]::Escape([string]$texture.hash)
$rowPattern = '(?m)^\s*(?<index>\d+)\s+' + $hashPattern + '\s+(?<width>\d+)x(?<height>\d+)\s+(?<format>\S+)\s+\(0x[0-9A-Fa-f]+\)\s+(?<body>.+?)\s+(?<read>yes|no),\s*(?<mips>\d+)\s+mip\(s\)'
$match = [regex]::Match($verify.StdOut,$rowPattern)
if (-not $match.Success) { throw "Candidate info did not contain the target texture row ($($texture.hash)). Review $($verify.StdOutPath)" }
if ([int]$match.Groups['width'].Value -ne $targetWidth -or [int]$match.Groups['height'].Value -ne $targetHeight) { throw 'Rebuilt texture dimensions do not match the requested target.' }
if ($match.Groups['format'].Value -ne [string]$texture.format) { throw 'Rebuilt texture format changed unexpectedly.' }
if ($match.Groups['read'].Value -ne 'yes') { throw 'Rebuilt texture did not pass OpenRage read validation.' }
if ([int]$match.Groups['mips'].Value -ne 1) { throw 'Rebuilt texture mip count is not one.' }
$candidateRows = Get-TtpfInfoRows $verify.StdOut
if ($candidateRows.Count -ne $sourceRows.Count) { throw "Rebuilt pack inventory row count changed: source $($sourceRows.Count), candidate $($candidateRows.Count)." }
foreach ($entryIndex in $sourceRows.Keys) {
    if ([int]$entryIndex -eq [int]$texture.index) { continue }
    if (-not $candidateRows.ContainsKey([int]$entryIndex)) { throw "Rebuilt pack is missing unchanged texture index $entryIndex." }
    if ($candidateRows[[int]$entryIndex] -ne $sourceRows[[int]$entryIndex]) { throw "Unexpected metadata change in untouched texture index $entryIndex. Candidate is not approved for deployment." }
}
$countMatch = [regex]::Match($verify.StdOut,'(?m):\s*(?<count>\d+)\s+texture\(s\)\s+for\s+')
if (-not $countMatch.Success -or [int]$countMatch.Groups['count'].Value -ne [int]$audit.inventory_rows) { throw 'Rebuilt pack texture count does not match the source audit.' }
if ((Get-FileHash -LiteralPath $gameStore -Algorithm SHA256).Hash.ToUpperInvariant() -ne $sourceHash) { throw 'The original game store changed during the build. Stop and inspect before proceeding.' }

$candidateHash = (Get-FileHash -LiteralPath $candidatePath -Algorithm SHA256).Hash.ToUpperInvariant()

# FIXED: Proper BC4 byte calculation (8 bytes per 4x4 block)
$sourceBlockW = [Math]::Ceiling($sourceWidth / 4.0)
$sourceBlockH = [Math]::Ceiling($sourceHeight / 4.0)
$sourceTextureBytes = [long]($sourceBlockW * $sourceBlockH * 8)

$targetBlockW = [Math]::Ceiling($targetWidth / 4.0)
$targetBlockH = [Math]::Ceiling($targetHeight / 4.0)
$targetTextureBytes = [long]($targetBlockW * $targetBlockH * 8)

# FIXED: Renamed 'format' to 'texture_format' to prevent duplicate key parser error
$manifest = [ordered]@{
    format = 'vi-repack-one-texture-candidate-v1'
    created_local = (Get-Date).ToString('o')
    job_id = $jobId
    game_store = $gameStore
    source_sha256 = $sourceHash
    source_pack_bytes = (Get-Item -LiteralPath $gameStore).Length
    candidate_path = $candidatePath
    candidate_sha256 = $candidateHash
    candidate_pack_bytes = (Get-Item -LiteralPath $candidatePath).Length
    texture_index = [int]$texture.index
    texture_hash = [string]$texture.hash
    source_width = $sourceWidth
    source_height = $sourceHeight
    target_width = $targetWidth
    target_height = $targetHeight
    texture_format = [string]$texture.format
    source_mips = 1
    target_mips = 1
    source_texture_payload_estimate_bytes = $sourceTextureBytes
    target_texture_payload_estimate_bytes = $targetTextureBytes
    texture_payload_estimate_savings_bytes = ($sourceTextureBytes - $targetTextureBytes)
    levels_rpf_material_matches = 0
    note = 'No levels.rpf material match was found; this does not prove the texture is unused in other archives. Candidate is unvalidated until Vodka/game-load testing.'
}
$manifestPath = Join-Path $candidateDir 'candidate-manifest.json'
$manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding utf8

Write-Host ''
Write-Host 'CANDIDATE BUILT AND STRUCTURALLY VERIFIED. GAME FILES WERE NOT MODIFIED.' -ForegroundColor Green
Write-Host "Candidate: $candidatePath"
Write-Host "Manifest:  $manifestPath"
Write-Host ("Estimated BC4 texture payload: {0:N0} -> {1:N0} bytes (texture-only estimate, not measured VRAM)." -f $sourceTextureBytes,$targetTextureBytes)
Write-Host ''
Write-Host 'Next: close GTA VI and Vodka, then run:'
Write-Host 'pwsh -NoProfile -ExecutionPolicy Bypass -File "C:\VI\Repack\RUN-AUTO-ONE-TEST.ps1" -Action Deploy -ConfirmDeploy'
Write-Host 'Launch Vodka 0.92-a and test. To restore the exact original store, run -Action Rollback.'
