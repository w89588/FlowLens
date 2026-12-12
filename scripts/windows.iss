#ifndef ProcsVersion
  #error Run scripts/build.ps1 to pass the version and binary digests.
#endif

[Setup]
AppId={{DA77BFBB-F9F6-4904-8890-699D97D989BE}
AppName=Procs
AppVersion={#ProcsVersion}
VersionInfoVersion={#ProcsVersion}.{#ProcsBuild}
AppPublisher=Procs
DefaultDirName={autopf}\Procs
DefaultGroupName=Procs
DisableDirPage=no
AllowUNCPath=no
UsePreviousTasks=no
UninstallFilesDir={commonpf64}\Procs Runtime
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

[Languages]
Name: "chinesesimp"; MessagesFile: "languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "tunservice"; Description: "安装或保留 TUN 系统服务（可稍后在设置中管理）"; GroupDescription: "虚拟网卡服务"; Flags: unchecked; Check: not ServiceRegistered
Name: "tunservice"; Description: "安装或保留 TUN 系统服务（可稍后在设置中管理）"; GroupDescription: "虚拟网卡服务"; Check: ServiceRegistered

[Files]
Source: "..\build\procs-service.exe"; DestDir: "{tmp}"; DestName: "procs-check.exe"; Flags: dontcopy
Source: "..\dist\Procs-{#ProcsVersion}-windows-x64\*"; Excludes: "\procs-core.exe"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\dist\Procs-{#ProcsVersion}-windows-x64\procs-core.exe"; DestDir: "{commonpf64}\Procs Runtime"; Flags: ignoreversion
Source: "..\build\procs-service.exe"; DestDir: "{commonpf64}\Procs Runtime"; Flags: ignoreversion

[Registry]
Root: HKLM64; Subkey: "Software\Procs"; ValueType: string; ValueName: "InstallDir"; ValueData: "{app}"; Flags: uninsdeletevalue uninsdeletekeyifempty
Root: HKLM64; Subkey: "Software\Procs"; ValueType: string; ValueName: "TunServiceSHA256"; ValueData: "{#ServiceDigest}"; Flags: uninsdeletevalue
Root: HKLM64; Subkey: "Software\Procs"; ValueType: string; ValueName: "CoreSHA256"; ValueData: "{#CoreDigest}"; Flags: uninsdeletevalue

[Icons]
Name: "{group}\Procs"; Filename: "{app}\procs.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\Procs"; Filename: "{app}\procs.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Code]
const
  ServiceKey = 'SYSTEM\CurrentControlSet\Services\ProcsTun';
  InstallKey = 'Software\Procs';
  StartupKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
var
  PreviousDir: String;

function RuntimeDir: String;
begin
  Result := ExpandConstant('{commonpf64}\Procs Runtime');
end;

function LegacyDir: String;
begin
  Result := ExpandConstant('{commonpf64}\Procs');
end;

function ServiceRegistered: Boolean;
begin
  Result := RegKeyExists(HKLM64, ServiceKey);
end;

function UnderDirectory(const Path, Parent: String): Boolean;
var
  Prefix: String;
begin
  Prefix := AddBackslash(Parent);
  Result := CompareText(Copy(AddBackslash(Path), 1, Length(Prefix)), Prefix) = 0;
end;

function InvalidTarget(const Path: String): Boolean;
var
  Dir: String;
begin
  Dir := RemoveBackslashUnlessRoot(ExpandFileName(Path));
  Result := UnderDirectory(Dir, RuntimeDir) or UnderDirectory(RuntimeDir, Dir);
  if not Result and DirExists(RuntimeDir) then
    Result := UnderDirectory(Dir, GetShortName(RuntimeDir));
end;

procedure InitializeWizard;
var
  Hint: TNewStaticText;
begin
  if not RegQueryStringValue(HKLM64, InstallKey, 'InstallDir', PreviousDir) then
    PreviousDir := LegacyDir;
  Hint := TNewStaticText.Create(WizardForm);
  Hint.Parent := WizardForm.SelectDirPage;
  Hint.Left := WizardForm.DirEdit.Left;
  Hint.Top := WizardForm.DirEdit.Top + WizardForm.DirEdit.Height + ScaleY(14);
  Hint.Width := WizardForm.SelectDirBrowseLabel.Width;
  Hint.AutoSize := False;
  Hint.WordWrap := True;
  Hint.Caption := '可自选主程序目录。内核和 TUN 服务文件将单独安装到受保护的目录：' + #13#10 + RuntimeDir + #13#10 + 'TUN 服务可在下一步选装，也可稍后在 Procs 设置中管理。';
  if ServiceRegistered then begin
    Hint.Caption := Hint.Caption + #13#10 + '已检测到服务。取消勾选将卸载原服务。';
  end;
  Hint.Height := WizardForm.DiskSpaceLabel.Top - Hint.Top - ScaleY(4);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID = wpSelectDir then begin
    Result := not InvalidTarget(WizardDirValue);
    if not Result then SuppressibleMsgBox('请选择独立的主程序目录，避开运行目录 ' + RuntimeDir + ' 及其上、下级目录。', mbError, MB_OK, IDOK);
  end;
end;

function RunVerified(const Exe, Action, Digest: String): Boolean;
var
  Code: Integer;
begin
  Result := False;
  if (Length(Digest) <> 64) or not FileExists(Exe) then exit;
  if CompareText(GetSHA256OfFile(Exe), Digest) <> 0 then exit;
  if Exec(Exe, Action, ExtractFileDir(Exe), SW_HIDE, ewWaitUntilTerminated, Code) then
    Result := Code = 0;
end;

function RegisteredAt(const Dir: String): Boolean;
var
  Cmd, Prefix: String;
begin
  Result := False;
  if not RegQueryStringValue(HKLM64, ServiceKey, 'ImagePath', Cmd) then exit;
  Prefix := Dir + '\procs-service.exe';
  if Pos(' ', Prefix) > 0 then Prefix := '"' + Prefix + '"';
  Prefix := Prefix + ' serve ';
  Result := (Length(Cmd) > Length(Prefix)) and (CompareText(Copy(Cmd, 1, Length(Prefix)), Prefix) = 0);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  CheckExe, Digest, Dir, Action: String;
begin
  Result := '主程序不能与受保护的运行目录重叠，请重新选择安装目录。';
  if InvalidTarget(ExpandConstant('{app}')) then exit;
  CheckExe := ExpandConstant('{tmp}\procs-check.exe');
  if not FileExists(CheckExe) then ExtractTemporaryFile('procs-check.exe');
  Result := '无法验证运行目录的权限。请检查 ' + RuntimeDir + ' 是否为受保护的本地目录。';
  if not RunVerified(CheckExe, 'check-runtime', '{#ServiceDigest}') then exit;
  Result := '';
  if not ServiceRegistered then exit;
  Result := '无法确认已有 ProcsTun 服务的来源。为避免误操作，已保留原服务，请先检查旧版安装。';
  if not RegQueryStringValue(HKLM64, InstallKey, 'TunServiceSHA256', Digest) then exit;
  Action := 'uninstall';
  if RegisteredAt(RuntimeDir) then begin
    Dir := RuntimeDir;
    if WizardIsTaskSelected('tunservice') then Action := 'stop';
  end else if RegisteredAt(LegacyDir) then
    Dir := LegacyDir
  else exit;
  Result := '无法安全停止旧版 TUN 服务。请退出 Procs，检查旧版安装后重试。';
  if RunVerified(Dir + '\procs-service.exe', Action, Digest) then Result := '';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Command: String;
begin
  if CurStep <> ssPostInstall then exit;
  if WizardIsTaskSelected('tunservice') then begin
    if not RunVerified(RuntimeDir + '\procs-service.exe', 'install', '{#ServiceDigest}') then
      SuppressibleMsgBox('TUN 服务未能启动。主程序仍可使用，请在“设置 → TUN 系统服务”中检查并修复。', mbError, MB_OK, IDOK);
  end;
  if (CompareText(PreviousDir, ExpandConstant('{app}')) <> 0) and
     RegQueryStringValue(HKCU, StartupKey, 'Procs', Command) and
     (CompareText(Command, '"' + PreviousDir + '\procs.exe"') = 0) then
    RegWriteStringValue(HKCU, StartupKey, 'Procs', '"' + ExpandConstant('{app}\procs.exe') + '"');
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep <> usUninstall then exit;
  if ServiceRegistered then begin
    if not RegisteredAt(RuntimeDir) or
       not RunVerified(RuntimeDir + '\procs-service.exe', 'uninstall', '{#ServiceDigest}') then
      RaiseException('无法安全卸载 Procs TUN 服务。请退出 Procs，修复安装后再试。');
  end;
  if RegQueryStringValue(HKCU, StartupKey, 'Procs', Command) and
    (CompareText(Command, '"' + ExpandConstant('{app}\procs.exe') + '"') = 0) then
    RegDeleteValue(HKCU, StartupKey, 'Procs');
end;
