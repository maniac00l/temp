#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$TextureHash = 'hash_202a989f70d6bc15',
    [ValidateRange(1,16384)][int]$MaxWidth = 854,
    [ValidateRange(1,16384)][int]$MaxHeight = 480,
    [switch]$InstallForVodka
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = 'C:\VI\Repack'
$TestDir = Join-Path $Root 'test'
$OpenRage = Join-Path $Root 'tools\openrage\build-main\openrage-cli-main.exe'
$TexConv = Join-Path $Root 'downloads\directxtex\texconv.exe'
$GameRoot = (Get-Content -LiteralPath (Join-Path $Root 'config\sixng-game-root.txt') -Raw).Trim()
$SourcePack = Join-Path $TestDir 'ttdb_graphics.ttpf'
$GamePack = Join-Path $GameRoot 'data\ttdb\graphics\ttdb_graphics.ttpf'
$JobId = 'one-texture-roundtrip_{0}' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
$JobDir = Join-Path $Root "working\one-texture-roundtrip\$JobId"
$LogDir = Join-Path $JobDir 'logs'
$SourceExportDir = Join-Path $JobDir 'source-export'
$ResizedDir = Join-Path $JobDir 'resized'
$VerifyDir = Join-Path $JobDir 'verify-export'

function Ensure-Dir([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Invoke-Tool {
    param([string]$Exe,[string[]]$ToolArgs,[string]$Name)
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable missing: $Exe" }
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($arg in $ToolArgs) { [void]$psi.ArgumentList.Add([string]$arg) }
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        if (-not $proc.Start()) { throw "Could not start $Exe" }
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $stdout = $outTask.GetAwaiter().GetResult()
        $stderr = $errTask.GetAwaiter().GetResult()
        $outPath = Join-Path $LogDir "$Name.stdout.txt"
        $errPath = Join-Path $LogDir "$Name.stderr.txt"
        [IO.File]::WriteAllText($outPath,$stdout,[Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText($errPath,$stderr,[Text.UTF8Encoding]::new($false))
        if ($proc.ExitCode -ne 0) { throw "$Name failed (exit $($proc.ExitCode)); see $outPath and $errPath" }
        return [pscustomobject]@{ ExitCode=$proc.ExitCode; StdOut=$stdout; StdErr=$stderr }
    } finally { $proc.Dispose() }
}

function Get-TextureRow([string]$InfoText,[string]$Hash) {
    $key = $Hash -replace '^hash_',''
    $pattern = '^\s*(?<index>\d+)\s+hash_' + [regex]::Escape($key) +
        '\s+(?<width>\d+)x(?<height>\d+)\s+(?<format>\S+)\s+\((?<dxgi>0x[0-9a-f]+)\)\s+' +
        '(?<body>.+?)\s+(?<read>yes|no),\s*(?<mips>\d+)\s+mip\(s\)'
    foreach ($line in ($InfoText -split '\r?\n')) {
        $m = [regex]::Match($line,$pattern,[Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($m.Success) {
            return [pscustomobject]@{
                Index=[int]$m.Groups['index'].Value
                Width=[int]$m.Groups['width'].Value
                Height=[int]$m.Groups['height'].Value
                Format=$m.Groups['format'].Value
                Dxgi=$m.Groups['dxgi'].Value
                Body=$m.Groups['body'].Value.Trim()
                Read=$m.Groups['read'].Value
                Mips=[int]$m.Groups['mips'].Value
            }
        }
    }
    throw "Could not parse $Hash from OpenRage ttpf info."
}

if (-not (Test-Path -LiteralPath $GameRoot -PathType Container)) { throw "Game root missing: $GameRoot" }
if (-not (Test-Path -LiteralPath $SourcePack -PathType Leaf)) { throw "Test pack missing: $SourcePack" }
if (-not (Test-Path -LiteralPath $GamePack -PathType Leaf)) { throw "Game pack missing: $GamePack" }
if (@(Get-ChildItem -LiteralPath $TestDir -File -Filter '*.ttpf').Count -ne 1) {
    throw "Keep exactly one TTPF in $TestDir for this pilot."
}
if ($TextureHash -notmatch '^hash_[0-9a-fA-F]{16}$') { throw "Invalid texture hash: $TextureHash" }

$AuditRoot = Join-Path $Root 'reports\candidate-audit'
$LatestAudit = Get-ChildItem -LiteralPath $AuditRoot -Directory -Filter 'ttdb_graphics_candidate_audit_*' |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $LatestAudit) { throw 'No candidate audit folder found.' }
$CsvPath = Join-Path $LatestAudit.FullName 'graphics-candidates.csv'
$Candidate = Import-Csv -LiteralPath $CsvPath | Where-Object { $_.hash -ieq $TextureHash } | Select-Object -First 1
if (-not $Candidate) { throw "$TextureHash is not in the latest candidate audit." }
if ($Candidate.has_bcpack_coder -eq 'True') { throw 'Pilot refuses BCPack-coded textures.' }
if ($Candidate.sixng_partial -eq 'True') { throw 'Pilot refuses partial SixNG exports.' }
if ($Candidate.mip_count_differs -eq 'True') { throw 'Pilot refuses mismatched source mip counts.' }

Ensure-Dir $JobDir
Ensure-Dir $LogDir
Ensure-Dir $SourceExportDir
Ensure-Dir $ResizedDir
Ensure-Dir $VerifyDir

$SourceHash = (Get-FileHash -LiteralPath $SourcePack -Algorithm SHA256).Hash
$GameHash = (Get-FileHash -LiteralPath $GamePack -Algorithm SHA256).Hash
if ($SourceHash -ne $GameHash) { throw 'Test pack and game pack SHA256 differ. Refresh the test copy first.' }

$BackupDir = Join-Path $Root "backups\source-packs\$JobId"
Ensure-Dir $BackupDir
$JobBackup = Join-Path $BackupDir 'ttdb_graphics.original.ttpf'
Copy-Item -LiteralPath $SourcePack -Destination $JobBackup
if ((Get-FileHash -LiteralPath $JobBackup -Algorithm SHA256).Hash -ne $SourceHash) {
    throw 'Per-job source backup SHA256 mismatch.'
}

Write-Host "Texture: $TextureHash" -ForegroundColor Green
Write-Host "Source:  $SourcePack"
Write-Host "Backup:  $JobBackup"

$Info = Invoke-Tool $OpenRage @('ttpf','info',$SourcePack) 'source-ttpf-info'
$Before = Get-TextureRow $Info.StdOut $TextureHash
if ($Before.Read -ne 'yes') { throw 'OpenRage cannot read the selected texture.' }
if ($Before.Width -ne [int]$Candidate.width -or $Before.Height -ne [int]$Candidate.height) {
    throw 'Audit dimensions do not match current test pack; rerun the candidate audit.'
}
if ($Before.Format -ine [string]$Candidate.format -or $Before.Mips -ne [int]$Candidate.openrage_mips) {
    throw 'Audit format/mips do not match current test pack; rerun the candidate audit.'
}

$scale = [Math]::Min(1.0,[Math]::Min(($MaxWidth / [double]$Before.Width),($MaxHeight / [double]$Before.Height)))
if ($scale -ge 1.0) { throw ('Texture already fits within ' + $MaxWidth + 'x' + $MaxHeight + '.') }
$TargetWidth = [Math]::Max(1,[int][Math]::Floor($Before.Width * $scale))
$TargetHeight = [Math]::Max(1,[int][Math]::Floor($Before.Height * $scale))
if ($TargetWidth -gt $MaxWidth) { $TargetWidth = $MaxWidth }
if ($TargetHeight -gt $MaxHeight) { $TargetHeight = $MaxHeight }
Write-Host ("Original: {0}x{1} {2}, {3} mip(s)" -f $Before.Width,$Before.Height,$Before.Format,$Before.Mips)
Write-Host ("Target:   {0}x{1}, aspect preserved" -f $TargetWidth,$TargetHeight)

[void](Invoke-Tool $OpenRage @('ttpf','export',$SourcePack,$SourceExportDir,'--format','png','--index',[string]$Before.Index) 'source-texture-export')
$SourcePng = Join-Path $SourceExportDir "$($Before.Index).png"
if (-not (Test-Path -LiteralPath $SourcePng -PathType Leaf)) { throw "Missing exported PNG: $SourcePng" }

[void](Invoke-Tool $TexConv @('-w',[string]$TargetWidth,'-h',[string]$TargetHeight,'-ft','png','-y','-o',$ResizedDir,$SourcePng) 'texconv-resize')
$ResizedPng = Join-Path $ResizedDir "$($Before.Index).png"
if (-not (Test-Path -LiteralPath $ResizedPng -PathType Leaf)) { throw "Missing resized PNG: $ResizedPng" }

$OutputPack = Join-Path $JobDir 'ttdb_graphics.one-texture-test.ttpf'
if (Test-Path -LiteralPath $OutputPack) { throw "Refusing to overwrite $OutputPack" }

# OpenRage ttpf replace is the writer. It retains the original format and mip count,
# and lays out the TTPF rows again for the new dimensions. The input pack is never overwritten.
[void](Invoke-Tool $OpenRage @(
    'ttpf','replace',$SourcePack,$TextureHash,$ResizedPng,
    '-o',$OutputPack,'--mips',[string]$Before.Mips,'--quality','high','--filter','lanczos3'
) 'openrage-ttpf-replace')

if (-not (Test-Path -LiteralPath $OutputPack -PathType Leaf)) { throw 'OpenRage did not create the candidate pack.' }
$AfterInfo = Invoke-Tool $OpenRage @('ttpf','info',$OutputPack) 'candidate-ttpf-info'
$After = Get-TextureRow $AfterInfo.StdOut $TextureHash
if ($After.Read -ne 'yes') { throw 'Candidate texture failed OpenRage read-back.' }
if ($After.Width -ne $TargetWidth -or $After.Height -ne $TargetHeight) { throw 'Candidate dimensions failed read-back.' }
if ($After.Format -ine $Before.Format) { throw 'Candidate format changed unexpectedly.' }
if ($After.Mips -ne $Before.Mips) { throw 'Candidate mip count changed unexpectedly.' }

[void](Invoke-Tool $OpenRage @('ttpf','export',$OutputPack,$VerifyDir,'--format','png','--index',[string]$After.Index) 'candidate-texture-export')
$VerifyPng = Join-Path $VerifyDir "$($After.Index).png"
if (-not (Test-Path -LiteralPath $VerifyPng -PathType Leaf)) { throw 'Candidate texture export/read-back failed.' }
[void](Invoke-Tool $OpenRage @('ttpf','plan',$OutputPack) 'candidate-ttpf-plan')

if ((Get-FileHash -LiteralPath $SourcePack -Algorithm SHA256).Hash -ne $SourceHash) {
    throw 'Source test pack changed during processing.'
}
if ((Get-FileHash -LiteralPath $GamePack -Algorithm SHA256).Hash -ne $GameHash) {
    throw 'Installed game pack changed before deployment.'
}

$OutputHash = (Get-FileHash -LiteralPath $OutputPack -Algorithm SHA256).Hash
$Report = [ordered]@{
    job_id=$JobId
    created_local=(Get-Date).ToString('o')
    texture_hash=$TextureHash
    audit_csv=$CsvPath
    source_pack=$SourcePack
    source_sha256=$SourceHash
    source_backup=$JobBackup
    source_backup_sha256=$SourceHash
    game_pack=$GamePack
    game_pack_sha256_before=$GameHash
    game_pack_sha256_after_roundtrip=$GameHash
    original=[ordered]@{index=$Before.Index;width=$Before.Width;height=$Before.Height;format=$Before.Format;dxgi=$Before.Dxgi;body=$Before.Body;mips=$Before.Mips}
    target=[ordered]@{width=$TargetWidth;height=$TargetHeight;mips=$Before.Mips}
    readback=[ordered]@{index=$After.Index;width=$After.Width;height=$After.Height;format=$After.Format;dxgi=$After.Dxgi;body=$After.Body;mips=$After.Mips}
    candidate_pack=$OutputPack
    candidate_sha256=$OutputHash
    candidate_bytes=(Get-Item -LiteralPath $OutputPack).Length
    installed_for_vodka=$false
    rollback_script=$null
}
$ReportPath = Join-Path $JobDir 'roundtrip-summary.json'

if ($InstallForVodka) {
    Write-Host 'Installing verified candidate for Vodka. Close GTA VI and Vodka first.' -ForegroundColor Yellow
    $DeployBackupDir = Join-Path $Root "backups\vodka-tests\$JobId"
    Ensure-Dir $DeployBackupDir
    $DeployBackup = Join-Path $DeployBackupDir 'ttdb_graphics.original.ttpf'
    Copy-Item -LiteralPath $GamePack -Destination $DeployBackup
    $DeployBackupHash = (Get-FileHash -LiteralPath $DeployBackup -Algorithm SHA256).Hash
    if ($DeployBackupHash -ne $GameHash) { throw 'Deployment backup verification failed.' }

    $TempGamePack = "$GamePack.vodka-test.tmp"
    $PreviousGamePack = "$GamePack.vodka-test.previous"
    if ((Test-Path -LiteralPath $TempGamePack) -or (Test-Path -LiteralPath $PreviousGamePack)) {
        throw 'A previous deploy safety file exists; inspect it before retrying.'
    }
    Copy-Item -LiteralPath $OutputPack -Destination $TempGamePack
    if ((Get-FileHash -LiteralPath $TempGamePack -Algorithm SHA256).Hash -ne $OutputHash) {
        Remove-Item -LiteralPath $TempGamePack -Force
        throw 'Temporary deploy copy failed SHA256 verification.'
    }
    Move-Item -LiteralPath $GamePack -Destination $PreviousGamePack
    try {
        Move-Item -LiteralPath $TempGamePack -Destination $GamePack
        if ((Get-FileHash -LiteralPath $GamePack -Algorithm SHA256).Hash -ne $OutputHash) {
            throw 'Installed candidate SHA256 mismatch.'
        }
        Remove-Item -LiteralPath $PreviousGamePack -Force
    } catch {
        if (Test-Path -LiteralPath $GamePack) { Remove-Item -LiteralPath $GamePack -Force }
        if (Test-Path -LiteralPath $PreviousGamePack) { Move-Item -LiteralPath $PreviousGamePack -Destination $GamePack }
        throw
    }

    $RollbackPath = Join-Path $DeployBackupDir 'ROLLBACK-VODKA-TEST.ps1'
    $rollback = @'
$ErrorActionPreference = 'Stop'
$GamePack = '__GAMEPACK__'
$Backup = '__BACKUP__'
$Expected = '__EXPECTED__'
if (-not (Test-Path -LiteralPath $Backup -PathType Leaf)) { throw "Backup missing: $Backup" }
if ((Get-FileHash -LiteralPath $Backup -Algorithm SHA256).Hash -ne $Expected) { throw 'Backup SHA256 mismatch.' }
Copy-Item -LiteralPath $Backup -Destination $GamePack -Force
if ((Get-FileHash -LiteralPath $GamePack -Algorithm SHA256).Hash -ne $Expected) { throw 'Rollback verification failed.' }
Write-Host 'Original ttdb_graphics.ttpf restored and SHA256 verified.' -ForegroundColor Green
'@
    $rollback = $rollback.Replace('__GAMEPACK__',$GamePack).Replace('__BACKUP__',$DeployBackup).Replace('__EXPECTED__',$DeployBackupHash)
    Set-Content -LiteralPath $RollbackPath -Value $rollback -Encoding utf8
    $Report.installed_for_vodka = $true
    $Report.rollback_script = $RollbackPath
    $Report.deployment_backup = $DeployBackup
    $Report.deployment_backup_sha256 = $DeployBackupHash
}

$Report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ReportPath -Encoding utf8
Write-Host ''
Write-Host 'ROUND-TRIP PASSED' -ForegroundColor Green
Write-Host "Candidate: $OutputPack"
Write-Host "SHA256:    $OutputHash"
Write-Host "Report:    $ReportPath"
if ($InstallForVodka) {
    Write-Host "Vodka candidate installed. Rollback: $RollbackPath" -ForegroundColor Yellow
} else {
    Write-Host 'Game files untouched. Re-run with -InstallForVodka when ready for the runtime test.' -ForegroundColor Yellow
}
