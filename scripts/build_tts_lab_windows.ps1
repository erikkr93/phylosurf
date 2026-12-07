# Local Debug-only build helper for the PhyloSurf TTS Validation Lab.
# Outputs build\tts_lab\windows\Debug\phylosurf_tts_lab.exe and is never part
# of release packages.
param(
    [string]$FlutterBin = ""
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

if (-not $FlutterBin) {
    $userFlutterBat = if ($env:USERPROFILE) { Join-Path $env:USERPROFILE "flutter\bin\flutter.bat" } else { $null }
    $flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
    if ($flutterCmd) {
        $FlutterBin = $flutterCmd.Source
    } elseif ($userFlutterBat -and (Test-Path $userFlutterBat)) {
        $FlutterBin = $userFlutterBat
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
$RunnerDir = Join-Path $RepoRoot "build\windows\x64\runner\Debug"
$LabDir = Join-Path $RepoRoot "build\tts_lab\windows\Debug"
$LabExe = Join-Path $LabDir "phylosurf_tts_lab.exe"

# Preserve any existing main-app Debug runner bundle so building the TTS Lab
# never leaves build\windows\x64\runner\Debug\phylosurf.exe running tts_lab_main.dart.
$BackupDir = Join-Path ([System.IO.Path]::GetTempPath()) ("phylosurf_main_backup_" + [System.Guid]::NewGuid().ToString("N"))
$HasMainBackup = $false
if (Test-Path (Join-Path $RunnerDir "phylosurf.exe")) {
    New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
    Copy-Item -Path (Join-Path $RunnerDir "*") -Destination $BackupDir -Recurse -Force
    $HasMainBackup = $true
}

Push-Location $RepoRoot
try {
    Write-Host "Building PhyloSurf TTS Validation Lab (Debug only)..." -ForegroundColor Cyan
    & $FlutterBin build windows --debug -t lib\tts_lab_main.dart
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter build for TTS Validation Lab failed with exit code $LASTEXITCODE"
    }

    if (-not (Test-Path $LabExe)) {
        throw "Expected standalone TTS Validation Lab binary not found at $LabExe"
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
Write-Host "Standalone TTS Validation Lab (Debug) ready:" -ForegroundColor Green
Write-Host "  $LabExe" -ForegroundColor Green
