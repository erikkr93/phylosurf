param(
    [ValidateSet("Debug", "Release")]
    [string]$Mode = "Debug",
    [string]$FlutterBin = "",
    [switch]$PackageZip
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

if (-not $FlutterBin) {
    $flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($flutterCmd) {
        $FlutterBin = $flutterCmd.Source
    } elseif (Test-Path "C:\Users\erikkr\flutter\bin\flutter.bat") {
        $FlutterBin = "C:\Users\erikkr\flutter\bin\flutter.bat"
    } else {
        $FlutterBin = "flutter"
    }
}

# Ensure WinGet-installed nuget.exe (required by flutter_tts on Windows) is on PATH.
if (-not (Get-Command nuget -ErrorAction SilentlyContinue)) {
    $wingetLinks = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"
    if (Test-Path (Join-Path $wingetLinks "nuget.exe")) {
        $env:PATH = "$wingetLinks;$env:PATH"
    }
}

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$PubspecPath = Join-Path $RepoRoot "pubspec.yaml"
$RunnerDir = Join-Path $RepoRoot "build\windows\x64\runner\$Mode"
$LabDir = Join-Path $RepoRoot "build\tts_lab\windows\$Mode"
$LabExe = Join-Path $LabDir "phylosurf_tts_lab.exe"
$DistDir = Join-Path $RepoRoot "dist"

$modeFlag = if ($Mode -eq "Release") { "--release" } else { "--debug" }

# Preserve any existing main-app runner bundle so building the TTS Lab never
# leaves build\windows\x64\runner\<Mode>\phylosurf.exe running tts_lab_main.dart.
$BackupDir = Join-Path ([System.IO.Path]::GetTempPath()) ("phylosurf_main_backup_" + [System.Guid]::NewGuid().ToString("N"))
$HasMainBackup = $false
if (Test-Path (Join-Path $RunnerDir "phylosurf.exe")) {
    New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
    Copy-Item -Path (Join-Path $RunnerDir "*") -Destination $BackupDir -Recurse -Force
    $HasMainBackup = $true
}

Push-Location $RepoRoot
try {
    Write-Host "Building PhyloSurf TTS Validation Lab ($Mode)..." -ForegroundColor Cyan
    & $FlutterBin build windows $modeFlag -t lib\tts_lab_main.dart
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter build for TTS Validation Lab failed with exit code $LASTEXITCODE"
    }

    if (-not (Test-Path $LabExe)) {
        throw "Expected standalone TTS Validation Lab binary not found at $LabExe"
    }

    if ($PackageZip) {
        $versionMatch = Select-String -Path $PubspecPath -Pattern '^\s*version:\s*([^\s+]+)' | Select-Object -First 1
        $AppVersion = if ($versionMatch) { $versionMatch.Matches[0].Groups[1].Value } else { "1.0.0" }

        New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
        $StageName = "PhyloSurf-TTS-Lab-$AppVersion-Windows-x64-$Mode"
        $StageDir = Join-Path $DistDir $StageName
        if (Test-Path $StageDir) {
            Remove-Item -Recurse -Force $StageDir
        }
        New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
        Copy-Item -Path (Join-Path $LabDir "*") -Destination $StageDir -Recurse -Force

        $vcRuntimeDlls = @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll")
        foreach ($dll in $vcRuntimeDlls) {
            $sysPath = Join-Path "$env:SystemRoot\System32" $dll
            if (Test-Path $sysPath) {
                Copy-Item -Path $sysPath -Destination $StageDir -Force
            }
        }

        $ZipPath = Join-Path $DistDir "$StageName.zip"
        if (Test-Path $ZipPath) {
            Remove-Item -Force $ZipPath
        }
        Write-Host "Creating portable TTS Lab ZIP: $ZipPath" -ForegroundColor Cyan
        Compress-Archive -Path $StageDir -DestinationPath $ZipPath -CompressionLevel Optimal
        Remove-Item -Recurse -Force $StageDir
    }
}
finally {
    Pop-Location
    if ($HasMainBackup) {
        if (Test-Path $RunnerDir) {
            Remove-Item -Recurse -Force $RunnerDir
        }
        New-Item -ItemType Directory -Force -Path $RunnerDir | Out-Null
        Copy-Item -Path (Join-Path $BackupDir "*") -Destination $RunnerDir -Recurse -Force
        Remove-Item -Recurse -Force $BackupDir
    } elseif (Test-Path $RunnerDir) {
        # No prior main-app build existed; avoid leaving a misleading phylosurf.exe
        # that actually runs the TTS Lab entrypoint.
        $labRunnerExe = Join-Path $RunnerDir "phylosurf.exe"
        $labRunnerData = Join-Path $RunnerDir "data"
        if (Test-Path $labRunnerExe) { Remove-Item -Force $labRunnerExe }
        if (Test-Path $labRunnerData) { Remove-Item -Recurse -Force $labRunnerData }
    }
}

Write-Host ""
Write-Host "Standalone TTS Validation Lab ready:" -ForegroundColor Green
Write-Host "  $LabExe" -ForegroundColor Green
