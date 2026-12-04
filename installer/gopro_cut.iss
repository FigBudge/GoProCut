; Installer für GoPro Cut (Inno Setup 6)
; Bauen:  powershell -ExecutionPolicy Bypass -File installer\build_installer.ps1
; Release: powershell -ExecutionPolicy Bypass -File installer\release.ps1

#define AppName "GoPro Cut"
; Wird von installer\release.ps1 hochgezählt; build_installer.ps1 übergibt
; die Version aus pubspec.yaml zusätzlich per /DAppVersion.
#ifndef AppVersion
  #define AppVersion "1.2.0"
#endif
#define AppExe "gopro_cut.exe"
#define BuildDir "..\build\windows\x64\runner\Release"
; build_installer.ps1 übergibt den gefundenen Ordner per /DCrtDir
#ifndef CrtDir
  #define CrtDir "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Redist\MSVC\14.44.35112\x64\Microsoft.VC143.CRT"
#endif

[Setup]
AppId={{6F1C2B9A-4E3D-4B8E-9C21-7A5D3E2F1B60}
AppName={#AppName}
AppVersion={#AppVersion}
VersionInfoVersion={#AppVersion}
AppPublisher=Niklas
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes
; Ohne Adminrechte installierbar; auf Wunsch für alle Benutzer
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\dist
OutputBaseFilename=GoProCut_Setup_{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
MinVersion=10.0
; Laufendes GoPro Cut vor dem Update schließen (auch im Silent-Modus).
; Der Neustart passiert über [Run], damit er auch bei /SILENT klappt.
CloseApplications=force
CloseApplicationsFilter=*.exe,*.dll
RestartApplications=no

[Languages]
Name: "de"; MessagesFile: "compiler:Languages\German.isl"
Name: "en"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "startmenu"; Description: "Im Startmenü verknüpfen (GoPro Cut über „Start“ finden)"; GroupDescription: "{cm:AdditionalIcons}"
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#BuildDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
; Visual-C++-Laufzeit direkt neben die EXE (kein separates Redist nötig)
Source: "{#CrtDir}\msvcp140.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#CrtDir}\msvcp140_1.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#CrtDir}\msvcp140_2.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#CrtDir}\vcruntime140.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#CrtDir}\vcruntime140_1.dll"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: startmenu
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
; Normale Installation: Häkchen „GoPro Cut starten“ am Ende
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
; Update aus der App (/SILENT oder /VERYSILENT): automatisch neu starten,
; außer es wurde /NORUN übergeben
Filename: "{app}\{#AppExe}"; Flags: nowait runasoriginaluser; Check: ShouldRestartApp

[Code]
function ShouldRestartApp: Boolean;
var
  I: Integer;
begin
  Result := WizardSilent;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), '/NORUN') = 0 then
      Result := False;
end;
