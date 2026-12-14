# Compile a disposable, non-elevating installer with inert text payloads.
# No release binary, service executable, registry handler or uninstaller is run.
# Use -CompileOnly on machines that cannot run an isolated standard-user check.
[CmdletBinding()]
param([string]$Inno, [switch]$CompileOnly)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$project = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$tools = Join-Path $project '.tools'
if (!$Inno) {
    $Inno = Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'
    if (!(Test-Path -LiteralPath $Inno -PathType Leaf)) {
        $Inno = Join-Path $env:USERPROFILE 'AppData\Local\Programs\Inno Setup 6\ISCC.exe'
    }
}
$Inno = (Resolve-Path -LiteralPath $Inno).Path
if ([IO.Path]::GetFileName($Inno) -ine 'ISCC.exe') { throw 'Expected the Inno Setup 6 compiler.' }
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'windows.iss'), [Text.UTF8Encoding]::new($false, $true))
$utf8 = [Text.UTF8Encoding]::new($true)
$testId = [guid]::NewGuid().ToString('N')
$work = Join-Path $tools "installer-test-$testId"

function Assert-InstallerCheck([bool]$Condition, [string]$Reason) {
    if (!$Condition) { throw "Installer test: $Reason" }
}

function Get-TestSection([string]$Name) {
    $pattern = '(?ms)^\[' + [regex]::Escape($Name) + '\][ \t]*\r?\n(.*?)(?=^\[|\z)'
    $sections = [regex]::Matches($source, $pattern)
    Assert-InstallerCheck ($sections.Count -eq 1) "Expected a single [$Name] section."
    return $sections[0].Groups[1].Value.Trim()
}

function Set-TestFragment([string]$Text, [string]$Pattern, [string]$Replacement) {
    $re = [regex]::new($Pattern)
    Assert-InstallerCheck ($re.Matches($Text).Count -eq 1) "Check the installer change at $Pattern."
    return $re.Replace($Text, [Text.RegularExpressions.MatchEvaluator]{ param($hit) $Replacement })
}

