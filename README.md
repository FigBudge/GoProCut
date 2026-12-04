# GoPro Cut

Ein schlanker Videoeditor für GoPro-Aufnahmen (Windows, Flutter + mpv + FFmpeg).

## Funktionen
- **Import** per Drag & Drop oder Dialog, auch ganze `DCIM\100GOPRO`-Ordner. GoPro-Kapitel
  (GX01…, GX02…) werden automatisch richtig sortiert.
- **Flüssige Vorschau**: Hardware-Decoding über mpv; die GoPro-Proxys (`.LRV`) werden automatisch
  für die Vorschau genutzt (Schalter „Proxy“), der Export nutzt immer die Originale.
- **Schneiden**: Anfang/Ende mit `I`/`O`, Ränder in der Timeline ziehen, Teilen mit `S`,
  Reihenfolge per Drag & Drop, Rückgängig mit `Strg+Z`.
- **Navigieren**: `←`/`→` Bild für Bild (`Umschalt` = 10 Bilder), `Strg+←`/`Strg+→` 10 Sekunden
  springen (auch während der Wiedergabe, gedrückt halten = mehrfach), `Pos1`/`Ende`.
- **Farbe** (optional): Helligkeit, Kontrast, Sättigung, Gamma, Presets, „auf alle Clips anwenden“.
- **Musik**: eigene Spur mit beliebig vielen Stücken – verschieben, Ränder ziehen zum Zuschneiden,
  am Playhead teilen (`S`), Ein-/Ausblenden über die Griffe an den oberen Ecken.
  **Lautstärkekurve**: Doppelklick auf die Musik setzt einen Punkt (Höhe = Lautstärke), Punkte
  ziehen, Doppelklick auf einen Punkt entfernt ihn – z. B. vor dem Drop leiser, dann hoch.
  **„Musik mitschneiden“**: Teilen und Löschen von Video wirkt auch auf die Musik darunter.
- **Export**: einzelner Clip, eine Auswahl (Strg+Klick), alle Clips einzeln oder der ganze Film
  mit Musik – im Quer- oder Hochformat 9:16. H.264/H.265, nutzt automatisch NVIDIA NVENC /
  Intel QSV / AMD AMF; für Einzelclips auch verlustfrei ohne Neukodierung.
- Projekte speichern/öffnen (`.gpcut`), automatische Updates über GitHub Releases.
- **Nichts geht verloren**: Der Bearbeitungsstand wird laufend automatisch gesichert
  (`%APPDATA%\GoProCut\session.json`) und beim nächsten Start wiederhergestellt – auch nach
  einem Absturz oder Update. Beim Schließen mit ungespeicherten Änderungen fragt GoPro Cut nach.
- **Fehlerbericht**: Menü (☰) → „Fehlerbericht erstellen …“ packt Beschreibung, Protokoll
  (`%APPDATA%\GoProCut\logs`), System-Infos und optional den Projektstand in eine ZIP auf dem
  Desktop – die kann man dem Entwickler schicken oder an ein GitHub-Issue hängen.

## Installation
1. Den neuesten Installer herunterladen:
   **[GoProCut_Setup_*.exe – neueste Version](https://github.com/FigBudge/GoProCut/releases/latest)**
2. Ausführen – keine Adminrechte nötig, FFmpeg und alles Weitere ist enthalten (Windows 10/11, 64 Bit).
3. Falls Windows SmartScreen „Der Computer wurde durch Windows geschützt“ anzeigt (der Installer ist
   nicht signiert): auf **„Weitere Informationen“** → **„Trotzdem ausführen“** klicken.

Neue Versionen meldet GoPro Cut danach beim Start von selbst.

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
Die Version kommt aus `pubspec.yaml`.

## Updates veröffentlichen
GoPro Cut fragt beim Start im Hintergrund
`https://api.github.com/repos/FigBudge/GoProCut/releases/latest` ab und vergleicht den Tag
(z. B. `v1.2.0`) mit der eigenen Version. Ist er neuer, erscheint ein Hinweis mit den Release-Notes;
über das Menü (☰) → „Nach Updates suchen“ geht das auch von Hand. Ohne Internet passiert nichts.
Bei „Jetzt installieren“ wird nach ungespeicherten Änderungen gefragt, `GoProCut_Setup_*.exe` aus
dem Release in den Temp-Ordner geladen und mit `/SILENT /SUPPRESSMSGBOXES /NORESTART` gestartet.
Der Installer schließt die laufende App und startet sie danach automatisch neu.

Eine neue Version veröffentlichen (setzt `gh auth login` und einen sauberen Git-Stand voraus):
```powershell
# Patch: 1.1.0 -> 1.1.1, Notes werden aus den Commits erzeugt
powershell -ExecutionPolicy Bypass -File installer\release.ps1

# Mit eigener Beschreibung bzw. anderer Stufe
powershell -ExecutionPolicy Bypass -File installer\release.ps1 -Bump minor -Notes "Neu: Hochformat-Export"
powershell -ExecutionPolicy Bypass -File installer\release.ps1 -Version 2.0.0 -NotesFile notes.md

# Nur anzeigen, was passieren würde
powershell -ExecutionPolicy Bypass -File installer\release.ps1 -DryRun
```
Das Skript zählt die Version in `pubspec.yaml` und `installer\gopro_cut.iss` hoch, baut den Installer,
committet, setzt den Tag `vX.Y.Z`, pusht und legt mit `gh release create` das Release mit
`GoProCut_Setup_X.Y.Z.exe` als Anhang an. Die Release-Notes erscheinen in der App als Changelog.

Wichtig: Updates kommen nur bei Installationen an, die den Updater schon enthalten. Die früher
gebauten Installer 1.0.0/1.1.0 haben ihn noch nicht – dort einmal von Hand den ersten per
`release.ps1` veröffentlichten Installer ausführen, danach läuft alles automatisch.

## Tests
```powershell
$env:GOPRO_TEST_MEDIA = "<Ordner mit Testvideos>"; flutter test
```
Integrationstests in der echten App (echte mpv-Player; jede Datei einzeln starten):
```powershell
flutter test integration_test\playback_test.dart -d windows --dart-define=MEDIA=<Ordner mit Testvideos>
flutter test integration_test\music_preview_test.dart -d windows --dart-define=MEDIA=<Ordner mit Testvideos>
```
Der Testordner braucht `GX010042.MP4`, `GX020042.MP4`, `GL010042.LRV` und `song.mp3`.
