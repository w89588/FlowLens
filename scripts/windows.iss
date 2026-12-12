#ifndef ProcsVersion
  #error Run scripts/build.ps1 to pass the version and service digest.
#endif

[Setup]
AppId={{DA77BFBB-F9F6-4904-8890-699D97D989BE}
AppName=Procs
AppVersion={#ProcsVersion}
VersionInfoVersion={#ProcsVersion}.{#ProcsBuild}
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
OutputBaseFilename=Procs-{#ProcsVersion}-windows-x64-setup
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "tunservice"; Description: "Install the Procs TUN system service for the installing account (optional, default folder only)"; Flags: unchecked

[Files]
Source: "..\dist\Procs-{#ProcsVersion}-windows-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\build\procs-service.exe"; DestDir: "{app}"; Tasks: tunservice; Flags: ignoreversion

[Registry]
Root: HKLM64; Subkey: "Software\Procs"; ValueType: string; ValueName: "TunServiceSHA256"; ValueData: "{#ServiceDigest}"; Tasks: tunservice; Flags: uninsdeletevalue

[Icons]
Name: "{group}\Procs"; Filename: "{app}\procs.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\Procs"; Filename: "{app}\procs.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Code]
function IsServiceDirectory: Boolean;
begin
  Result := CompareText(ExpandConstant('{app}'), ExpandConstant('{commonpf64}\Procs')) = 0;
end;

function ServiceRegistered: Boolean;
begin
  Result := RegKeyExists(HKLM64, 'SYSTEM\CurrentControlSet\Services\ProcsTun');
end;

function ManageService(const Action, Digest: String): Boolean;
var
  Exe: String;
  Code: Integer;
begin
  Result := False;
  Exe := ExpandConstant('{app}\procs-service.exe');
  if not IsServiceDirectory or not FileExists(Exe) then exit;
  if CompareText(GetSHA256OfFile(Exe), Digest) <> 0 then exit;
  if Exec(Exe, Action, ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, Code) then
    Result := Code = 0;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Digest, Action: String;
begin
  Result := '';
  if not IsServiceDirectory then begin
    if WizardIsTaskSelected('tunservice') or ServiceRegistered then
      Result := 'Please use the default Procs installation folder or uninstall the previous TUN service first.';
    exit;
  end;
  if not ServiceRegistered then exit;
  if not RegQueryStringValue(HKLM64, 'Software\Procs', 'TunServiceSHA256', Digest) then
    Digest := '{#ServiceDigest}';
  if WizardIsTaskSelected('tunservice') then Action := 'stop' else Action := 'uninstall';
  if not ManageService(Action, Digest) then begin
    Result := 'Cannot safely stop the previous Procs TUN service. Close Procs and repair the previous installation first.';
    exit;
  end;
  if Action = 'uninstall' then begin
    RegDeleteValue(HKLM64, 'Software\Procs', 'TunServiceSHA256');
    DeleteFile(ExpandConstant('{app}\procs-service.exe'));
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and WizardIsTaskSelected('tunservice') then begin
    if not ManageService('install', '{#ServiceDigest}') then
      MsgBox('The optional TUN service could not start. Procs can still run without the service.', mbError, MB_OK);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Key, Command: String;
begin
  if CurUninstallStep <> usUninstall then exit;
  if IsServiceDirectory and ServiceRegistered then begin
    if not ManageService('uninstall', '{#ServiceDigest}') then
      RaiseException('Could not safely remove the Procs TUN service. Close Procs and repair the installation first.');
  end;
  Key := 'Software\Microsoft\Windows\CurrentVersion\Run';
  if RegQueryStringValue(HKCU, Key, 'Procs', Command) and
    (CompareText(Command, '"' + ExpandConstant('{app}\procs.exe') + '"') = 0) then
    RegDeleteValue(HKCU, Key, 'Procs');
end;
