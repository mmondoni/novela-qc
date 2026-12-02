#ifndef AppVersion
  #define AppVersion "1.3.1"
#endif

[Setup]
AppId={{8D6E4A9F-2C1B-4E7C-9A11-7F3E5D8B9120}
AppName=NovelaQC
AppVersion={#AppVersion}
AppVerName=NovelaQC v{#AppVersion}
AppPublisher=Marcos Mondoni
AppPublisherURL=https://github.com/mmondoni/novela-qc
AppSupportURL=https://github.com/mmondoni/novela-qc/releases
DefaultDirName={autopf}\NovelaQC
DefaultGroupName=NovelaQC
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=dist
OutputBaseFilename=NovelaQC-v{#AppVersion}-Windows-Setup
SetupIconFile=novelaqc.ico
UninstallDisplayIcon={app}\NovelaQC.exe
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "dist\NovelaQC\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\NovelaQC"; Filename: "{app}\NovelaQC.exe"
Name: "{group}\Desinstalar NovelaQC"; Filename: "{uninstallexe}"
Name: "{autodesktop}\NovelaQC"; Filename: "{app}\NovelaQC.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\NovelaQC.exe"; Description: "{cm:LaunchProgram,NovelaQC}"; Flags: nowait postinstall skipifsilent