function Assert-TestDirectory([string]$Path) {
    $abs = [IO.Path]::GetFullPath($Path)
    Assert-InstallerCheck ($abs -ceq $work -or $abs.StartsWith("$work\", [StringComparison]::Ordinal)) 'Directory escaped the fixture.'
    $current = $abs
    while ($current.Length -ge $tools.Length) {
        if (Test-Path -LiteralPath $current) {
            $item = Get-Item -LiteralPath $current -Force
            Assert-InstallerCheck ($item.PSIsContainer -and !($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) 'Reparse points are not allowed.'
        }
        $current = [IO.Path]::GetDirectoryName($current)
    }
}

function Write-TestFile([string]$Path, [string]$Content) {
    $parent = [IO.Path]::GetDirectoryName($Path)
    Assert-TestDirectory $parent
    [void][IO.Directory]::CreateDirectory($parent)
    Assert-InstallerCheck (!(Test-Path -LiteralPath $Path)) "Unexpected pre-existing file $Path."
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Assert-TestFile([string]$Path, [string]$Content) {
    Assert-InstallerCheck ((Test-Path -LiteralPath $Path -PathType Leaf) -and ([IO.File]::ReadAllText($Path) -ceq $Content)) "Unexpected or missing fixture $Path."
}

function Invoke-TestCompiler([string]$Directory, [string]$Script) {
    $file = Join-Path $Directory 'fixture.iss'
    Write-TestFile $file $Script
    $output = & $Inno $file 2>&1
    $exit = $LASTEXITCODE
    Assert-InstallerCheck ($exit -eq 0 -and !($output -match '(?i)\bwarning\b|警告')) ($output -join [Environment]::NewLine)
    $binary = Join-Path $Directory 'fixture.exe'
    $image = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($binary))
    Assert-InstallerCheck ($image -match 'requestedExecutionLevel\s+level=["'']asInvoker["'']' -and $image -notmatch 'requireAdministrator|highestAvailable') 'Setup manifest must be asInvoker.'
    return $binary
}

function Invoke-IsolatedInstaller([string]$Directory, [string]$Binary, [string]$Destination, [string]$Task) {
    Assert-TestDirectory $Directory
    Assert-TestDirectory $Destination
    Assert-InstallerCheck ($Binary -ceq (Join-Path $Directory 'fixture.exe')) 'Unexpected executable.'
    $tmp = Join-Path $Directory 'tmp'
    [void][IO.Directory]::CreateDirectory($tmp)
    $params = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/SP-', '/NORESTART', '/NOICONS',
        '/NOCLOSEAPPLICATIONS', '/NORESTARTAPPLICATIONS', "/DIR=`"$Destination`"", "/LOG=`"$Directory\fixture.log`"")
    if ($Task -eq 'on') { $params += '/TASKS=tunservice' } elseif ($Task -eq 'off') { $params += '/TASKS=!tunservice' }
    $process = Start-Process -FilePath $Binary -ArgumentList $params -WorkingDirectory $Directory `
        -WindowStyle Hidden -Wait -PassThru -Environment @{ TEMP=$tmp; TMP=$tmp; APPDATA=$tmp; LOCALAPPDATA=$tmp }
    return $process.ExitCode
}


# Use a closed list of input sections. Drop the production [Setup], [Registry],
# [Icons], and uninstall actions. Exercise only mocked service/registry calls.
$setup = Get-TestSection 'Setup'
$icons = Get-TestSection 'Icons'
Assert-InstallerCheck ($setup.Contains('AppId={{DA77BFBB-F9F6-4904-8890-699D97D989BE}') -and
    $setup.Contains('DefaultDirName={autopf}\FlowLens') -and
    $setup.Contains('OutputBaseFilename=FlowLens-{#FlowLensVersion}-windows-x64-setup') -and
    $setup.Contains('UninstallDisplayIcon={app}\FlowLens.exe') -and
    $icons.Contains('Name: "{group}\FlowLens"; Filename: "{app}\FlowLens.exe"') -and
    $icons.Contains('Name: "{autodesktop}\FlowLens"; Filename: "{app}\FlowLens.exe"')) 'Desktop rename changed the upgrade identity or shortcut targets.'
$tasks = Get-TestSection 'Tasks'
$files = Get-TestSection 'Files'
$code = Get-TestSection 'Code'
$languages = Get-TestSection 'Languages'
Assert-InstallerCheck ($setup -match '(?m)^PrivilegesRequired=admin\r?$' -and $setup -match '(?m)^DisableDirPage=no\r?$') 'Unexpected installer privilege or directory options.'
Assert-InstallerCheck ($setup -match '(?m)^UsePreviousTasks=no\r?$') 'Previous tasks must not override explicit TUN selection.'
Assert-InstallerCheck ($languages -ceq 'Name: "chinesesimp"; MessagesFile: "languages\ChineseSimplified.isl"') 'Expected the packaged Simplified Chinese language.'
$languageFile = Join-Path $PSScriptRoot 'languages\ChineseSimplified.isl'
$tunTask = @($tasks -split '\r?\n' | Where-Object { $_ -match '^Name: "tunservice";' })
$taskPattern = '^Name: "tunservice"; Description: "[^"]+"; GroupDescription: "[^"]+"; '
Assert-InstallerCheck ($tunTask.Count -eq 2 -and
    $tunTask[0] -match ($taskPattern + 'Flags: unchecked; Check: not ServiceRegistered$') -and
    $tunTask[1] -match ($taskPattern + 'Check: ServiceRegistered$')) 'New TUN installs must be opt-in and upgrades must preserve an existing service.'

# Only these four file rules using inert inputs may be embedded, in the original order.
$files = $files.Replace('..\build\flowlens-service.exe', 'fake\flowlens-service.exe')
$files = $files.Replace('..\dist\FlowLens-{#FlowLensVersion}-windows-x64\', 'fake\app\')
$expectedFiles = @'
Source: "fake\flowlens-service.exe"; DestDir: "{tmp}"; DestName: "flowlens-check.exe"; Flags: dontcopy
Source: "fake\app\*"; Excludes: "\flowlens-core.exe,\flowlens-tun.exe,\procs.exe"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "fake\app\flowlens-core.exe"; DestDir: "{commonpf64}\FlowLens Runtime"; DestName: "flowlens-core.install"; Flags: ignoreversion deleteafterinstall
Source: "fake\flowlens-service.exe"; DestDir: "{commonpf64}\FlowLens Runtime"; DestName: "flowlens-maintenance.exe"; Flags: ignoreversion
'@
Assert-InstallerCheck (($files -replace '\r','') -ceq ($expectedFiles -replace '\r','')) 'Review changed [Files] layout before testing.'
$reg = Get-TestSection 'Registry'
Assert-InstallerCheck ($reg.EndsWith('AfterInstall: CommitRuntime') -and ($reg -split '\r?\n').Count -eq 3) 'The final registry entry must commit the staged payloads.'
# In the inert fixture no real [Registry] section exists. Run the same commit
# callback after staging the last mock payload instead.
$files = $files.TrimEnd() + '; AfterInstall: CommitRuntime'
$uninstallAt = $code.IndexOf('procedure StopUninstall(')
Assert-InstallerCheck ($uninstallAt -gt 0) 'Missing uninstall logic.'
$mockUninstall = $code.Substring($uninstallAt).Replace('procedure CurUninstallStepChanged(', 'procedure FixtureUninstall(')
$code = $code.Substring(0,$uninstallAt).Replace('procedure CurStepChanged(', "$mockUninstall`r`nprocedure CurStepChanged(")
$code = $code.Replace('if CurStep <> ssPostInstall then exit;', 'if (CurStep = ssDone) and FixtureRemove then FixtureUninstall(usUninstall); if CurStep <> ssPostInstall then exit;')
$code = $code.Replace('RegDeleteValue(HKLM64, ', 'FixtureDelete(').Replace('RegDeleteValue(HKCU, ', 'FixtureDelete(')
# The isolated fixture must never read or modify real taskbar/desktop links.
$code = Set-TestFragment $code '(?ms)^function MatchesLink\(.*?^function UnderDirectory\(' 'function UnderDirectory('
$code = Set-TestFragment $code '(?m)^  RetireLegacyIcons;' ''
$code = Set-TestFragment $code '(?ms)\Aconst\s+ServiceKey\s*=.*?^var\s+PreviousDir: String;' @'
const
  ServiceKey = 'fake-service';
  LegacyServiceKey = 'old-service';
  InstallKey = 'fake-install';
  LegacyInstallKey = 'old-install';
  StartupKey = 'fake-startup';
var
  PreviousDir: String;
'@
$code = Set-TestFragment $code '(?ms)^var\s+Code: Integer;\s+begin\s+Result := False;\s+if \(Length\(Digest\)' "begin`r`n  Result := False;`r`n  if (Length(Digest)"
$code = Set-TestFragment $code '(?ms)if Exec\(Exe, Action, ExtractFileDir\(Exe\), SW_HIDE, ewWaitUntilTerminated, Code\) then begin\s+RuntimeCode := Code;\s+Result := Code = 0;\s+end;' "Result := FixtureExecute(Action); if not Result then RuntimeCode := 7;"
$code = Set-TestFragment $code 'RegKeyExists\(HKLM64, ServiceKey\)' '(FixtureHasService and not FixtureLegacy)'
$code = Set-TestFragment $code 'RegKeyExists\(HKLM64, LegacyServiceKey\)' 'FixtureLegacy'
$code = $code.Replace('RegQueryStringValue(HKLM64, ', 'FixtureRead(').Replace('RegQueryStringValue(HKCU, ', 'FixtureRead(')
$code = $code.Replace('RegWriteStringValue(HKCU, ', 'FixtureWrite(')
$code = Set-TestFragment $code '(?m)^function RuntimeDir: String;' "@@STUBS@@`r`nfunction RuntimeDir: String;"
$code = Set-TestFragment $code '(?m)^  if InvalidTarget\(ExpandConstant\(''\{app\}''\)\) then exit;' @'
  if IsAdminInstallMode or (CompareText(ExpandConstant('{app}'), '@@APP@@') <> 0) then begin
    Result := 'Fixture destination or installation mode changed';
    exit;
  end;
  if InvalidTarget(ExpandConstant('{app}')) then begin
    Log('FLOWLENS_FIXTURE:blocked');
    exit;
  end;
'@
$code = Set-TestFragment $code 'Result := not InvalidTarget\(WizardDirValue\);' @'
Result := not InvalidTarget(WizardDirValue);
    if not Result then Log('FLOWLENS_FIXTURE:blocked');
'@

# The fake registry never reads from Windows. The hash check and ordering inside
# RunVerified are intact, only the former Exec call becomes a log entry.
function New-TestInstaller([string]$Directory, [string]$Destination, [string]$Existing) {
    $protected = Join-Path $Directory 'protected'
    $runtime = Join-Path $protected 'FlowLens Runtime'
    $legacy = Join-Path $protected 'Procs'
    $app = Join-Path $Directory 'fake\app'
    $helper = Join-Path $Directory 'fake\flowlens-service.exe'
    Write-TestFile $helper 'mock-service'
    Write-TestFile "$app\FlowLens.exe" 'mock-app'
    Write-TestFile "$app\procs.exe" 'stale-runner'
    Write-TestFile "$app\flowlens-core.exe" 'mock-core'
    Write-TestFile "$app\flowlens-tun.exe" 'portable-only'
    Write-TestFile "$app\data\sample.txt" 'mock-data'
    $digest = (Get-FileHash -LiteralPath $helper -Algorithm SHA256).Hash
    $coreDigest = (Get-FileHash -LiteralPath "$app\flowlens-core.exe" -Algorithm SHA256).Hash
    $oldDigest = $digest
    $mockActionResult = if ($Existing -eq 'deployment-fail') { "Action <> 'deploy-on'" } else { 'True' }
    $remove = $Existing -eq 'remove'
    if ($Directory -ceq (Join-Path $work 'first-default')) {
        # Compile the complete production Pascal including [Registry] and the
        # uninstall handler. Use inert files and /O- so no administrator binary
        # is emitted or executed.
        $production = $source.Replace('..\build\flowlens-service.exe', 'fake\flowlens-service.exe').Replace('..\dist\FlowLens-{#FlowLensVersion}-windows-x64\', 'fake\app\')
        $production = $production.Replace('languages\ChineseSimplified.isl', $languageFile).Replace('..\client\windows\runner\resources\app_icon.ico', "$project\client\windows\runner\resources\app_icon.ico")
        $production = $production.Replace('OutputDir=..\dist', 'OutputDir=.')
        $productionFile = Join-Path $Directory 'validate.iss'
        Write-TestFile $productionFile $production
        $check = & $Inno /O- '/DFlowLensVersion=1.2.3' '/DFlowLensBuild=4' "/DServiceDigest=$digest" "/DCoreDigest=$coreDigest" $productionFile 2>&1
        Assert-InstallerCheck ($LASTEXITCODE -eq 0 -and !($check -match '(?i)\bwarning\b|警告')) ($check -join [Environment]::NewLine)
        Assert-InstallerCheck (@(Get-ChildItem -LiteralPath $Directory -Filter '*.exe' -File).Count -eq 0) 'The syntax check must not emit a setup program.'
        Write-Host '[compiled] Full installer and uninstaller (output disabled)'
    }
    $hasService = $Existing -ne 'none'
    $isLegacy = $Existing -in 'legacy','previous'
    $binaryName = if ($isLegacy) { 'procs-service.exe' } else { 'flowlens-service.exe' }
    $registered = switch ($Existing) {
        'legacy' { $legacy }
        'previous' { Join-Path $protected 'Procs Runtime' }
        'other'  { Join-Path $Directory 'not-flowlens' }
        default  { $runtime }
    }
    if ($hasService -and $Existing -ne 'missing') {
        $value = if ($Existing -in 'bad-hash','damaged') { 'untrusted' } else { 'mock-previous-service' }
        Write-TestFile "$registered\$binaryName" $value
        if ($Existing -notin 'bad-hash','damaged') {
            $oldDigest = (Get-FileHash -LiteralPath "$registered\$binaryName" -Algorithm SHA256).Hash
        }
    }
    if ($Existing -eq 'bad-hash') { $oldDigest = 'invalid' }
    $image = "$registered\$binaryName"
    if ($image.Contains(' ')) { $image = '"' + $image + '"' }
    $priorDir = if ($Existing -in 'remove','same-dir') { $Destination } else { $legacy }
    $priorCommand = switch ($Existing) {
        'remove' { '"'+$Destination+'\FlowLens.exe"' }
        'previous' { '"'+$priorDir+'\FlowLens.exe"' }
        'moved' { '"'+$priorDir+'\FlowLens.exe"' }
        'unrelated' { '"'+$priorDir+'\procs.exe" --capture' }
        default { '"'+$priorDir+'\procs.exe"' }
    }
    $mocks = @"
function InitializeSetup: Boolean;
begin
  Result := not IsAdminInstallMode and WizardSilent;
end;

function FixtureLegacy: Boolean;
begin
  Result := $isLegacy;
end;

function FixtureHasService: Boolean;
begin
  Result := $hasService;
end;

function FixtureRemove: Boolean;
begin
  Result := $remove;
end;

function FixtureExecute(const Action: String): Boolean;
begin
  Log('FLOWLENS_FIXTURE:' + Action);
  Result := $mockActionResult;
end;

procedure FixtureDelete(const Key, Name: String);
begin
  if (Key = InstallKey) and (Name = 'InstallDir') then Log('FLOWLENS_FIXTURE:forget');
  if (Key = StartupKey) and (Name = 'FlowLens') then Log('FLOWLENS_FIXTURE:unset');
  if (Key = StartupKey) and (Name = 'Procs') then Log('FLOWLENS_FIXTURE:retired');
end;

function FixtureRead(const Key, Name: String; var Value: String): Boolean;
begin
  Result := False;
  if not FixtureHasService then Exit;
  if ((Key = ServiceKey) or (FixtureLegacy and (Key = LegacyServiceKey))) and (Name = 'ImagePath') then
    Value := '$image serve S-1-5-21-123'
  else if (((Key = InstallKey) and not FixtureLegacy) or ((Key = LegacyInstallKey) and FixtureLegacy)) and (Name = 'InstallDir') then
    Value := '$priorDir'
  else if (((Key = InstallKey) and not FixtureLegacy) or ((Key = LegacyInstallKey) and FixtureLegacy)) and (Name = 'TunServiceSHA256') then
    Value := '$oldDigest'
  else if (Key = StartupKey) and (((Name = 'FlowLens') and not FixtureLegacy) or ((Name = 'Procs') and FixtureLegacy)) then
    Value := '$priorCommand'
  else Exit;
  Result := True;
end;

function FixtureWrite(const Key, Name, Value: String): Boolean;
begin
  Result := (Key = StartupKey) and (Name = 'FlowLens') and (Value = '"$Destination\FlowLens.exe"');
  if Result then Log('FLOWLENS_FIXTURE:startup') else Log('FLOWLENS_FIXTURE:unexpected');
end;
"@
    $testCode = $code.Replace('@@STUBS@@', $mocks).Replace('@@APP@@', $Destination)
    $testCode = $testCode.Replace('{commonpf64}', $protected).Replace('{#ServiceDigest}', $digest).Replace('{#CoreDigest}', $coreDigest)
    $testFiles = $files.Replace('{commonpf64}', $protected)
    $script = @"
[Setup]
AppId=FlowLensFixture$testId
AppName=FlowLens Fixture
AppVersion=1.0
PrivilegesRequired=lowest
DefaultDirName=$Destination
DisableDirPage=no
DisableProgramGroupPage=yes
DirExistsWarning=no
AppendDefaultDirName=no
UsePreviousAppDir=no
UsePreviousGroup=no
UsePreviousLanguage=no
UsePreviousTasks=no
UsePreviousSetupType=no
UsePreviousUserInfo=no
CreateUninstallRegKey=no
Uninstallable=no
CloseApplications=no
RestartApplications=no
ChangesAssociations=no
ChangesEnvironment=no
RestartIfNeededByRun=no
WizardStyle=modern
Compression=none
OutputDir=$Directory
OutputBaseFilename=fixture

[Languages]
Name: "chinesesimp"; MessagesFile: "$languageFile"

[Tasks]
$($tunTask[0])
$($tunTask[1])

[Files]
$testFiles

[Code]
$testCode
"@
    Assert-InstallerCheck ($script -notmatch '(?im)^\s*#|@@|\{#|\b(?:HKCU|HKLM\w*|HKEY\w*|Reg(?:Query|Key|Delete|Write|Get|Value)\w*|ShellExec\w*|Exec\w*|CreateProcess\w*|external|MsgBox|DeleteFile|RenameFile|FileCopy|DelTree|SaveStringTo\w+|ForceDirectories|LoadDLL|CreateOleObject)\b') 'Unsafe or incompletely replaced installer code.'
    $sections = [regex]::Matches($script,'(?m)^\[(\w+)\]') | ForEach-Object { $_.Groups[1].Value }
    Assert-InstallerCheck (($sections -join '/') -ceq 'Setup/Languages/Tasks/Files/Code') 'Unexpected fixture section.'
    foreach ($constant in [regex]::Matches($script, '\{[^}]*\}')) {
        Assert-InstallerCheck ($constant.Value -in '{tmp}', '{app}') "Unexpected constant $($constant.Value)."
    }
    # Explicitly allow only the Pascal calls reviewed for the fixture.
    $allowed = 'CurPageChanged|StopUninstall|FixtureRemove|FixtureExecute|FixtureDelete|FixtureUninstall|RaiseException|Log|FixtureRead|FixtureWrite|ExpandConstant|AddBackslash|CompareText|Copy|Length|RemoveBackslashUnlessRoot|ExpandFileName|UnderDirectory|DirExists|GetShortName|InvalidTarget|Create|ScaleY|WizardSelectTasks|NextButtonClick|SuppressibleMsgBox|RunVerified|FileExists|GetSHA256OfFile|RegisteredAt|Pos|PrepareToInstall|ExtractTemporaryFile|WizardIsTaskSelected|CurStepChanged|if|or|and|not'
    $plain = $testCode -replace "'(?:''|[^'])*'", "''"
    foreach ($call in [regex]::Matches($plain, '\b(\w+)\s*\(')) {
        Assert-InstallerCheck ($call.Groups[1].Value -match "^($allowed)$") "Unexpected call $($call.Groups[1].Value)."
    }
    return Invoke-TestCompiler $Directory $script
}


function Test-InstallerCase([string]$Name, [string]$Existing, [string]$Task, [string]$Expected, [string]$Target='custom') {
    $dir = Join-Path $work $Name
    $runtime = Join-Path $dir 'protected\FlowLens Runtime'
    $dest = switch ($Target) {
        'same' { $runtime }
        'child' { Join-Path $runtime 'child' }
        'parent' { Join-Path $dir 'protected' }
        default { Join-Path $dir '自选 路径\工具箱' }
    }
    $binary = New-TestInstaller $dir $dest $Existing
    if ($CompileOnly) {
        Write-Host "[compiled] $Name"
        return
    }
    $result = Invoke-IsolatedInstaller $dir $binary $dest $Task
    $log = [IO.File]::ReadAllText("$dir\fixture.log")
    $events = [regex]::Matches($log, 'FLOWLENS_FIXTURE:([a-z-]+)') | ForEach-Object { $_.Groups[1].Value }
    $actual = $events -join ','
    Assert-InstallerCheck ($actual -ceq $Expected) "$Name expected $Expected but got $actual (exit $result)."
    if ($Existing -eq 'deployment-fail') {
        Assert-InstallerCheck ($result -eq 8) "Unexpected deployment failure exit code $result."
        Assert-InstallerCheck (!(Test-Path -LiteralPath "$runtime\flowlens-core.exe")) 'Failure replaced the active core.'
        Assert-TestFile "$runtime\flowlens-service.exe" 'mock-previous-service'
        Write-Host "[passed] $Name ($actual)"
        return
    }
    $reject = $Target -ne 'custom' -or $Existing -in 'other', 'bad-hash'
    if ($reject) {
        Assert-InstallerCheck ($result -ne 0) "$Name should be rejected."
        foreach ($p in @("$dest\FlowLens.exe","$runtime\flowlens-core.exe")) {
            Assert-InstallerCheck (!(Test-Path -LiteralPath $p)) "Unexpected partial installation $p."
        }
        if ($Existing -eq 'bad-hash') { Assert-TestFile "$runtime\flowlens-service.exe" 'untrusted' }
        if ($Existing -eq 'other') { Assert-TestFile "$dir\not-flowlens\flowlens-service.exe" 'mock-previous-service' }
    } else {
        Assert-InstallerCheck ($result -eq 0) "$Name failed with exit $result."
        Assert-TestFile "$dest\FlowLens.exe" 'mock-app'
        Assert-TestFile "$dest\data\sample.txt" 'mock-data'
        Assert-InstallerCheck (!(Test-Path -LiteralPath "$dest\flowlens-tun.exe")) 'Portable TUN helper leaked into installed application.'
        # A fake helper only records actions. No active binary may have been
        # copied over the old service by Inno itself, even on a repair.
        Assert-TestFile "$runtime\flowlens-maintenance.exe" 'mock-service'
        if ($Existing -eq 'damaged') { Assert-TestFile "$runtime\flowlens-service.exe" 'untrusted' }
        if ($Existing -in 'runtime','remove','same-dir','moved','unrelated') { Assert-TestFile "$runtime\flowlens-service.exe" 'mock-previous-service' }
        if ($Existing -eq 'previous') { Assert-TestFile "$dir\protected\Procs Runtime\procs-service.exe" 'mock-previous-service' }
        if ($Existing -eq 'legacy') { Assert-TestFile "$dir\protected\Procs\procs-service.exe" 'mock-previous-service' }
        foreach ($p in @("$dest\procs.exe","$dest\flowlens-core.exe","$dest\flowlens-service.exe","$runtime\FlowLens.exe","$runtime\flowlens-core.install","$runtime\flowlens-core.exe")) {
            Assert-InstallerCheck (!(Test-Path -LiteralPath $p)) "Wrong binary destination $p."
        }
        foreach ($p in @($dest,$runtime)) {
            $count = if ($p -eq $dest -or $Existing -in 'runtime','damaged','remove','same-dir','moved','unrelated') { 2 } else { 1 }
            Assert-InstallerCheck (@(Get-ChildItem -LiteralPath $p -Recurse -File -Force).Count -eq $count) "Unexpected files under $p."
        }
    }
    Write-Host "[passed] $Name ($actual)"
}

$identity = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if ($identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or !(Get-Command Start-Process).Parameters.ContainsKey('Environment')) {
    Write-Warning 'Run unelevated in PowerShell 7.4+ to enable dynamic fixture checks. Compiling only.'
    $CompileOnly = $true
}
Assert-InstallerCheck ($work -match '^[a-z]:\\' -and $work -notmatch '[{}''";\r\n]') 'Use an ordinary local checkout path.'
Assert-InstallerCheck (!(Test-Path -LiteralPath $work)) 'Fixture directory already exists.'
Assert-TestDirectory $work
[void][IO.Directory]::CreateDirectory($work)
try {
    Test-InstallerCase 'first-default' 'none' 'default' 'check-runtime,deploy-off'
    Test-InstallerCase 'upgrade' 'runtime' 'default' 'check-runtime,deploy-on,startup'
    Test-InstallerCase 'rename-in-place' 'same-dir' 'default' 'check-runtime,deploy-on,startup'
    Test-InstallerCase 'move-flowlens' 'moved' 'default' 'check-runtime,deploy-on,startup'
    Test-InstallerCase 'preserve-unrelated-command' 'unrelated' 'default' 'check-runtime,deploy-on'
    Test-InstallerCase 'upgrade-off' 'runtime' 'off' 'check-runtime,deploy-off,startup'
    Test-InstallerCase 'upgrade-on' 'runtime' 'on' 'check-runtime,deploy-on,startup'
    Test-InstallerCase 'first-off' 'none' 'off' 'check-runtime,deploy-off'
    Test-InstallerCase 'first-on' 'none' 'on' 'check-runtime,deploy-on'
    Test-InstallerCase 'migrate-default' 'legacy' 'default' 'check-runtime,deploy-on,startup,retired'
    Test-InstallerCase 'migrate' 'legacy' 'on' 'check-runtime,deploy-on,startup,retired'
    Test-InstallerCase 'migrate-runtime' 'previous' 'default' 'check-runtime,deploy-on,startup,retired'
    Test-InstallerCase 'repair-damaged' 'damaged' 'on' 'check-runtime,deploy-on,startup'
    Test-InstallerCase 'repair-missing' 'missing' 'on' 'check-runtime,deploy-on,startup'
    Test-InstallerCase 'failed-deploy' 'deployment-fail' 'on' 'check-runtime,deploy-on'
    Test-InstallerCase 'uninstall' 'remove' 'on' 'check-runtime,deploy-on,remove-service,forget,unset'
    Test-InstallerCase 'collision' 'other' 'on' 'check-runtime'
    Test-InstallerCase 'bad-hash' 'bad-hash' 'on' 'check-runtime'
    Test-InstallerCase 'overlap' 'none' 'on' 'blocked' 'same'
    Test-InstallerCase 'child' 'none' 'off' 'blocked' 'child'
    Test-InstallerCase 'parent' 'none' 'off' 'blocked' 'parent'
} finally {
    Assert-TestDirectory $work
    Assert-InstallerCheck ((Resolve-Path -LiteralPath $work).Path -ceq (Join-Path $tools "installer-test-$testId")) 'Cleanup path changed.'
    Assert-InstallerCheck (@(Get-ChildItem -LiteralPath $work -Force -Recurse -Attributes ReparsePoint).Count -eq 0) 'Refusing to follow a reparse point during cleanup.'
    Remove-Item -LiteralPath $work -Recurse -Force
}
