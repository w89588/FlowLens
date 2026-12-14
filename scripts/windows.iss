#ifndef FlowLensVersion
  #error Run scripts/build.ps1 to pass the version and binary digests.
#endif

[Setup]
AppId={{DA77BFBB-F9F6-4904-8890-699D97D989BE}
AppName=FlowLens（流镜）
AppVersion={#FlowLensVersion}
VersionInfoVersion={#FlowLensVersion}.{#FlowLensBuild}
AppPublisher=FlowLens
DefaultDirName={autopf}\FlowLens
DefaultGroupName=FlowLens
UsePreviousGroup=no
DisableDirPage=no
AllowUNCPath=no
UsePreviousTasks=no
UninstallFilesDir={commonpf64}\FlowLens Runtime
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
SetupIconFile=..\client\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\FlowLens.exe
OutputDir=..\dist
OutputBaseFilename=FlowLens-{#FlowLensVersion}-windows-x64-setup
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "chinesesimp"; MessagesFile: "languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked; Check: not ExistingDesktopIcon
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Check: ExistingDesktopIcon
Name: "tunservice"; Description: "安装或保留 TUN 系统服务（可稍后在设置中管理）"; GroupDescription: "虚拟网卡服务"; Flags: unchecked; Check: not ServiceRegistered
Name: "tunservice"; Description: "安装或保留 TUN 系统服务（可稍后在设置中管理）"; GroupDescription: "虚拟网卡服务"; Check: ServiceRegistered

[Files]
Source: "..\build\flowlens-service.exe"; DestDir: "{tmp}"; DestName: "flowlens-check.exe"; Flags: dontcopy
Source: "..\dist\FlowLens-{#FlowLensVersion}-windows-x64\*"; Excludes: "\flowlens-core.exe,\flowlens-tun.exe,\procs.exe"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\dist\FlowLens-{#FlowLensVersion}-windows-x64\flowlens-core.exe"; DestDir: "{commonpf64}\FlowLens Runtime"; DestName: "flowlens-core.install"; Flags: ignoreversion deleteafterinstall
Source: "..\build\flowlens-service.exe"; DestDir: "{commonpf64}\FlowLens Runtime"; DestName: "flowlens-maintenance.exe"; Flags: ignoreversion

[Registry]
Root: HKLM64; Subkey: "Software\FlowLens"; ValueType: string; ValueName: "PendingInstallDir"; ValueData: "{app}"; Flags: uninsdeletevalue uninsdeletekeyifempty
Root: HKLM64; Subkey: "Software\FlowLens"; ValueType: string; ValueName: "PendingTunServiceSHA256"; ValueData: "{#ServiceDigest}"; Flags: uninsdeletevalue
Root: HKLM64; Subkey: "Software\FlowLens"; ValueType: string; ValueName: "PendingCoreSHA256"; ValueData: "{#CoreDigest}"; Flags: uninsdeletevalue; AfterInstall: CommitRuntime

[UninstallDelete]
Type: files; Name: "{commonpf64}\FlowLens Runtime\flowlens-core.exe"
Type: files; Name: "{commonpf64}\FlowLens Runtime\flowlens-service.exe"
Type: dirifempty; Name: "{commonpf64}\FlowLens Runtime"

[Icons]
Name: "{group}\FlowLens"; Filename: "{app}\FlowLens.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\FlowLens"; Filename: "{app}\FlowLens.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Code]
const
  ServiceKey = 'SYSTEM\CurrentControlSet\Services\FlowLensTun';
  LegacyServiceKey = 'SYSTEM\CurrentControlSet\Services\ProcsTun';
  InstallKey = 'Software\FlowLens';
  LegacyInstallKey = 'Software\Procs';
  StartupKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
var
  PreviousDir: String;
  RuntimeReady: Boolean;
  RuntimeCode: Integer;

function RuntimeDir: String;
begin
  Result := ExpandConstant('{commonpf64}\FlowLens Runtime');
end;

function LegacyDir: String;
begin
  Result := ExpandConstant('{commonpf64}\Procs');
end;

function HasPreviousService: Boolean;
begin
  Result := RegKeyExists(HKLM64, LegacyServiceKey);
end;

function ServiceRegistered: Boolean;
begin
  Result := RegKeyExists(HKLM64, ServiceKey) or HasPreviousService;
end;

// Keep the upgrade AppId. Never remove a link with a different target.
function MatchesLink(const Link, Target: String): Boolean;
var
  Shell, Shortcut: Variant;
begin
  Result := False;
  if not FileExists(Link) then exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(Link);
    Result := (CompareText(Shortcut.TargetPath, Target) = 0) and (Shortcut.Arguments = '');
  except
    Log('Could not verify an existing shortcut. Leaving it unchanged.');
  end;
end;

function ExistingDesktopIcon: Boolean;
begin
  Result := MatchesLink(ExpandConstant('{autodesktop}\Procs.lnk'), PreviousDir + '\procs.exe') or
            MatchesLink(ExpandConstant('{autodesktop}\FlowLens.lnk'), PreviousDir + '\FlowLens.exe');
end;

procedure RetireLegacyIcons;
var
  Link: String;
begin
  Link := ExpandConstant('{autoprograms}\Procs\Procs.lnk');
  if MatchesLink(Link, PreviousDir + '\procs.exe') and
     FileExists(ExpandConstant('{group}\FlowLens.lnk')) then begin
    if DeleteFile(Link) then RemoveDir(ExpandConstant('{autoprograms}\Procs'));
  end;
  Link := ExpandConstant('{autodesktop}\Procs.lnk');
  if MatchesLink(Link, PreviousDir + '\procs.exe') and
     (not WizardIsTaskSelected('desktopicon') or FileExists(ExpandConstant('{autodesktop}\FlowLens.lnk'))) then
    DeleteFile(Link);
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
  if not RegQueryStringValue(HKLM64, InstallKey, 'InstallDir', PreviousDir) and
     not RegQueryStringValue(HKLM64, LegacyInstallKey, 'InstallDir', PreviousDir) then
    PreviousDir := LegacyDir;
  Hint := TNewStaticText.Create(WizardForm);
  Hint.Parent := WizardForm.SelectDirPage;
  Hint.Left := WizardForm.DirEdit.Left;
  Hint.Top := WizardForm.DirEdit.Top + WizardForm.DirEdit.Height + ScaleY(14);
  Hint.Width := WizardForm.SelectDirBrowseLabel.Width;
  Hint.AutoSize := False;
  Hint.WordWrap := True;
  Hint.Caption := '可自选主程序目录。内核和 TUN 服务文件将单独安装到受保护的目录：' + #13#10 + RuntimeDir + #13#10 + 'TUN 服务可在下一步选装，也可稍后在 FlowLens 设置中管理。';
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
  if Exec(Exe, Action, ExtractFileDir(Exe), SW_HIDE, ewWaitUntilTerminated, Code) then begin
    RuntimeCode := Code;
    Result := Code = 0;
  end;
end;

function RegisteredAt(const Key, Dir, Binary: String): Boolean;
var
  Cmd, Prefix: String;
begin
  Result := False;
  if not RegQueryStringValue(HKLM64, Key, 'ImagePath', Cmd) then exit;
  Prefix := Dir + '\' + Binary;
  if Pos(' ', Prefix) > 0 then Prefix := '"' + Prefix + '"';
  Prefix := Prefix + ' serve ';
  Result := (Length(Cmd) > Length(Prefix)) and (CompareText(Copy(Cmd, 1, Length(Prefix)), Prefix) = 0);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  CheckExe, Digest: String;
begin
  Result := '主程序不能与受保护的运行目录重叠，请重新选择安装目录。';
  if InvalidTarget(ExpandConstant('{app}')) then exit;
  CheckExe := ExpandConstant('{tmp}\flowlens-check.exe');
  if not FileExists(CheckExe) then ExtractTemporaryFile('flowlens-check.exe');
  Result := '无法验证运行目录的权限。请检查 ' + RuntimeDir + ' 是否为受保护的本地目录。';
  if not RunVerified(CheckExe, 'check-runtime', '{#ServiceDigest}') then exit;
  Result := '';
  if not ServiceRegistered then exit;
  Result := '无法确认已有 FlowLensTun 服务的来源。为避免误操作，已保留原服务，请先检查旧版安装。';
  if HasPreviousService then begin
    if not RegQueryStringValue(HKLM64, LegacyInstallKey, 'TunServiceSHA256', Digest) or (Length(Digest) <> 64) then exit;
    if not RegisteredAt(LegacyServiceKey, ExpandConstant('{commonpf64}\Procs Runtime'), 'procs-service.exe') and
       not RegisteredAt(LegacyServiceKey, LegacyDir, 'procs-service.exe') then exit;
  end else begin
    if not RegQueryStringValue(HKLM64, InstallKey, 'TunServiceSHA256', Digest) or (Length(Digest) <> 64) then exit;
    if not RegisteredAt(ServiceKey, RuntimeDir, 'flowlens-service.exe') then exit;
  end;
  // Read-only preflight. The prior program may be missing or corrupt.
  Result := '';
end;

procedure CommitRuntime;
var
  Action, Payload: String;
begin
  if RuntimeReady then exit;
  // Stage everything before the service is touched. Only the verified helper
  // in the fixed directory can perform or roll back the transition.
  if WizardIsTaskSelected('tunservice') then Action := 'deploy-on'
  else Action := 'deploy-off';
  Payload := RuntimeDir + '\flowlens-core.install';
  try
    if FileExists(Payload) and (CompareText(GetSHA256OfFile(Payload), '{#CoreDigest}') = 0) then
      RuntimeReady := RunVerified(RuntimeDir + '\flowlens-maintenance.exe', Action, '{#ServiceDigest}');
  finally
    RegDeleteValue(HKLM64, InstallKey, 'PendingInstallDir');
    RegDeleteValue(HKLM64, InstallKey, 'PendingTunServiceSHA256');
    RegDeleteValue(HKLM64, InstallKey, 'PendingCoreSHA256');
  end;
  if not RuntimeReady then begin
    if RuntimeCode = 7 then
      RaiseException('升级失败，未能完全恢复原服务。请先检查 Windows 服务状态并重新运行安装程序。');
    RaiseException('未能更新受保护的运行文件或 TUN 服务。请关闭 FlowLens，检查安装权限和服务状态后重试。');
  end;
end;

// Inno can reach the finish page after a callback exception. Never report
// success for a failed deployment, including unattended installations.
procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and not RuntimeReady then begin
    WizardForm.FinishedHeadingLabel.Caption := 'FlowLens 安装未完成';
    WizardForm.FinishedLabel.Caption := '部分主程序文件可能已复制。请关闭 FlowLens，检查运行目录和 TUN 服务状态，然后重新运行安装程序。';
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  if RuntimeReady then Result := 0 else Result := 8;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Command, Target: String;
  Previous: Boolean;
begin
  if CurStep <> ssPostInstall then exit;
  if not RuntimeReady then exit;
  RetireLegacyIcons;
  Target := '"' + ExpandConstant('{app}\FlowLens.exe') + '"';
  Previous := not RegQueryStringValue(HKCU, StartupKey, 'FlowLens', Command);
  if Previous and not RegQueryStringValue(HKCU, StartupKey, 'Procs', Command) then exit;
  if (CompareText(Command, '"' + PreviousDir + '\procs.exe"') <> 0) and
     (CompareText(Command, '"' + PreviousDir + '\FlowLens.exe"') <> 0) then exit;
  if Previous or (CompareText(Command, Target) <> 0) then begin
    if not RegWriteStringValue(HKCU, StartupKey, 'FlowLens', Target) then
      Log('Unable to update the sign-in command. Re-enable it in FlowLens settings.')
    else if Previous then
      RegDeleteValue(HKCU, StartupKey, 'Procs');
  end;
end;

procedure StopUninstall(const Reason: String);
begin
  SuppressibleMsgBox(Reason, mbError, MB_OK, IDOK);
  Abort;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Command: String;
begin
  if CurUninstallStep <> usUninstall then exit;
  if not RegQueryStringValue(HKLM64, InstallKey, 'InstallDir', Command) or
     (CompareText(Command, ExpandConstant('{app}')) <> 0) then
    StopUninstall('当前安装位置与记录不符，已停止卸载。');
  if ServiceRegistered and not RegisteredAt(ServiceKey, RuntimeDir, 'flowlens-service.exe') then
    StopUninstall('检测到同名的其他服务，已停止卸载。');
  if not RunVerified(RuntimeDir + '\flowlens-maintenance.exe', 'remove-service', '{#ServiceDigest}') then
    StopUninstall('无法安全卸载 FlowLens TUN 服务。请退出 FlowLens，修复安装后再试。');
  RegDeleteValue(HKLM64, InstallKey, 'InstallDir');
  RegDeleteValue(HKLM64, InstallKey, 'TunServiceSHA256');
  RegDeleteValue(HKLM64, InstallKey, 'CoreSHA256');
  if RegQueryStringValue(HKCU, StartupKey, 'FlowLens', Command) and
    (CompareText(Command, '"' + ExpandConstant('{app}\FlowLens.exe') + '"') = 0) then
    RegDeleteValue(HKCU, StartupKey, 'FlowLens');
end;
