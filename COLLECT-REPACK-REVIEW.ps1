#Requires -Version 7.0
<#
VI Repack - safe review bundle collector
Collects scripts, small reports, tool help/version output and PC diagnostics.
Does NOT copy game archives, TTPF/RPF files, DDS/PNG exports, large caches,
or modify the game/workspace. Output: _INBOX\REPACK-REVIEW-<timestamp>.zip
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = 'C:\VI\Repack'
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { 
    throw "Workspace not found: $Root" 
}

$Stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$Inbox = Join-Path $Root '_INBOX'
$Stage = Join-Path $Inbox "_REPACK-REVIEW-$Stamp"
$Zip = Join-Path $Inbox "REPACK-REVIEW-$Stamp.zip"

Write-Host "Initializing staging directory..." -ForegroundColor Cyan
New-Item -ItemType Directory -Path $Stage -Force | Out-Null

function Copy-IfPresent([string]$RelativePath) {
    $source = Join-Path $Root $RelativePath
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { return }
    $dest = Join-Path $Stage $RelativePath
    New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
    Copy-Item -LiteralPath $source -Destination $dest -Force
}

function Copy-SmallTextTree([string]$RelativePath, [int]$MaxMB = 20) {
    $source = Join-Path $Root $RelativePath
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { return }
    
    $allowed = @('.ps1', '.cmd', '.bat', '.txt', '.md', '.json', '.csv', '.log', '.xml', '.yaml', '.yml', '.toml')
    $exclude = @('.zip', '.7z', '.rar', '.ttfp', '.rpf', '.dds', '.png', '.jpg', '.bin', '.exe', '.dll')
    
    Write-Host "  Scanning: $RelativePath" -ForegroundColor DarkGray
    
    Get-ChildItem -LiteralPath $source -File -Recurse -ErrorAction SilentlyContinue | 
    Where-Object { 
        $ext = $_.Extension.ToLowerInvariant()
        $allowed -contains $ext -and 
        $exclude -notcontains $ext -and 
        $_.Length -le ($MaxMB * 1MB) 
    } | ForEach-Object {
        $rel = $_.FullName.Substring($Root.Length).TrimStart('\')
        $dest = Join-Path $Stage $rel
        New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
        Copy-Item -LiteralPath $_.FullName -Destination $dest -Force
    }
}

function Run-Capture([string]$Exe, [string[]]$Args, [string]$OutFile, [int]$TimeoutSec = 30) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return }
    Write-Host "  Capturing: $(Split-Path $Exe -Leaf)" -ForegroundColor DarkGray
    
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Exe
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    foreach ($arg in $Args) { [void]$psi.ArgumentList.Add($arg) }
    
    $p = [System.Diagnostics.Process]::new()
    $p.StartInfo = $psi
    try {
        [void]$p.Start()
        $ot = $p.StandardOutput.ReadToEndAsync()
        $et = $p.StandardError.ReadToEndAsync()
        
        if (-not $p.WaitForExit($TimeoutSec * 1000)) {
            try { $p.Kill($true) } catch {}
            $body = "TIMEOUT after $TimeoutSec seconds " + [Environment]::NewLine
        } else {
            $body = "EXIT_CODE=$($p.ExitCode) " + [Environment]::NewLine + 
                    $ot.GetAwaiter().GetResult() + [Environment]::NewLine + 
                    "--- STDERR ---" + [Environment]::NewLine + 
                    $et.GetAwaiter().GetResult()
        }
        
        $path = Join-Path $Stage $OutFile
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        [IO.File]::WriteAllText($path, $body, [Text.UTF8Encoding]::new($false))
    } finally { 
        $p.Dispose() 
    }
}

# 1. Workspace scripts and operator notes
Write-Host "Collecting root scripts and notes..." -ForegroundColor Cyan
Get-ChildItem -LiteralPath $Root -File -ErrorAction SilentlyContinue |
Where-Object { $_.Extension -in @('.ps1', '.cmd', '.bat', '.txt', '.md', '.json') -and $_.Length -le 25MB } |
ForEach-Object { 
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $Stage $_.Name) -Force 
}

# 2. Targeted configuration, audit results, census evidence and Qwen handoffs.
# NOTE: '_INBOX' removed from this list to prevent recursively scanning previous large zip bundles.
Write-Host "Collecting targeted directories..." -ForegroundColor Cyan
foreach ($p in @('config', 'reports\candidate-audit', 'reports\texture-census', 'reports\inventory', 'reports\size-estimates', 'working\one-test', 'candidates\unvalidated', 'deploy\rollback', '01_QWEN')) {
    Copy-SmallTextTree -RelativePath $p -MaxMB 20
}
foreach ($p in @('backups\manifests', 'backups\superseded', 'downloads\openrage\OpenRage.md')) { 
    Copy-IfPresent $p 
}

