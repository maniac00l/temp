#Requires -Version 7.0
<##
VI Repack - one-pack census runner

Purpose:
  Read-only inspection of one copied .ttpf in C:\VI\Repack\test.
  Creates an immutable source backup and runs:
    - OpenRage TTPF info
    - OpenRage BCPack table check against the test folder
    - Forge9 texture budget report
    - SixNG full-store extraction, when the exact original store can be matched

Safety:
  - Never writes to the supplied .ttpf.
  - Never writes to the game installation.
  - Does NOT rebuild or deploy a candidate.
  - Only continues with SixNG when the test file SHA256 matches one original
    store beneath <GameRoot>\data\ttdb, so the store ID is unambiguous.

Run with:
  pwsh.exe -NoProfile -ExecutionPolicy Bypass -File C:\VI\Repack\RUN-ONE-TEST.ps1
##>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = 'C:\VI\Repack'
$TestDir = Join-Path $Root 'test'
$OpenRage = Join-Path $Root 'tools\openrage\build-main\openrage-cli-main.exe'
$Forge9 = Join-Path $Root 'tools\forge9\forge9-x86_64-pc-windows-msvc.exe'
$SixNG = Join-Path $Root 'tools\SixNG\sixng.exe'
$ConfigDir = Join-Path $Root 'config'
$GameRootConfig = Join-Path $ConfigDir 'sixng-game-root.txt'

function Write-Step([string]$Message) {
    Write-Host "`n[$(Get-Date -Format 'HH:mm:ss')] $Message" -ForegroundColor Cyan
}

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

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }

    foreach ($arg in $Arguments) {
        [void]$psi.ArgumentList.Add([string]$arg)
    }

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
    finally {
        $proc.Dispose()
    }
}

function Select-GameRoot {
    if (Test-Path -LiteralPath $GameRootConfig -PathType Leaf) {
        $saved = (Get-Content -LiteralPath $GameRootConfig -Raw).Trim()
        if ($saved -and (Test-Path -LiteralPath $saved -PathType Container)) {
            return $saved
        }
    }

    Write-Step 'SixNG needs the original game folder (the folder containing levels.rpf and data.rpf).'
    $chosen = $null
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = [System.Windows.Forms.FolderBrowserDialog]::new()
        $dialog.Description = 'Select your GTA VI Game folder (the folder containing levels.rpf and the data folder).'
        $dialog.ShowNewFolderButton = $false
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $chosen = $dialog.SelectedPath
        }
        $dialog.Dispose()
    }
    catch {
        Write-Warning 'Folder picker unavailable; enter the game folder path manually.'
        $chosen = Read-Host 'GTA VI Game folder path (press Enter to skip SixNG for this run)'
    }

    if ([string]::IsNullOrWhiteSpace($chosen)) { return $null }
    $chosen = [System.IO.Path]::GetFullPath($chosen.Trim().Trim('"'))
    if (-not (Test-Path -LiteralPath $chosen -PathType Container)) {
        Write-Warning "Selected folder does not exist: $chosen"
        return $null
    }
    if (-not (Test-Path -LiteralPath (Join-Path $chosen 'levels.rpf') -PathType Leaf) -and
        -not (Test-Path -LiteralPath (Join-Path $chosen 'data.rpf') -PathType Leaf)) {
        Write-Warning 'Selected folder does not appear to be the Game root. It should contain levels.rpf or data.rpf.'
        return $null
    }

    Ensure-Directory $ConfigDir
    Set-Content -LiteralPath $GameRootConfig -Value $chosen -Encoding utf8
    return $chosen
}

# --- Workspace and tool checks ------------------------------------------------
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Workspace not found: $Root" }
Ensure-Directory $TestDir
foreach ($folder in @('backups\source-packs','working\jobs','exports\raw\SixNG','reports\texture-census','reports\validation','logs')) {
    Ensure-Directory (Join-Path $Root $folder)
}

foreach ($tool in @($OpenRage, $Forge9)) {
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) { throw "Required tool missing: $tool" }
}

$inputs = @(Get-ChildItem -LiteralPath $TestDir -File -Filter '*.ttpf')
if ($inputs.Count -eq 0) {
    throw "No .ttpf file found. Copy exactly one standalone .ttpf into $TestDir and run again."
}
if ($inputs.Count -ne 1) {
    throw "Expected exactly one .ttpf in $TestDir; found $($inputs.Count). Move all but the one test pack out of this folder."
}

