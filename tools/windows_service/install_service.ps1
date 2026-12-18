# Installiert den Fernwartung-Dienst (Dauerzugriff) unter Windows. Als Administrator ausführen.
#
#   .\install_service.ps1 -BundleDir ..\..\app\build\windows\x64\runner\Release
#   .\install_service.ps1 -Uninstall
#
# Kopiert das Flutter-Release-Verzeichnis nach "C:\Program Files\Fernwartung" (nur für Administratoren
# beschreibbar, damit niemand die Programmdateien austauschen kann), legt den Dienst an und startet ihn.
[CmdletBinding()]
param(
  [string]$BundleDir,
  [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
$ServiceName = 'FernwartungAgent'
$InstallDir = Join-Path $env:ProgramFiles 'Fernwartung'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Bitte als Administrator ausführen.' }

if ($Uninstall) {
  if (Get-Service $ServiceName -ErrorAction SilentlyContinue) {
    Stop-Service $ServiceName -Force -ErrorAction SilentlyContinue
    sc.exe delete $ServiceName | Out-Null
  }
  Get-Process fernwartung -ErrorAction SilentlyContinue | Stop-Process -Force
  if (Test-Path $InstallDir) { Remove-Item $InstallDir -Recurse -Force }
  Write-Host 'Dienst und Programmdateien entfernt.'
  return
}

if (-not $BundleDir) { throw 'Bitte -BundleDir angeben (Release-Ordner mit fernwartung.exe).' }
$agentSrc = Join-Path $BundleDir 'fernwartung.exe'
$serviceSrc = Join-Path $PSScriptRoot 'fernwartung_service.exe'
if (-not (Test-Path $agentSrc)) { throw "fernwartung.exe nicht gefunden in $BundleDir" }
if (-not (Test-Path $serviceSrc)) { throw 'fernwartung_service.exe fehlt. Zuerst build.bat ausführen.' }

if (Get-Service $ServiceName -ErrorAction SilentlyContinue) {
  Stop-Service $ServiceName -Force -ErrorAction SilentlyContinue
  sc.exe delete $ServiceName | Out-Null
  Start-Sleep -Seconds 1
}
Get-Process fernwartung -ErrorAction SilentlyContinue | Stop-Process -Force

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item -Path (Join-Path $BundleDir '*') -Destination $InstallDir -Recurse -Force
Copy-Item -Path $serviceSrc -Destination $InstallDir -Force

# Standard-ACLs von Program Files: Schreiben nur für Administratoren/SYSTEM
$agent = Join-Path $InstallDir 'fernwartung.exe'
$svc = Join-Path $InstallDir 'fernwartung_service.exe'
$binPath = "`"$svc`" `"$agent`""

sc.exe create $ServiceName binPath= $binPath start= auto DisplayName= 'Fernwartung Agent (Dauerzugriff)' | Out-Null
sc.exe description $ServiceName 'Startet den Fernwartung-Agenten in der Sitzung des angemeldeten Benutzers. Dauerzugriff ist nur aktiv, wenn der Benutzer ihn in der App eingerichtet hat.' | Out-Null
sc.exe failure $ServiceName reset= 86400 actions= restart/5000/restart/5000/restart/60000 | Out-Null
Start-Service $ServiceName
Write-Host "Dienst '$ServiceName' installiert und gestartet."
Write-Host 'Dauerzugriff selbst richtet der Benutzer in der App ein (Symbol oben rechts in "Gerät freigeben").'
