@echo off
setlocal EnableExtensions
cd /d "%~dp0"

net session >nul 2>nul
if not "%errorlevel%"=="0" (
  echo.
  echo This repair tool must be run as administrator.
  echo Right-click this file and choose Run as administrator.
  echo.
  pause
  exit /b 1
)

set "TMPPS=%TEMP%\autodesk103-repair-%RANDOM%%RANDOM%.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$text = Get-Content -LiteralPath '%~f0' -Raw; $marker = ':__' + 'POWERSHELL_BELOW__'; $idx = $text.IndexOf($marker); if ($idx -lt 0) { throw 'Payload marker not found.' }; $payload = $text.Substring($idx + $marker.Length); [System.IO.File]::WriteAllText($env:TMPPS, $payload, [System.Text.Encoding]::ASCII)"
if errorlevel 1 (
  echo Failed to extract embedded PowerShell payload.
  pause
  exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%TMPPS%" %*
set "CODE=%ERRORLEVEL%"
del /f /q "%TMPPS%" >nul 2>nul
if not "%CODE%"=="0" (
  echo.
  echo Repair finished with exit code %CODE%.
  pause
)
exit /b %CODE%
:__POWERSHELL_BELOW__
param(
  [switch]$Aggressive,
  [switch]$NoPause
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Version 2.0

function Write-Step([string]$Message) {
  Write-Host "`n=== $Message ===" -ForegroundColor Cyan
}

function Write-Info([string]$Message) {
  Write-Host $Message -ForegroundColor Gray
}

function Test-Admin {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = [Security.Principal.WindowsPrincipal]::new($identity)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Ensure-Admin {
  if (Test-Admin) { return }
  Write-Host 'This repair script must be run as administrator.' -ForegroundColor Red
  Write-Host 'Right-click the BAT/CMD launcher and choose Run as administrator.' -ForegroundColor Yellow
  exit 1
}

function Export-RegIfExists([string]$RegKey, [string]$OutFile) {
  & reg.exe query $RegKey *> $null
  if ($LASTEXITCODE -eq 0) {
    & reg.exe export $RegKey $OutFile /y *> $null
    Write-Info "Backed up reg: $RegKey"
  }
}

function Backup-IfExists([string]$Path, [string]$BackupDir) {
  if (-not (Test-Path -LiteralPath $Path)) { return }
  $name = [IO.Path]::GetFileName($Path)
  if (-not $name) { $name = 'root' }
  $dest = Join-Path $BackupDir $name
  try {
    if ((Get-Item -LiteralPath $Path).PSIsContainer) {
      Copy-Item -LiteralPath $Path -Destination $dest -Recurse -Force -ErrorAction Stop
    } else {
      Copy-Item -LiteralPath $Path -Destination $dest -Force -ErrorAction Stop
    }
    Write-Info "Backed up path: $Path"
  } catch {
    Write-Warning "Backup failed for ${Path}: $($_.Exception.Message)"
  }
}

function Stop-ProcessesByRegex([string[]]$Patterns) {
  Get-Process -ErrorAction SilentlyContinue | ForEach-Object {
    $name = $_.ProcessName
    foreach ($pattern in $Patterns) {
      if ($name -match $pattern) {
        try {
          Stop-Process -Id $_.Id -Force -ErrorAction Stop
          Write-Info "Stopped process: $name [$($_.Id)]"
        } catch {
          Write-Warning "Failed to stop process ${name}: $($_.Exception.Message)"
        }
        break
      }
    }
  }
}

function Stop-ServiceIfExists([string]$ServiceName) {
  $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
  if (-not $svc) { return }
  try {
    if ($svc.Status -ne 'Stopped') {
      Stop-Service -Name $ServiceName -Force -ErrorAction Stop
      Write-Info "Stopped service: $ServiceName"
    }
  } catch {
    Write-Warning "Failed to stop service ${ServiceName}: $($_.Exception.Message)"
  }
}

function Delete-ServiceIfExists([string]$ServiceName) {
  & sc.exe query "$ServiceName" *> $null
  if ($LASTEXITCODE -ne 0) { return }
  & sc.exe delete "$ServiceName" | Out-Host
}

function Take-Ownership([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return }
  & takeown.exe /F $Path /A /R /D Y *> $null
  & icacls.exe $Path /grant '*S-1-5-32-544:(OI)(CI)F' /T /C *> $null
  & attrib.exe -r -s -h $Path /s /d *> $null
}

function Remove-PathRobust([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) {
    Write-Info "Missing path: $Path"
    return
  }
  Take-Ownership $Path
  try {
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    Write-Info "Removed path: $Path"
  } catch {
    Write-Warning "Remove failed for ${Path}: $($_.Exception.Message)"
    try {
      Rename-Item -LiteralPath $Path -NewName ((Split-Path $Path -Leaf) + '.broken') -ErrorAction Stop
      Write-Info "Renamed path as fallback: $Path"
    } catch {
      Write-Warning "Rename fallback failed for ${Path}: $($_.Exception.Message)"
    }
  }
}

function Remove-RegIfExists([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) {
    Write-Info "Missing reg: $Path"
    return
  }
  try {
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    Write-Info "Removed reg: $Path"
  } catch {
    Write-Warning "Failed reg remove ${Path}: $($_.Exception.Message)"
  }
}

Ensure-Admin

$backupBase = 'C:\Autodesk'
if (-not (Test-Path -LiteralPath $backupBase)) {
  $backupBase = Join-Path $env:TEMP 'AutodeskRepairBackups'
}
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupRoot = Join-Path $backupBase "Alias103-Repair-Backup-$timestamp"
New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null

Write-Step 'Mode'
if ($Aggressive) {
  Write-Host 'Aggressive mode: reset Autodesk ODIS/Access and remove stale shared Autodesk leftovers commonly broken by Geek uninstall.' -ForegroundColor Yellow
} else {
  Write-Host 'Safe mode: reset only Autodesk ODIS/Access state and caches for Error 103 repair.' -ForegroundColor Green
}

Write-Step 'Backup critical Autodesk state'
Backup-IfExists 'C:\ProgramData\Autodesk\ODIS\Install.db' $backupRoot
Backup-IfExists 'C:\ProgramData\Autodesk\ODIS\Package.db' $backupRoot
Backup-IfExists 'C:\ProgramData\Autodesk\ODIS\metadata' $backupRoot
Export-RegIfExists 'HKLM\SOFTWARE\Autodesk\ODIS' (Join-Path $backupRoot 'HKLM_SOFTWARE_Autodesk_ODIS.reg')
Export-RegIfExists 'HKLM\SYSTEM\CurrentControlSet\Services\Autodesk Access Service Host' (Join-Path $backupRoot 'HKLM_SYSTEM_CurrentControlSet_Services_Autodesk_Access_Service_Host.reg')
Export-RegIfExists 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{A3158B3E-5F28-358A-BF1A-9532D8EBC811}' (Join-Path $backupRoot 'ARP_Autodesk_Access.reg')
if ($Aggressive) {
  Export-RegIfExists 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{D207E870-6397-417E-B7DD-720BFBE589A3}' (Join-Path $backupRoot 'ARP_Autodesk_Genuine_Service.reg')
}

Write-Step 'Stop Autodesk processes'
Stop-ProcessesByRegex @(
  'AdskAccess',
  'AdskExecutor',
  'DownloadManager',
  'Autodesk.*Access',
  'ODIS',
  'AdSSO',
  'AdskIdentityManager'
)
if ($Aggressive) {
  Stop-ProcessesByRegex @(
    'Genuine',
    'adskflex',
    'AutodeskDesktopApp'
  )
}

Write-Step 'Stop Autodesk services'
Stop-ServiceIfExists 'Autodesk Access Service Host'
Stop-ServiceIfExists 'AdskLicensingService'
if ($Aggressive) {
  Stop-ServiceIfExists 'Autodesk CER Service'
  Stop-ServiceIfExists 'Autodesk License Server'
}

Write-Step 'Remove Autodesk Access service and registry state'
Delete-ServiceIfExists 'Autodesk Access Service Host'
Remove-RegIfExists 'HKLM:\SYSTEM\CurrentControlSet\Services\Autodesk Access Service Host'
Remove-RegIfExists 'HKLM:\SOFTWARE\Autodesk\ODIS'
Remove-RegIfExists 'HKCU:\SOFTWARE\Autodesk\DDA'
Remove-RegIfExists 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{A3158B3E-5F28-358A-BF1A-9532D8EBC811}'
Remove-RegIfExists 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{A3158B3E-5F28-358A-BF1A-9532D8EBC811}'

Write-Step 'Reset ODIS and Access files'
Remove-PathRobust 'C:\Program Files\Autodesk\AdODIS'
Remove-PathRobust 'C:\ProgramData\Autodesk\ODIS'
Remove-PathRobust "$env:LOCALAPPDATA\Autodesk\ODIS"
Remove-PathRobust "$env:LOCALAPPDATA\Autodesk\Autodesk Access"
Remove-PathRobust "$env:TEMP\odis_download_dest"
Remove-PathRobust 'C:\Autodesk\WI'

if ($Aggressive) {
  Write-Step 'Aggressive cleanup of stale shared remnants'
  Remove-RegIfExists 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{D207E870-6397-417E-B7DD-720BFBE589A3}'
  Remove-RegIfExists 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{D207E870-6397-417E-B7DD-720BFBE589A3}'
  Remove-PathRobust 'C:\Program Files\Autodesk\Genuine Service'
  Remove-PathRobust 'C:\Program Files\Common Files\Autodesk Shared\Interoperability Engine Manager'
}

Write-Step 'Verification'
$verify = @(
  'C:\Program Files\Autodesk\AdODIS',
  'C:\ProgramData\Autodesk\ODIS',
  'HKLM:\SOFTWARE\Autodesk\ODIS',
  'HKLM:\SYSTEM\CurrentControlSet\Services\Autodesk Access Service Host'
)
if ($Aggressive) {
  $verify += 'C:\Program Files\Autodesk\Genuine Service'
}
foreach ($item in $verify) {
  if (Test-Path -LiteralPath $item) {
    Write-Warning "Still exists: $item"
  } else {
    Write-Host "Cleared: $item" -ForegroundColor Green
  }
}

Write-Step 'Next actions'
Write-Host '1) Reboot Windows.' -ForegroundColor Yellow
Write-Host '2) Install the Autodesk product again from full local media by right-clicking setup.exe and choosing Run as administrator.' -ForegroundColor Yellow
Write-Host '3) If safe mode still gives Error 103, rerun this patch with -Aggressive, reboot again, then reinstall.' -ForegroundColor Yellow
Write-Host "Backup folder: $backupRoot" -ForegroundColor Yellow

if (-not $NoPause) {
  Write-Host ''
  Read-Host 'Press Enter to exit'
}