$InputFile = $inputs[0].FullName
$JobId = '{0}_{1}' -f [System.IO.Path]::GetFileNameWithoutExtension($InputFile), (Get-Date -Format 'yyyyMMdd_HHmmss')
$JobDir = Join-Path $Root "working\jobs\$JobId"
$ReportDir = Join-Path $Root "reports\texture-census\$JobId"
$BackupDir = Join-Path $Root "backups\source-packs\$JobId"
Ensure-Directory $JobDir
Ensure-Directory $ReportDir
Ensure-Directory $BackupDir

$InputInfo = Get-Item -LiteralPath $InputFile
$InputHash = (Get-FileHash -LiteralPath $InputFile -Algorithm SHA256).Hash
$BackupPath = Join-Path $BackupDir $InputInfo.Name
Copy-Item -LiteralPath $InputFile -Destination $BackupPath -ErrorAction Stop
$BackupHash = (Get-FileHash -LiteralPath $BackupPath -Algorithm SHA256).Hash
if ($InputHash -ne $BackupHash) { throw 'Backup SHA256 mismatch. Stopping before any inspection.' }

Write-Host ''
Write-Host 'VI REPACK - ONE PACK CENSUS' -ForegroundColor Green
Write-Host "Input:  $InputFile"
Write-Host ('Size:   {0:N2} MiB' -f ($InputInfo.Length / 1MB))
Write-Host "SHA256: $InputHash"
Write-Host "Backup: $BackupPath"

$results = [ordered]@{
    job_id = $JobId
    created_local = (Get-Date).ToString('o')
    input_path = $InputFile
    input_bytes = $InputInfo.Length
    input_sha256 = $InputHash
    backup_path = $BackupPath
    backup_sha256 = $BackupHash
    candidate_created = $false
    game_root = $null
    sixng_store_id = $null
    tools = [ordered]@{}
    notes = @()
}

# --- OpenRage metadata ---------------------------------------------------------
Write-Step 'OpenRage: listing TTPF entries, formats, codecs and read status.'
$orInfo = Invoke-CapturedProcess -Exe $OpenRage -Arguments @('ttpf','info',$InputFile) `
    -StdOutPath (Join-Path $ReportDir 'openrage-info.txt') `
    -StdErrPath (Join-Path $ReportDir 'openrage-info.stderr.txt')
$results.tools.openrage_info = [ordered]@{ exit_code = $orInfo.ExitCode; stdout = $orInfo.StdOutPath; stderr = $orInfo.StdErrPath }
if ($orInfo.ExitCode -ne 0) { $results.notes += "OpenRage info exited with code $($orInfo.ExitCode). Review openrage-info.stderr.txt." }

# --- Forge9 independent budget ------------------------------------------------
Write-Step 'Forge9: calculating nominal texture payload budgets.'
$forge = Invoke-CapturedProcess -Exe $Forge9 -Arguments @('texture',$InputFile,'--budget') `
    -StdOutPath (Join-Path $ReportDir 'forge9-budget.json') `
    -StdErrPath (Join-Path $ReportDir 'forge9-budget.stderr.txt')
$results.tools.forge9_budget = [ordered]@{ exit_code = $forge.ExitCode; stdout = $forge.StdOutPath; stderr = $forge.StdErrPath }
if ($forge.ExitCode -ne 0) { $results.notes += "Forge9 budget exited with code $($forge.ExitCode). Review forge9-budget.stderr.txt." }

# --- OpenRage BCPack table check ----------------------------------------------
Write-Step 'OpenRage: checking bundled BCPack tables against this input pack.'
$tables = Invoke-CapturedProcess -Exe $OpenRage -Arguments @('ttpf','tables','--check',$TestDir) `
    -StdOutPath (Join-Path $ReportDir 'openrage-tables-check.txt') `
    -StdErrPath (Join-Path $ReportDir 'openrage-tables-check.stderr.txt')
$results.tools.openrage_tables_check = [ordered]@{ exit_code = $tables.ExitCode; stdout = $tables.StdOutPath; stderr = $tables.StdErrPath }
if ($tables.ExitCode -ne 0) { $results.notes += "OpenRage BCPack table check reported a non-zero exit code ($($tables.ExitCode)); this is a validation result, not a reason to alter the pack." }

