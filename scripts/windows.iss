[Setup]
AppId={{DA77BFBB-F9F6-4904-8890-699D97D989BE}
AppName=Procs
AppVersion=0.3.0
AppPublisher=Procs
DefaultDirName={autopf}\Procs
DefaultGroupName=Procs
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
SetupIconFile=..\client\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\procs.exe
OutputDir=..\dist
OutputBaseFilename=Procs-0.3.0-windows-x64-setup
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\dist\Procs-0.3.0-windows-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Procs"; Filename: "{app}\procs.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\Procs"; Filename: "{app}\procs.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Key, Command: String;
begin
  Key := 'Software\Microsoft\Windows\CurrentVersion\Run';
  if (CurUninstallStep = usUninstall) and
    RegQueryStringValue(HKCU, Key, 'Procs', Command) and
    (CompareText(Command, '"' + ExpandConstant('{app}\procs.exe') + '"') = 0) then
    RegDeleteValue(HKCU, Key, 'Procs');
end;
