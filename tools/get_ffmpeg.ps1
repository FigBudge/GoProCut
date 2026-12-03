# Lädt FFmpeg (gyan.dev "release essentials") nach third_party\ffmpeg.
# Die EXEs sind zu groß fürs Git-Repo und werden deshalb hier geholt.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$target = Join-Path $root 'third_party\ffmpeg'
$tmp = Join-Path $env:TEMP 'gopro_cut_ffmpeg'
New-Item -ItemType Directory -Force $target, $tmp | Out-Null
$zip = Join-Path $tmp 'ffmpeg.zip'
Invoke-WebRequest -Uri 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip' -OutFile $zip
Expand-Archive $zip -DestinationPath "$tmp\x" -Force
$bin = Get-ChildItem "$tmp\x" -Recurse -Filter ffmpeg.exe | Select-Object -First 1
Copy-Item $bin.FullName, (Join-Path $bin.DirectoryName 'ffprobe.exe') $target -Force
Remove-Item $tmp -Recurse -Force
Write-Host "FFmpeg liegt jetzt in $target"