# --- SixNG: match the original store by path AND hash --------------------------
$gameRoot = Select-GameRoot
if ($gameRoot -and (Test-Path -LiteralPath $SixNG -PathType Leaf)) {
    $results.game_root = $gameRoot
    $dataTtdb = Join-Path $gameRoot 'data\ttdb'
    if (Test-Path -LiteralPath $dataTtdb -PathType Container) {
        Write-Step 'SixNG: locating the original store matching the copied test file.'
        $sameName = @(Get-ChildItem -LiteralPath $dataTtdb -File -Filter $InputInfo.Name -Recurse -ErrorAction SilentlyContinue)
        $hashMatches = @()
        foreach ($candidate in $sameName) {
            try {
                $candidateHash = (Get-FileHash -LiteralPath $candidate.FullName -Algorithm SHA256).Hash
                if ($candidateHash -eq $InputHash) { $hashMatches += $candidate }
            } catch { }
        }

        if ($hashMatches.Count -eq 1) {
            $storeId = [System.IO.Path]::GetRelativePath($gameRoot, $hashMatches[0].FullName).Replace('\','/')
            $results.sixng_store_id = $storeId
            $sixOut = Join-Path $Root "exports\raw\SixNG\$JobId"
            Ensure-Directory $sixOut
            $sixWork = Join-Path $Root 'working\sixng'
            Ensure-Directory $sixWork
            $env:SIXNG_GAME = $gameRoot
            $env:SIXNG_WORK = $sixWork

            Write-Step "SixNG: exporting the matched store ($storeId) and its per-texture decode-status index."
            $six = Invoke-CapturedProcess -Exe $SixNG -Arguments @('ttpf',$storeId,'--all','--out',$sixOut) `
                -StdOutPath (Join-Path $ReportDir 'sixng-ttpf.stdout.jsonl') `
                -StdErrPath (Join-Path $ReportDir 'sixng-ttpf.progress.stderr.txt') `
                -WorkingDirectory $Root
            $results.tools['sixng_ttpf'] = [ordered]@{ exit_code = $six.ExitCode; stdout = (Join-Path $ReportDir 'sixng-ttpf.stdout.jsonl'); stderr = (Join-Path $ReportDir 'sixng-ttpf.progress.stderr.txt'); export_dir = $sixOut }
            if ($six.ExitCode -ne 0) { $results.notes += "SixNG extraction exited with code $($six.ExitCode). Review its stdout and progress log." }

            $sixIndex = Join-Path $sixOut 'index.json'
            if (Test-Path -LiteralPath $sixIndex -PathType Leaf) {
                $sixIndexText = Get-Content -LiteralPath $sixIndex -Raw
                $results.sixng_index = $sixIndex
                $results.sixng_status_counts = [ordered]@{
                    complete = ([regex]::Matches($sixIndexText, '"status"\s*:\s*"complete"')).Count
                    partial = ([regex]::Matches($sixIndexText, '"status"\s*:\s*"partial"')).Count
                    bcpack_only = ([regex]::Matches($sixIndexText, '"status"\s*:\s*"bcpack_only"')).Count
                }
            } else {
                $results.notes += 'SixNG index.json was not found at the expected output root; inspect the SixNG output directory.'
            }
        }
        elseif ($hashMatches.Count -gt 1) {
            $results.notes += 'More than one original store has the same name and SHA256; SixNG was skipped to avoid an ambiguous store ID.'
        }
        else {
            $results.notes += 'No exact SHA256 match was found under GameRoot\data\ttdb; SixNG was skipped. OpenRage and Forge9 reports are still available.'
        }
    }
    else {
        $results.notes += 'Selected game root has no data\ttdb folder; SixNG was skipped.'
    }
}
else {
    $results.notes += 'SixNG was skipped because no game root was selected/configured or sixng.exe was not found.'
}

# --- Final report --------------------------------------------------------------
$summaryPath = Join-Path $ReportDir 'one-pack-summary.json'
$results.report_dir = $ReportDir
$results.summary_path = $summaryPath
$results | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $summaryPath -Encoding utf8

Write-Host ''
Write-Host 'CENSUS FINISHED' -ForegroundColor Green
Write-Host "Report folder: $ReportDir"
Write-Host "Summary:       $summaryPath"
Write-Host "Backup:        $BackupPath"
Write-Host 'No texture was resized, no TTPF was rebuilt, and no game file was changed.' -ForegroundColor Yellow
if ($results.notes.Count -gt 0) {
    Write-Host "Notes: $($results.notes.Count)"
    foreach ($note in $results.notes) { Write-Host " - $note" -ForegroundColor Yellow }
}
