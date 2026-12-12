param(
    [ValidateSet('all','windows','android')][string]$Target = 'all',
    [string]$CMake,
    [ValidateRange(1,64)][int]$BuildJobs = 4,
    [string]$Inno,
    [switch]$Offline,
    [switch]$SkipPrepare,
    [switch]$SkipTests
)
. "$PSScriptRoot/env.ps1"
if (!$SkipPrepare -and !$Offline) { & "$PSScriptRoot/prepare.ps1" }
if ($Offline) { $env:GOPROXY = 'off'; & "$PSScriptRoot/geodata.ps1" }
New-Item -ItemType Directory -Force -Path build,dist | Out-Null
if (!$SkipTests) {
    go test -tags=with_gvisor -count=1 -timeout=90s ./...
    Assert-ProcsSuccess
}
Push-Location client
try {
    if ($Offline) { flutter pub get --offline } else { flutter pub get }
    Assert-ProcsSuccess
    if (!$SkipTests) {
        flutter analyze --no-pub
        Assert-ProcsSuccess
        flutter test --no-pub
        Assert-ProcsSuccess
    }
} finally { Pop-Location }

if ($Target -ne 'android') {
    $name = 'Procs-0.3.0-windows-x64'
    $dir = "$root\dist\$name"
    New-Item -ItemType Directory -Force $dir | Out-Null
    go build -tags=with_gvisor -trimpath -ldflags '-s -w' -o "$dir\procs-core.exe" ./cmd/procs
    Assert-ProcsSuccess
    if (!$SkipTests) {
        Push-Location client
        try {
            $env:PROCS_RELEASE_DIR = $dir
            flutter test --no-pub test/integration_test.dart --plain-name "Packaged Windows core"
            Assert-ProcsSuccess
        } finally {
            Remove-Item Env:PROCS_RELEASE_DIR -ErrorAction SilentlyContinue
            Pop-Location
        }
    }
    Push-Location client
    try {
        if ($CMake) {
            # Flutter writes generated_config.cmake before detecting the VS CMake component.
            $config = 'windows/flutter/ephemeral/generated_config.cmake'
            $output = flutter --no-version-check build windows --release --config-only --no-pub 2>&1
            if ($LASTEXITCODE -ne 0 -and (!(Test-Path $config) -or ($output -join ' ') -notmatch 'Visual Studio toolchain')) {
                throw ($output -join [Environment]::NewLine)
            }
            & $CMake -S windows -B build/windows/x64 -G 'Visual Studio 17 2022' -A x64 -DFLUTTER_TARGET_PLATFORM=windows-x64
            Assert-ProcsSuccess
            & $CMake --build build/windows/x64 --config Release --target INSTALL --parallel $BuildJobs
        } else {
            flutter build windows --release --no-pub
        }
        Assert-ProcsSuccess
        Copy-Item -Path "build\windows\x64\runner\Release\*" -Destination $dir -Recurse -Force
    } finally { Pop-Location }
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        $crt = Get-Item "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($crt) { Copy-Item "$($crt.FullName)\*.dll" $dir -Force }
    }
    Copy-Item 'LICENSE','NOTICE.md','README.md','LICENSES' $dir -Recurse -Force
    Compress-Archive -Path $dir -DestinationPath "$dir.zip" -CompressionLevel Fastest -Force
    if (!$Inno) { $Inno = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe" }
    if (Test-Path $Inno) {
        & $Inno /Qp "$PSScriptRoot\windows.iss"
        Assert-ProcsSuccess
    }
}

if ($Target -ne 'windows') {
    if (!$env:JAVA_HOME -or !$env:ANDROID_HOME) { throw 'Set JAVA_HOME and ANDROID_HOME first' }
    & "$PSScriptRoot/mobile.ps1"
    $env:Path="$env:JAVA_HOME\bin;$env:Path"
    $flutterRoot=(Split-Path (Split-Path (Get-Command flutter).Source)).Replace('\','/')
    $sdk=$env:ANDROID_HOME.Replace('\','/')
    if (Test-Path "$root\.tools\gradle") { $env:GRADLE_USER_HOME="$root\.tools\gradle" }
    Push-Location client/android
    try {
        @("flutter.sdk=$flutterRoot","sdk.dir=$sdk","flutter.versionName=0.3.0","flutter.versionCode=3","flutter.buildMode=release") | Set-Content local.properties -Encoding ascii
        $gradleOptions = @()
        if ($Offline) { $gradleOptions += '--offline' }
        & .\gradlew.bat @gradleOptions :app:assembleRelease -Ptarget-platform=android-arm64 -Psplit-per-abi=true --console plain
        Assert-ProcsSuccess
        $apk = "$root\dist\Procs-0.3.0-android-arm64-test.apk"
        Copy-Item "$root\client\build\app\outputs\apk\release\app-arm64-v8a-release.apk" $apk -Force
        & "$sdk/build-tools/36.0.0/apksigner.bat" verify --verbose $apk
        Assert-ProcsSuccess
    } finally { Pop-Location }
}

Get-ChildItem dist -File -Include @('*.zip','*.exe','*.apk') -Recurse | Where-Object { $_.Directory.FullName -eq "$root\dist" } |
    Get-FileHash -Algorithm SHA256 | ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path $_.Path -Leaf)" } |
    Set-Content dist/SHA256SUMS.txt -Encoding ascii
