# Veröffentlicht eine neue Version von GoPro Cut als GitHub Release.
#
#   powershell -ExecutionPolicy Bypass -File installer\release.ps1                    # 1.1.0 -> 1.1.1
#   powershell -ExecutionPolicy Bypass -File installer\release.ps1 -Bump minor -Notes "Neu: ..."
#   powershell -ExecutionPolicy Bypass -File installer\release.ps1 -Version 2.0.0 -NotesFile notes.md
#   powershell -ExecutionPolicy Bypass -File installer\release.ps1 -DryRun            # nur anzeigen
#
# Ablauf: Version in pubspec.yaml + gopro_cut.iss hochzählen -> Installer bauen ->
#         Commit + Tag vX.Y.Z pushen -> gh release create mit GoProCut_Setup_X.Y.Z.exe
param(
  [ValidateSet('patch', 'minor', 'major')]
  [string]$Bump = 'patch',
  [string]$Version,
  [string]$Notes,
  [string]$NotesFile,
  [switch]$DryRun,
  [switch]$AllowDirty
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root
$pubspec = Join-Path $root 'pubspec.yaml'
$iss = Join-Path $root 'installer\gopro_cut.iss'
$repo = 'FigBudge/GoProCut'

# --- aktuelle Version lesen ---------------------------------------------------
$pubText = [IO.File]::ReadAllText($pubspec)
$m = [regex]::Match($pubText, '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?\s*$')
if (-not $m.Success) { throw 'Keine gültige "version:" in pubspec.yaml gefunden.' }
$cur = @([int]$m.Groups[1].Value, [int]$m.Groups[2].Value, [int]$m.Groups[3].Value)
$build = if ($m.Groups[4].Success) { [int]$m.Groups[4].Value } else { 0 }
$current = $cur -join '.'

# --- neue Version berechnen ------------------------------------------------------
if ($Version) {
  $Version = $Version.TrimStart('v', 'V')
  if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Ungültige Version '$Version' (erwartet z. B. 1.2.0)." }
  $new = $Version
} else {
  switch ($Bump) {
    'major' { $new = "$($cur[0] + 1).0.0" }
    'minor' { $new = "$($cur[0]).$($cur[1] + 1).0" }
    default { $new = "$($cur[0]).$($cur[1]).$($cur[2] + 1)" }
  }
}
$newBuild = $build + 1
$tag = "v$new"
$asset = Join-Path $root "dist\GoProCut_Setup_$new.exe"

Write-Host "GoPro Cut: $current  ->  $new  (Build $newBuild, Tag $tag)"
if ($DryRun) {
  Write-Host '[DryRun] Es wird nichts verändert, gebaut oder veröffentlicht.'
  Write-Host "[DryRun] Installer wäre: $asset"
  exit 0
}

# --- Vorbedingungen ----------------------------------------------------------------
if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { throw 'GitHub CLI "gh" nicht gefunden.' }
gh auth status *> $null
if ($LASTEXITCODE -ne 0) { throw 'Nicht bei GitHub angemeldet: gh auth login' }
$dirty = git status --porcelain --untracked-files=no
if ($dirty -and -not $AllowDirty) {
  throw "Es gibt uncommittete Änderungen. Erst committen (oder -AllowDirty angeben):`n$dirty"
}
git rev-parse -q --verify "refs/tags/$tag" *> $null
if ($LASTEXITCODE -eq 0) { throw "Tag $tag existiert bereits." }
$parsedVersion = [version]$new
if ($parsedVersion -le [version]$current -and -not $Version) { throw 'Neue Version ist nicht größer.' }

# --- Version in Dateien schreiben ---------------------------------------------------
$pubText = [regex]::Replace($pubText, '(?m)^version:.*$', "version: $new+$newBuild")
[IO.File]::WriteAllText($pubspec, $pubText, (New-Object Text.UTF8Encoding $false))

$issText = [IO.File]::ReadAllText($iss)
$issText = [regex]::Replace($issText, '(#define AppVersion ")[^"]*(")', "`${1}$new`${2}")
[IO.File]::WriteAllText($iss, $issText, (New-Object Text.UTF8Encoding $true))  # Inno braucht BOM

# --- bauen -----------------------------------------------------------------------------
& (Join-Path $PSScriptRoot 'build_installer.ps1')
if (-not (Test-Path $asset)) { throw "Installer wurde nicht erzeugt: $asset" }

# --- Commit, Tag, Push ------------------------------------------------------------------
git add $pubspec $iss
git commit -m "Version $new"
if ($LASTEXITCODE -ne 0) { throw 'git commit fehlgeschlagen' }
git tag -a $tag -m "GoPro Cut $new"
git push origin HEAD
git push origin $tag
if ($LASTEXITCODE -ne 0) { throw 'git push fehlgeschlagen' }

# --- GitHub Release ------------------------------------------------------------------------
$ghArgs = @('release', 'create', $tag, $asset, '--repo', $repo, '--title', "GoPro Cut $new", '--verify-tag')
if ($NotesFile) { $ghArgs += @('--notes-file', $NotesFile) }
elseif ($Notes) { $ghArgs += @('--notes', $Notes) }
else { $ghArgs += '--generate-notes' }
gh @ghArgs
if ($LASTEXITCODE -ne 0) { throw 'gh release create fehlgeschlagen' }

Write-Host ''
Write-Host "Veröffentlicht: https://github.com/$repo/releases/tag/$tag"
Write-Host 'Installierte Versionen melden das Update beim nächsten Start.'