# 3. Local environment identity and tool inventory
Write-Host "Gathering system diagnostics..." -ForegroundColor Cyan
$diag = [System.Collections.Generic.List[string]]::new()
$diag.Add("Collected: $(Get-Date -Format o)")
$diag.Add("Workspace: $Root")
$diag.Add("PowerShell: $($PSVersionTable.PSVersion)")
$diag.Add("OS: $([Environment]::OSVersion.VersionString)")
try {
    $os = Get-CimInstance Win32_OperatingSystem
    $diag.Add("OS caption: $($os.Caption); build: $($os.BuildNumber); architecture: $($os.OSArchitecture)")
    $diag.Add("Physical RAM bytes: $((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory)")
    $diag.Add("CPU: $((Get-CimInstance Win32_Processor | Select-Object -First 1 -ExpandProperty Name))")
    foreach ($v in Get-CimInstance Win32_VideoController) { 
        $diag.Add("GPU: $($v.Name); Driver: $($v.DriverVersion); VideoMemory: $($v.AdapterRAM)") 
    }
} catch { 
    $diag.Add("CIM diagnostic warning: $($_.Exception.Message)") 
}
try {
    $drive = Get-PSDrive -Name (Split-Path -Qualifier $Root).TrimEnd(':')
    $diag.Add("Workspace drive free bytes: $($drive.Free)")
} catch {}
[IO.File]::WriteAllLines((Join-Path $Stage 'SYSTEM-DIAGNOSTICS.txt'), $diag, [Text.UTF8Encoding]::new($false))

# 4. Record hashes of key tools
Write-Host "Hashing key tools..." -ForegroundColor Cyan
$toolRows = [System.Collections.Generic.List[object]]::new()
$toolCandidates = @(
    'tools\SixNG\sixng.exe', 'tools\SixNG\sixng-gui.exe',
    'downloads\directxtex\texconv.exe', 'downloads\directxtex\texdiag.exe', 'downloads\directxtex\texassemble.exe',
    'downloads\forge9\forge9-x86_64-pc-windows-msvc.exe',
    'tools\openrage\build-main\openrage-cli-main.exe',
    'tools\bcpack\bcpack.exe', 'tools\bcpack-rs\target\release\bcpack.exe'
)
foreach ($rel in $toolCandidates) {
    $f = Join-Path $Root $rel
    if (Test-Path -LiteralPath $f -PathType Leaf) {
        $item = Get-Item -LiteralPath $f
        $toolRows.Add([pscustomobject]@{
            path = $rel
            bytes = $item.Length
            last_write = $item.LastWriteTime.ToString('o')
            sha256 = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash
        })
    }
}
$toolRows | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Stage 'TOOL-INVENTORY.json') -Encoding utf8

# 5. Capture command help. SixNG requires its game root even for CLI help.
Write-Host "Capturing tool help output..." -ForegroundColor Cyan
$oldSixngGame = $env:SIXNG_GAME
$oldSixngWork = $env:SIXNG_WORK
$gameRootFile = Join-Path $Root 'config\sixng-game-root.txt'
if (Test-Path -LiteralPath $gameRootFile -PathType Leaf) {
    $configuredGameRoot = (Get-Content -LiteralPath $gameRootFile -Raw).Trim()
    if ($configuredGameRoot -and (Test-Path -LiteralPath $configuredGameRoot -PathType Container)) {
        $env:SIXNG_GAME = $configuredGameRoot
        $env:SIXNG_WORK = Join-Path $Root 'working\sixng'
    }
}
try {
    Run-Capture (Join-Path $Root 'tools\SixNG\sixng.exe') @('--help') 'tool-help\sixng-help.txt'
    Run-Capture (Join-Path $Root 'tools\SixNG\sixng.exe') @('ttpf', '--help') 'tool-help\sixng-ttpf-help.txt'
    Run-Capture (Join-Path $Root 'tools\SixNG\sixng.exe') @('texture-users', '--help') 'tool-help\sixng-texture-users-help.txt'
} finally {
    if ($null -eq $oldSixngGame) { Remove-Item Env:SIXNG_GAME -ErrorAction SilentlyContinue } else { $env:SIXNG_GAME = $oldSixngGame }
    if ($null -eq $oldSixngWork) { Remove-Item Env:SIXNG_WORK -ErrorAction SilentlyContinue } else { $env:SIXNG_WORK = $oldSixngWork }
}
Run-Capture (Join-Path $Root 'downloads\directxtex\texconv.exe') @('-?') 'tool-help\texconv-help.txt'
Run-Capture (Join-Path $Root 'downloads\directxtex\texdiag.exe') @('-?') 'tool-help\texdiag-help.txt'
Run-Capture (Join-Path $Root 'downloads\forge9\forge9-x86_64-pc-windows-msvc.exe') @('--help') 'tool-help\forge9-help.txt'
$openRageCli = Join-Path $Root 'tools\openrage\build-main\openrage-cli-main.exe'
Run-Capture $openRageCli @('--help') 'tool-help\openrage-cli-help.txt'
Run-Capture $openRageCli @('ttpf') 'tool-help\openrage-ttpf-help.txt'

$nvsmi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
if ($nvsmi) { Run-Capture $nvsmi.Source @('-q') 'NVIDIA-SMI-Q.txt' 20 }

# 6. Manifest and zip
Write-Host "Generating manifest and compressing bundle (this may take a moment)..." -ForegroundColor Cyan
$manifest = Get-ChildItem -LiteralPath $Stage -File -Recurse |
ForEach-Object { 
    [pscustomobject]@{
        path = $_.FullName.Substring($Stage.Length).TrimStart('\')
        bytes = $_.Length
        sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    } 
}
$manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Stage 'BUNDLE-MANIFEST.json') -Encoding utf8

if (Test-Path -LiteralPath $Zip) { Remove-Item -LiteralPath $Zip -Force }
Compress-Archive -Path (Join-Path $Stage '*') -DestinationPath $Zip -CompressionLevel Optimal

Write-Host ''
Write-Host '✅ REVIEW BUNDLE CREATED SUCCESSFULLY' -ForegroundColor Green
Write-Host $Zip -ForegroundColor Cyan
Write-Host "Staging folder: $Stage"
Write-Host 'Bundle excludes game archives, TTPF/RPF, DDS/PNG exports, and large caches.'
