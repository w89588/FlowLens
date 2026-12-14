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
. "$PSScriptRoot/version.ps1"
$release = Get-FlowLensVersion -ProjectRoot $root
if (!$SkipPrepare -and !$Offline) { & "$PSScriptRoot/prepare.ps1" }
if ($Offline -or $SkipPrepare) {
    . "$PSScriptRoot/dependencies.ps1"
    Assert-FlowLensSources -ProjectRoot $root
}
if ($Offline) { $env:GOPROXY = 'off'; & "$PSScriptRoot/geodata.ps1" }
New-Item -ItemType Directory -Force -Path build,dist | Out-Null
if (!$SkipTests) {
    go vet -mod=readonly -tags=with_gvisor ./...
    Assert-FlowLensSuccess
    go test -mod=readonly -tags=with_gvisor -count=1 -timeout=90s -run TestFlowLensPreflightSettings github.com/metacubex/mihomo/hub/executor
    Assert-FlowLensSuccess
    # The scoped DNS diagnostic hook must preserve existing cache and singleflight semantics.
    go test -mod=readonly -tags=with_gvisor -count=1 -timeout=90s -run 'Test(LookupReportsInitiator|UnlabeledQuery|FailedExchangeDrops|CallersSharing|ServeMsgReports|AnswersThatSkip|ClearAll)' github.com/metacubex/mihomo/dns
    Assert-FlowLensSuccess
    go test -mod=readonly -tags=with_gvisor -count=1 -timeout=120s ./...
    Assert-FlowLensSuccess
}
Push-Location client
try {
    if ($Offline) { flutter pub get --offline } else { flutter pub get }
    Assert-FlowLensSuccess
    if (!$SkipTests) {
        flutter analyze --no-pub
        Assert-FlowLensSuccess
        flutter test --no-pub
        Assert-FlowLensSuccess
    }
} finally { Pop-Location }

if ($Target -ne 'android') {
    $name = $release.Windows
    $dir = "$root\dist\$name"
    New-Item -ItemType Directory -Force $dir | Out-Null
    # Pin the single-purpose, portable-only UAC helper in this exact core.
    go build -trimpath -ldflags '-s -w -H=windowsgui' -o "$dir\flowlens-tun.exe" ./cmd/flowlens-tun
    Assert-FlowLensSuccess
    $tunHash = (Get-FileHash -LiteralPath "$dir\flowlens-tun.exe" -Algorithm SHA256).Hash
    go build -tags=with_gvisor -trimpath -ldflags "-s -w -X github.com/mintfog/sniffy/flowlens/internal/winservice.portableDigest=$tunHash" -o "$dir\flowlens-core.exe" ./cmd/flowlens
    Assert-FlowLensSuccess
    # The service is optional and belongs to the installer only.
    $service = "$root\build\flowlens-service.exe"
    go build -trimpath -ldflags '-s -w' -o $service ./cmd/flowlens-service
    Assert-FlowLensSuccess
    if (!$SkipTests) {
        Push-Location client
        try {
            $env:FLOWLENS_RELEASE_DIR = $dir
            flutter test --no-pub test/integration_test.dart --plain-name "Packaged Windows core"
            Assert-FlowLensSuccess
        } finally {
            Remove-Item Env:FLOWLENS_RELEASE_DIR -ErrorAction SilentlyContinue
            Pop-Location
        }
    }
    Push-Location client
    try {
        if ($CMake) {
            # Flutter writes generated_config.cmake before detecting the VS CMake component.
            $config = 'windows/flutter/ephemeral/generated_config.cmake'
            $output = flutter --no-version-check build windows --release --config-only --no-pub "--build-name=$($release.Version)" "--build-number=$($release.Build)" 2>&1
            if ($LASTEXITCODE -ne 0 -and (!(Test-Path $config) -or ($output -join ' ') -notmatch 'Visual Studio toolchain')) {
                throw ($output -join [Environment]::NewLine)
            }
            & $CMake -S windows -B build/windows/x64 -G 'Visual Studio 17 2022' -A x64 -DFLUTTER_TARGET_PLATFORM=windows-x64
            Assert-FlowLensSuccess
            & $CMake --build build/windows/x64 --config Release --target INSTALL --parallel $BuildJobs
        } else {
            flutter build windows --release --no-pub "--build-name=$($release.Version)" "--build-number=$($release.Build)"
        }
        Assert-FlowLensSuccess
        Copy-Item -Path "build\windows\x64\runner\Release\*" -Destination $dir -Recurse -Force -Exclude "procs.exe"
    } finally { Pop-Location }
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        $crt = Get-Item "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($crt) { Copy-Item "$($crt.FullName)\*.dll" $dir -Force }
    }
    $productVersion = (Get-Item -LiteralPath "$dir\FlowLens.exe").VersionInfo.ProductVersion
    if ($productVersion -ne $release.Flutter) { throw "Unexpected Flutter release version $productVersion. Expected $($release.Flutter)." }
    Copy-Item 'LICENSE','LICENSES','NOTICE.md','README.md','README_EN.md','CONTRIBUTING.md' $dir -Recurse -Force
    $images = Join-Path $dir 'docs/images'
    New-Item -ItemType Directory -Force -Path $images | Out-Null
    foreach ($image in 'logo','dashboard','capture','topology','traffic','health') {
        Copy-Item -LiteralPath "docs/images/$image.png" -Destination $images -Force
    }
    Compress-Archive -Path $dir -DestinationPath "$dir.zip" -CompressionLevel Fastest -Force
    if (!$Inno) { $Inno = "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe" }
    if (Test-Path $Inno) {
        $digest = (Get-FileHash -LiteralPath $service -Algorithm SHA256).Hash
        $coreDigest = (Get-FileHash -LiteralPath "$dir\flowlens-core.exe" -Algorithm SHA256).Hash
        & $Inno /Qp "/DCoreDigest=$coreDigest" "/DFlowLensVersion=$($release.Version)" "/DFlowLensBuild=$($release.Build)" "/DServiceDigest=$digest" "$PSScriptRoot\windows.iss"
        Assert-FlowLensSuccess
    }
}

