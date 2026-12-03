# Baut die Release-Version und erzeugt dist\GoProCut_Setup_x.y.z.exe
# Die Version kommt aus pubspec.yaml.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

$version = (Select-String -Path "$root\pubspec.yaml" -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)').Matches[0].Groups[1].Value
Write-Host "Baue GoPro Cut $version ..."

flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw 'flutter build fehlgeschlagen' }

$iscc = @(
  "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
  "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 nicht gefunden (winget install JRSoftware.InnoSetup)' }

# Visual-C++-Laufzeit aus der VS-Installation suchen
$crt = Get-ChildItem "C:\Program Files*\Microsoft Visual Studio\*\*\VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT" -Directory -ErrorAction SilentlyContinue |
  Sort-Object FullName -Descending | Select-Object -First 1
$isccArgs = @("/DAppVersion=$version")
if ($crt) { $isccArgs += "/DCrtDir=$($crt.FullName)" }

& $iscc @isccArgs "$root\installer\gopro_cut.iss"
if ($LASTEXITCODE -ne 0) { throw 'Inno Setup fehlgeschlagen' }
Write-Host "Fertig: $root\dist\GoProCut_Setup_$version.exe"
