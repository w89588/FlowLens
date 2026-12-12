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
# [Icons], and uninstall callback entirely rather than trying to patch every path.
$setup = Get-TestSection 'Setup'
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

# Only these four non-executable inputs may be embedded, in the original order.
$files = $files.Replace('..\build\procs-service.exe', 'fake\procs-service.exe')
$files = $files.Replace('..\dist\Procs-{#ProcsVersion}-windows-x64\', 'fake\app\')
$expectedFiles = @'
Source: "fake\procs-service.exe"; DestDir: "{tmp}"; DestName: "procs-check.exe"; Flags: dontcopy
Source: "fake\app\*"; Excludes: "\procs-core.exe"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "fake\app\procs-core.exe"; DestDir: "{commonpf64}\Procs Runtime"; Flags: ignoreversion
Source: "fake\procs-service.exe"; DestDir: "{commonpf64}\Procs Runtime"; Flags: ignoreversion
'@
Assert-InstallerCheck (($files -replace '\r','') -ceq ($expectedFiles -replace '\r','')) 'Review changed [Files] layout before testing.'
$code = Set-TestFragment $code '(?ms)^procedure CurUninstallStepChanged\b.*\z' ''
$code = Set-TestFragment $code '(?ms)\Aconst\s+ServiceKey\s*=.*?^var\s+PreviousDir: String;' @'
const
  ServiceKey = 'fake-service';
  InstallKey = 'fake-install';
  StartupKey = 'fake-startup';
var
  PreviousDir: String;
'@
$code = Set-TestFragment $code '(?ms)^var\s+Code: Integer;\s+begin\s+Result := False;\s+if \(Length\(Digest\)' "begin`r`n  Result := False;`r`n  if (Length(Digest)"
$code = Set-TestFragment $code '(?ms)if Exec\(Exe, Action, ExtractFileDir\(Exe\), SW_HIDE, ewWaitUntilTerminated, Code\) then\s+Result := Code = 0;' "Log('PROCS_FIXTURE:' + Action); Result := True;"
$code = Set-TestFragment $code 'RegKeyExists\(HKLM64, ServiceKey\)' 'FixtureHasService'
$code = $code.Replace('RegQueryStringValue(HKLM64, ', 'FixtureRead(').Replace('RegQueryStringValue(HKCU, ', 'FixtureRead(')
$code = $code.Replace('RegWriteStringValue(HKCU, ', 'FixtureWrite(')
$code = Set-TestFragment $code '(?m)^function RuntimeDir: String;' "@@STUBS@@`r`nfunction RuntimeDir: String;"
$code = Set-TestFragment $code '(?m)^  if InvalidTarget\(ExpandConstant\(''\{app\}''\)\) then exit;' @'
  if IsAdminInstallMode or (CompareText(ExpandConstant('{app}'), '@@APP@@') <> 0) then begin
    Result := 'Fixture destination or installation mode changed';
    exit;
  end;
  if InvalidTarget(ExpandConstant('{app}')) then begin
    Log('PROCS_FIXTURE:blocked');
    exit;
  end;
'@
$code = Set-TestFragment $code 'Result := not InvalidTarget\(WizardDirValue\);' @'
Result := not InvalidTarget(WizardDirValue);
    if not Result then Log('PROCS_FIXTURE:blocked');
'@

# The fake registry never reads from Windows. The hash check and ordering inside
# RunVerified are intact, only the former Exec call becomes a log entry.
function New-TestInstaller([string]$Directory, [string]$Destination, [string]$Existing) {
    $protected = Join-Path $Directory 'protected'
    $runtime = Join-Path $protected 'Procs Runtime'
    $legacy = Join-Path $protected 'Procs'
    $app = Join-Path $Directory 'fake\app'
    $helper = Join-Path $Directory 'fake\procs-service.exe'
    Write-TestFile $helper 'mock-service'
    Write-TestFile "$app\procs.exe" 'mock-app'
    Write-TestFile "$app\procs-core.exe" 'mock-core'
    Write-TestFile "$app\data\sample.txt" 'mock-data'
    $digest = (Get-FileHash -LiteralPath $helper -Algorithm SHA256).Hash
    $oldDigest = $digest
    $hasService = $Existing -ne 'none'
    $registered = switch ($Existing) {
        'legacy' { $legacy }
        'other'  { Join-Path $Directory 'not-procs' }
        default  { $runtime }
    }
    if ($hasService) {
        $value = if ($Existing -eq 'bad-hash') { 'untrusted' } else { 'mock-previous-service' }
        Write-TestFile "$registered\procs-service.exe" $value
        if ($Existing -ne 'bad-hash') {
            $oldDigest = (Get-FileHash -LiteralPath "$registered\procs-service.exe" -Algorithm SHA256).Hash
        }
    }
    $image = "$registered\procs-service.exe"
    if ($image.Contains(' ')) { $image = '"' + $image + '"' }
    $mocks = @"
function InitializeSetup: Boolean;
begin
  Result := not IsAdminInstallMode and WizardSilent;
end;

function FixtureHasService: Boolean;
begin
  Result := $hasService;
end;

function FixtureRead(const Key, Name: String; var Value: String): Boolean;
begin
  Result := False;
  if not FixtureHasService then Exit;
  if (Key = ServiceKey) and (Name = 'ImagePath') then
    Value := '$image serve S-1-5-21-123'
  else if (Key = InstallKey) and (Name = 'TunServiceSHA256') then
    Value := '$oldDigest'
  else if (Key = StartupKey) and (Name = 'Procs') then
    Value := '"$legacy\procs.exe"'
  else Exit;
  Result := True;
end;

function FixtureWrite(const Key, Name, Value: String): Boolean;
begin
  Result := (Key = StartupKey) and (Name = 'Procs') and (Value = '"$Destination\procs.exe"');
  if Result then Log('PROCS_FIXTURE:startup') else Log('PROCS_FIXTURE:unexpected');
end;
"@
    $testCode = $code.Replace('@@STUBS@@', $mocks).Replace('@@APP@@', $Destination)
    $testCode = $testCode.Replace('{commonpf64}', $protected).Replace('{#ServiceDigest}', $digest)
    $testFiles = $files.Replace('{commonpf64}', $protected)
    $script = @"
[Setup]
AppId=ProcsFixture$testId
AppName=Procs Fixture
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
    $allowed = 'Log|FixtureRead|FixtureWrite|ExpandConstant|AddBackslash|CompareText|Copy|Length|RemoveBackslashUnlessRoot|ExpandFileName|UnderDirectory|DirExists|GetShortName|InvalidTarget|Create|ScaleY|WizardSelectTasks|NextButtonClick|SuppressibleMsgBox|RunVerified|FileExists|GetSHA256OfFile|RegisteredAt|Pos|PrepareToInstall|ExtractTemporaryFile|WizardIsTaskSelected|CurStepChanged|if|or|and|not'
    $plain = $testCode -replace "'(?:''|[^'])*'", "''"
    foreach ($call in [regex]::Matches($plain, '\b(\w+)\s*\(')) {
        Assert-InstallerCheck ($call.Groups[1].Value -match "^($allowed)$") "Unexpected call $($call.Groups[1].Value)."
    }
    return Invoke-TestCompiler $Directory $script
}


function Test-InstallerCase([string]$Name, [string]$Existing, [string]$Task, [string]$Expected, [string]$Target='custom') {
    $dir = Join-Path $work $Name
    $runtime = Join-Path $dir 'protected\Procs Runtime'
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
    $events = [regex]::Matches($log, 'PROCS_FIXTURE:([a-z-]+)') | ForEach-Object { $_.Groups[1].Value }
    $actual = $events -join ','
    Assert-InstallerCheck ($actual -ceq $Expected) "$Name expected $Expected but got $actual (exit $result)."
    $reject = $Target -ne 'custom' -or $Existing -in 'other', 'bad-hash'
    if ($reject) {
        Assert-InstallerCheck ($result -ne 0) "$Name should be rejected."
        foreach ($p in @("$dest\procs.exe","$runtime\procs-core.exe")) {
            Assert-InstallerCheck (!(Test-Path -LiteralPath $p)) "Unexpected partial installation $p."
        }
        if ($Existing -eq 'bad-hash') { Assert-TestFile "$runtime\procs-service.exe" 'untrusted' }
        if ($Existing -eq 'other') { Assert-TestFile "$dir\not-procs\procs-service.exe" 'mock-previous-service' }
    } else {
        Assert-InstallerCheck ($result -eq 0) "$Name failed with exit $result."
        Assert-TestFile "$dest\procs.exe" 'mock-app'
        Assert-TestFile "$dest\data\sample.txt" 'mock-data'
        Assert-TestFile "$runtime\procs-core.exe" 'mock-core'
        Assert-TestFile "$runtime\procs-service.exe" 'mock-service'
        foreach ($p in @("$dest\procs-core.exe","$dest\procs-service.exe","$runtime\procs.exe")) {
            Assert-InstallerCheck (!(Test-Path -LiteralPath $p)) "Wrong binary destination $p."
        }
        foreach ($p in @($dest,$runtime)) {
            Assert-InstallerCheck (@(Get-ChildItem -LiteralPath $p -Recurse -File -Force).Count -eq 2) "Unexpected files under $p."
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
    Test-InstallerCase 'first-default' 'none' 'default' 'check-runtime'
    Test-InstallerCase 'upgrade' 'runtime' 'default' 'check-runtime,stop,install,startup'
    Test-InstallerCase 'upgrade-off' 'runtime' 'off' 'check-runtime,uninstall,startup'
    Test-InstallerCase 'upgrade-on' 'runtime' 'on' 'check-runtime,stop,install,startup'
    Test-InstallerCase 'first-off' 'none' 'off' 'check-runtime'
    Test-InstallerCase 'first-on' 'none' 'on' 'check-runtime,install'
    Test-InstallerCase 'migrate-default' 'legacy' 'default' 'check-runtime,uninstall,install,startup'
    Test-InstallerCase 'migrate' 'legacy' 'on' 'check-runtime,uninstall,install,startup'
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