if ($Target -ne 'windows') {
    if (!$env:JAVA_HOME -or !$env:ANDROID_HOME) { throw 'Set JAVA_HOME and ANDROID_HOME first' }
    & "$PSScriptRoot/mobile.ps1" -ExpectedVersion $release.Flutter
    $env:Path="$env:JAVA_HOME\bin;$env:Path"
    $flutterRoot=(Split-Path (Split-Path (Get-Command flutter).Source)).Replace('\','/')
    $sdk=$env:ANDROID_HOME.Replace('\','/')
    if (Test-Path "$root\.tools\gradle") { $env:GRADLE_USER_HOME="$root\.tools\gradle" }
    Push-Location client/android
    try {
        @("flutter.sdk=$flutterRoot","sdk.dir=$sdk","flutter.versionName=$($release.Version)","flutter.versionCode=$($release.Build)","flutter.buildMode=release") | Set-Content local.properties -Encoding ascii
        $gradleOptions = @()
        if ($Offline) { $gradleOptions += '--offline' }
        & .\gradlew.bat @gradleOptions :app:assembleRelease -Ptarget-platform=android-arm64 -Psplit-per-abi=true -Ptree-shake-icons=true --console plain
        Assert-FlowLensSuccess
        $apk = (Join-Path "$root\dist" $release.Android)
        Copy-Item "$root\client\build\app\outputs\apk\release\app-arm64-v8a-release.apk" $apk -Force
        # Gradle uses the existing debug key. This only checks the resulting test APK.
        $badging = & "$sdk/build-tools/36.0.0/aapt.exe" dump badging $apk
        Assert-FlowLensSuccess
        if (!($badging -match ("^package:.*versionName='" + [regex]::Escape($release.Version) + "'")) -or
            !($badging -match "^native-code: 'arm64-v8a'")) { throw 'Unexpected Android version or ABI' }
        & "$sdk/build-tools/36.0.0/apksigner.bat" verify --verbose $apk
        Assert-FlowLensSuccess
    } finally { Pop-Location }
}

Write-FlowLensChecksums -ProjectRoot $root -Release $release
