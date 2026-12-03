# GoPro Cut

Ein schlanker Videoeditor für GoPro-Aufnahmen (Windows, Flutter + mpv + FFmpeg).

## Funktionen
- **Import** per Drag & Drop oder Dialog, auch ganze `DCIM\100GOPRO`-Ordner. GoPro-Kapitel
  (GX01…, GX02…) werden automatisch richtig sortiert.
- **Flüssige Vorschau**: Hardware-Decoding über mpv; die GoPro-Proxys (`.LRV`) werden automatisch
  für die Vorschau genutzt (Schalter „Proxy“), der Export nutzt immer die Originale.
- **Schneiden**: Anfang/Ende mit `I`/`O`, Ränder in der Timeline ziehen, Teilen mit `S`,
  Reihenfolge per Drag & Drop, Rückgängig mit `Strg+Z`.
- **Farbe** (optional): Helligkeit, Kontrast, Sättigung, Gamma, Presets, „auf alle Clips anwenden“.
- **Musik**: eigene Spur, verschiebbar, Lautstärke, Song-Startpunkt, Ausblenden am Ende.
- **Export**: einzelner Clip, alle Clips einzeln oder der ganze Film mit Musik.
  H.264/H.265, nutzt automatisch NVIDIA NVENC / Intel QSV / AMD AMF; für Einzelclips auch
  verlustfrei ohne Neukodierung.
- Projekte speichern/öffnen (`.gpcut`).

## Entwickeln
```powershell
powershell -ExecutionPolicy Bypass -File tools\get_ffmpeg.ps1   # einmalig: FFmpeg holen
flutter run -d windows
```
FFmpeg liegt in `third_party\ffmpeg` (gyan.dev „essentials“-Build). Die EXEs sind zu groß fürs
Git-Repo und werden mit `tools\get_ffmpeg.ps1` nachgeladen; beim Build landen sie neben der EXE.
Unter Windows muss der Entwicklermodus aktiv sein (Symlinks für Plugins).

## Installer bauen
```powershell
powershell -ExecutionPolicy Bypass -File installer\build_installer.ps1
```
Ergebnis: `dist\GoProCut_Setup_<version>.exe`. Er installiert ohne Adminrechte und bringt
FFmpeg sowie die Visual-C++-Laufzeit mit, auf dem Zielrechner muss also nichts weiter installiert werden.

## Tests
```powershell
$env:GOPRO_TEST_MEDIA = "<Ordner mit Testvideos>"; flutter test
```
