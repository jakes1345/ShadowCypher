; Windows installer for the ShadowCypher desktop app (Inno Setup 6).
;
; Built by .github/workflows/release-desktop.yml from a staging folder made by
; `cmake --install` plus windeployqt:
;   ISCC.exe /DAppVersion=1.1.0 /DStageDir=<stage> /DOutputDir=<out> shadowcypher.iss
;
; Installs per user by default (no administrator rights needed), with the
; option to install for all users.

#ifndef AppVersion
  #error AppVersion must be defined
#endif
#ifndef StageDir
  #error StageDir must be defined
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

[Setup]
AppId={{6B1F5C2E-8E1D-4B8F-9C3A-5D2E7A9B4C10}
AppName=ShadowCypher
AppVersion={#AppVersion}
AppVerName=ShadowCypher {#AppVersion}
AppPublisher=ShadowCypher
AppPublisherURL=https://shadowcypher.site
AppSupportURL=https://github.com/jakes1345/ShadowCypher/issues
AppUpdatesURL=https://github.com/jakes1345/ShadowCypher/releases
DefaultDirName={autopf}\ShadowCypher
DefaultGroupName=ShadowCypher
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
LicenseFile={#StageDir}\LICENSE.txt
OutputDir={#OutputDir}
OutputBaseFilename=ShadowCypher-{#AppVersion}-windows-x64-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\bin\shadowcypher.exe
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\ShadowCypher"; Filename: "{app}\bin\shadowcypher.exe"; WorkingDir: "{app}\bin"
Name: "{group}\Uninstall ShadowCypher"; Filename: "{uninstallexe}"
Name: "{autodesktop}\ShadowCypher"; Filename: "{app}\bin\shadowcypher.exe"; WorkingDir: "{app}\bin"; Tasks: desktopicon

[Run]
Filename: "{app}\bin\shadowcypher.exe"; Description: "{cm:LaunchProgram,ShadowCypher}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; The app starts its background daemon; stop it so its files can be removed.
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM shadowcypher-daemon.exe"; Flags: runhidden; RunOnceId: "StopDaemon"
Filename: "{sys}\taskkill.exe"; Parameters: "/F /IM shadowcypher.exe"; Flags: runhidden; RunOnceId: "StopApp"
