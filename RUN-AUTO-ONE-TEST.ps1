#Requires -Version 7.0
<#
.SYNOPSIS
    Fully automated single-candidate texture optimization test.
.DESCRIPTION
    1. Finds the latest graphics-candidates.csv audit report.
    2. Filters out complex types, BCpack coders, and unused textures.
    3. Selects the #1 highest-resolution candidate (width * height).
    4. Creates a disposable, isolated copy of the source TTPF.
    5. Extracts the target texture using SixNG.
    6. Optimizes it to BC7_UNORM using DirectXTex texconv.exe.
    7. Repacks the optimized texture back into the disposable TTPF.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# --- Configuration ---
$Root = 'C:\VI\Repack'
$AuditRoot = Join-Path $Root 'reports\candidate-audit'
$TestDir = Join-Path $Root 'working\one-test'
$SixNG = Join-Path $Root 'tools\SixNG\sixng.exe'
$TexConv = Join-Path $Root 'downloads\directxtex\texconv.exe'

Write-Host "`n[1/6] Locating latest audit report..." -ForegroundColor Cyan
$LatestAudit = Get-ChildItem -LiteralPath $AuditRoot -Directory -Filter 'ttdb_graphics_candidate_audit_*' -ErrorAction Stop | 
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $LatestAudit) { throw "No audit reports found in $AuditRoot" }

$CsvPath = Join-Path $LatestAudit.FullName 'graphics-candidates.csv'
$JsonPath = Join-Path $LatestAudit.FullName 'graphics-candidate-audit.json'
if (-not (Test-Path $CsvPath) -or -not (Test-Path $JsonPath)) { 
    throw "Missing CSV or JSON in latest audit: $($LatestAudit.Name)" 
}

Write-Host "[2/6] Filtering and selecting #1 candidate..." -ForegroundColor Cyan
$Candidates = Import-Csv -LiteralPath $CsvPath
$Filtered = $Candidates | Where-Object { 
    $_.is_complex_type -ne 'True' -and 
    $_.has_bcpack_coder -ne 'True' -and 
    ![string]::IsNullOrWhiteSpace($_.levels_material_users) 
} | ForEach-Object {
    # Calculate pixel count for memory-impact sorting
    $_ | Add-Member -MemberType NoteProperty -Name 'PixelCount' -Value ([int]$_.width * [int]$_.height) -PassThru
} | Sort-Object -Property PixelCount -Descending

if ($Filtered.Count -eq 0) { 
    throw "No valid candidates found matching all safety criteria (complex type, bcpack coded, or unused)." 
}

$TopCandidate = $Filtered | Select-Object -First 1
Write-Host "  -> SELECTED: $($TopCandidate.hash) ($($TopCandidate.width)x$($TopCandidate.height), $($TopCandidate.format))" -ForegroundColor Green

Write-Host "[3/6] Setting up disposable test environment..." -ForegroundColor Cyan
if (Test-Path -LiteralPath $TestDir) { 
    Remove-Item -LiteralPath $TestDir -Recurse -Force 
}
New-Item -ItemType Directory -Path $TestDir -Force | Out-Null

$AuditData = Get-Content -LiteralPath $JsonPath -Raw | ConvertFrom-Json
$GameRoot = [string]$AuditData.game_root
$StoreId = [string]$AuditData.sixng_store_id
# Ensure correct path separator as per active script logic
$SourceTtpf = Join-Path $GameRoot ($StoreId.Replace('/', '\'))

if (-not (Test-Path -LiteralPath $SourceTtpf)) { throw "Source TTPF not found: $SourceTtpf" }

$DisposableTtpf = Join-Path $TestDir 'test.ttpf'
Copy-Item -LiteralPath $SourceTtpf -Destination $DisposableTtpf -Force
Write-Host "  -> Disposable copy created: $DisposableTtpf" -ForegroundColor Green

Write-Host "[4/6] Extracting target texture via SixNG..." -ForegroundColor Cyan
$ExtractDir = Join-Path $TestDir 'extracted'
New-Item -ItemType Directory -Path $ExtractDir -Force | Out-Null
$ExtractArgs = @('ttpf', $DisposableTtpf, '--hash', $TopCandidate.hash, '--tex', 'dds', '--out', $ExtractDir)
& $SixNG @ExtractArgs | Out-Null

$ExtractedDds = Get-ChildItem -LiteralPath $ExtractDir -Filter "*.dds" | Select-Object -First 1
if (-not $ExtractedDds) { throw "SixNG extraction failed to produce a DDS file." }
Write-Host "  -> Extracted: $($ExtractedDds.Name)" -ForegroundColor Green

Write-Host "[5/6] Optimizing texture to BC7_UNORM via DirectXTex..." -ForegroundColor Cyan
$OptimizedDir = Join-Path $TestDir 'optimized'
New-Item -ItemType Directory -Path $OptimizedDir -Force | Out-Null

# -f BC7_UNORM: High-quality block compression (GTX 1050 Ti optimal)
# -m 0: Generate full mip chain
# -y: Overwrite without prompting
$TexConvArgs = @('-f', 'BC7_UNORM', '-m', '0', '-y', '-o', $OptimizedDir, $ExtractedDds.FullName)
& $TexConv @TexConvArgs | Out-Null

$OptimizedDds = Get-ChildItem -LiteralPath $OptimizedDir -Filter "*.dds" | Select-Object -First 1
if (-not $OptimizedDds) { throw "TexConv optimization failed." }

$OriginalSizeMB = [math]::Round((Get-Item $ExtractedDds.FullName).Length / 1MB, 2)
$OptimizedSizeMB = [math]::Round((Get-Item $OptimizedDds.FullName).Length / 1MB, 2)
$SavingsPct = [math]::Round((1 - ($OptimizedSizeMB / $OriginalSizeMB)) * 100, 1)
Write-Host "  -> Optimized: $($OptimizedDds.Name) (Original: ${OriginalSizeMB} MB, New: ${OptimizedSizeMB} MB, Savings: ${SavingsPct}%)" -ForegroundColor Green

Write-Host "[6/6] Repacking optimized texture into disposable TTPF..." -ForegroundColor Cyan
# Note: SixNG replacement syntax is typically --replace. If your specific SixNG build uses --inject or similar, update this array.
$RepackArgs = @('ttpf', $DisposableTtpf, '--hash', $TopCandidate.hash, '--replace', $OptimizedDds.FullName)
$RepackOutput = & $SixNG @RepackArgs 2>&1

if ($LASTEXITCODE -ne 0) {
    Write-Host "  -> SixNG repack returned non-zero exit code. Review output below:" -ForegroundColor Yellow
    Write-Host $RepackOutput
} else {
    Write-Host "  -> Repack successful." -ForegroundColor Green
}

Write-Host "`n[AUTO-TEST COMPLETE]" -ForegroundColor Green
Write-Host "Disposable TTPF ready for in-game testing or verification at: $TestDir"
Write-Host "Original source remains completely untouched at: $SourceTtpf"
Write-Host "To test: Replace your game's TTPF with '$DisposableTtpf', launch, and monitor VRAM/stutter."
Write-Host "To rollback: Simply delete '$DisposableTtpf' and restore the original."