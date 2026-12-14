# Build in a separate pwsh process. No system Go files or signing settings are changed.
param(
    [string]$DevEco = $env:DEVECO_HOME,
    [ValidateSet('all', 'arm64-v8a', 'x86_64')][string]$Abi = 'all',
    [string]$FlutterOhos,
    [switch]$PrivilegedBundleInfo,
    [switch]$Offline
)
. "$PSScriptRoot/env.ps1"
. "$PSScriptRoot/version.ps1"
$release = Get-FlowLensVersion -ProjectRoot $root
if (!$IsWindows -or !$DevEco) { throw 'Supply -DevEco <DevEco Studio 26.0.0 directory> on Windows x64' }
$DevEco = (Resolve-Path -LiteralPath $DevEco).Path
$env:DEVECO_SDK_HOME = "$DevEco\sdk"
$env:JAVA_HOME = "$DevEco\jbr"
$env:PATH = "$DevEco\tools\node;$DevEco\tools\ohpm\bin;$DevEco\tools\hvigor\bin;$env:JAVA_HOME\bin;$env:PATH"
$native = "$DevEco\sdk\default\openharmony\native"
if (!(Test-Path "$native\llvm\bin\clang.exe") -or
    (Get-Content "$DevEco\sdk\default\sdk-pkg.json" -Raw | ConvertFrom-Json).data.apiVersion -ne '26') { throw 'Install the HarmonyOS API 26 SDK in DevEco Studio' }
if ($Offline) {
    . "$PSScriptRoot/dependencies.ps1"
    Assert-FlowLensSources -ProjectRoot $root
    $env:GOPROXY = 'off'
    & "$PSScriptRoot/geodata.ps1"
} else {
    & "$PSScriptRoot/prepare.ps1"
}
# Flutter 3.41.9 for OHOS ships Material in the SDK. Keep the app sources
# identical to Android and use the small framework API adapter in harmony/flutter.
if (!$FlutterOhos) { $FlutterOhos = Join-Path $root '.tools\flutter-ohos' }
$flutterRef = '4496580ac8668b23e2dfbd0b732c889f818e6e05'
if (!(Test-Path "$FlutterOhos\bin\flutter.bat") -and !$Offline) {
    git -c core.autocrlf=false -c core.longpaths=true clone --depth 1 --single-branch --branch '3.41.9+ohos-1.0.4' https://gitcode.com/CPF-Flutter/flutter_flutter.git $FlutterOhos
    Assert-FlowLensSuccess
}
if ((git -C $FlutterOhos rev-parse HEAD) -ne $flutterRef) { throw 'Expected CPF-Flutter 3.41.9+ohos-1.0.4' }
$env:FLUTTER_ROOT = (Resolve-Path $FlutterOhos).Path
$env:OHOS_SDK_HOME = $env:DEVECO_SDK_HOME
$env:PATH = "$env:FLUTTER_ROOT\bin;$env:PATH"
if (!$Offline) {
    flutter --no-version-check precache --ohos
    Assert-FlowLensSuccess
}
$ui = Join-Path $root ('build\oh-ui-' + [guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Path $ui -Force | Out-Null
Copy-Item client/lib,client/test,harmony/flutter/material_ui,harmony/flutter/pubspec.yaml,harmony/flutter/pubspec.lock $ui -Recurse
Push-Location $ui
try {
    $pub = @('pub','get','--enforce-lockfile')
    if ($Offline) { $pub += '--offline' }
    flutter --no-version-check @pub
    Assert-FlowLensSuccess
    dart analyze lib material_ui
    Assert-FlowLensSuccess
    foreach ($platform in 'x64','arm64') {
        if (($Abi -eq 'arm64-v8a' -and $platform -eq 'x64') -or ($Abi -eq 'x86_64' -and $platform -eq 'arm64')) { continue }
        flutter --no-version-check assemble "--output=build/ohos-$platform" '-dBuildMode=release' '-dTargetFile=lib/main.dart' "-dTargetPlatform=ohos-$platform" '-dTreeShakeIcons=false' "ohos_aot_bundle_release_ohos-$platform"
        Assert-FlowLensSuccess
    }
} finally { Pop-Location }
$stock = go env GOROOT
Assert-FlowLensSuccess
if ((go env GOVERSION) -ne 'go1.27.3' -or (go env GOHOSTARCH) -ne 'amd64') {
    throw 'Expected Go 1.27.3 for Windows x64'
}
$patch = "$root\patches\ohos-go.patch"
$id = (Get-FileHash -LiteralPath $patch).Hash.Substring(0,16)
$tools = "$root\.tools\harmony-go-$id"
$env:GOTOOLCHAIN = 'local'
New-Item -ItemType Directory -Force -Path build,dist,.tools | Out-Null

# libflowlens.so is loaded into an existing process. Use dynamic TLS for Go's
# per-thread g pointer. The patch is specific to this HAP, never use its
# compiler or cache for a desktop executable or the Android AAR.
if (!(Test-Path "$tools\.ready")) {
    $tmp = "$tools-$([guid]::NewGuid().ToString('N'))"
    robocopy.exe $stock $tmp /E /MT:12 /NFL /NDL /NJH /NJS /NP /XD test doc api
    if ($LASTEXITCODE -gt 7) { throw 'Failed to prepare the private Go tree' }
    $asm = 'src\cmd\internal\obj\x86\asm6.go'
    foreach ($target in $asm,'src\runtime\cgo\callbacks.go','src\runtime\runtime1.go','src\runtime\tls_arm64.s') {
        (Get-Item -LiteralPath "$tmp\$target").IsReadOnly = $false
    }
    git -C $tmp init -q
    Assert-FlowLensSuccess
    git -C $tmp -c core.autocrlf=false apply --whitespace=error-all $patch
    Assert-FlowLensSuccess
    $dest = "$tmp\pkg\tool\windows_amd64"
    foreach ($name in 'asm','compile') { (Get-Item "$dest\$name.exe").IsReadOnly = $false }
    $overlay = @{ Replace = @{ (Join-Path $stock $asm) = (Join-Path $tmp $asm) } }
    $overlay | ConvertTo-Json | Set-Content -LiteralPath "$tmp\overlay.json" -Encoding utf8NoBOM
    $oldCache = $env:GOMODCACHE
    try {
        $env:GOMODCACHE = "$root\build\ohos-gomod"
        & "$stock\bin\go.exe" build "-overlay=$tmp\overlay.json" -o "$dest\" cmd/asm cmd/compile
        Assert-FlowLensSuccess
    } finally { $env:GOMODCACHE = $oldCache }
    New-Item -ItemType File -Path "$tmp\.ready" | Out-Null
    if (Test-Path $tools) { throw "Private toolchain directory already exists: $tools" }
    [IO.Directory]::Move($tmp, $tools)
}
$env:GOROOT = $tools
$env:GOCACHE = "$root\.tools\harmony-cache-$id"
$env:GOOS = 'linux'
$env:CGO_ENABLED = '1'
$env:PATH = "$tools\bin;$env:PATH"

# Stage only project inputs. Never copy existing libs, local.properties, IDE
# output or keys into the HAP, and never overwrite a developer's own project.
$inputFiles = @('AppScope', 'build-profile.json5', 'hvigor', 'hvigorfile.ts', 'oh-package.json5',
    'entry/build-profile.json5', 'entry/hvigorfile.ts', 'entry/oh-package.json5', 'entry/oh-package-lock.json5',
    'entry/src/main/cpp', 'entry/src/main/ets',
    'entry/src/main/module.json5', 'entry/src/main/resources/base')
if (Select-String -Path harmony/build-profile.json5 -Pattern 'signingConfig' -Quiet) {
    throw 'Build unsigned HAPs from the original harmony/build-profile.json5'
}
foreach ($arch in 'arm64-v8a','x86_64') {
    if ($Abi -ne 'all' -and $Abi -ne $arch) { continue }
    if ($arch -eq 'arm64-v8a') {
        $target = 'aarch64'
        $env:GOARCH = 'arm64'
        $file = $release.HarmonyArm
    } else {
        $target = 'x86_64'
        $env:GOARCH = 'amd64'
        $file = $release.HarmonyEmulator
    }
    $stage = "$root\build\hap-$arch-$([guid]::NewGuid().ToString('N').Substring(0,8))"
    foreach ($item in $inputFiles) {
        $to = Join-Path $stage $item
        New-Item -ItemType Directory -Force (Split-Path $to) | Out-Null
        Copy-Item -LiteralPath "$root\harmony\$item" -Destination $to -Recurse
    }
    if ($PrivilegedBundleInfo) {
        # Only use with an approved restricted-permission profile. Keep public HAPs unprivileged.
        $manifest = "$stage\entry\src\main\module.json5"
        $module = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
        $module.module.requestPermissions += @{name='ohos.permission.GET_BUNDLE_INFO_PRIVILEGED'}
        $module | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $manifest -Encoding utf8NoBOM
        $file = $file.Replace('.hap', '-privileged.hap')
    }
    $lib = "$stage\entry\libs\$arch\libflowlens.so"
    $licenses = "$stage\entry\src\main\resources\rawfile\licenses"
    New-Item -ItemType Directory -Force -Path (Split-Path $lib),$licenses | Out-Null
    Copy-Item 'LICENSE','LICENSES','NOTICE.md' $licenses -Recurse
    $platform = if ($arch -eq 'arm64-v8a') { 'arm64' } else { 'x64' }
    $flutterBundle = "$ui\build\ohos-$platform"
    Copy-Item "$flutterBundle\flutter_assets" "$stage\entry\src\main\resources\rawfile" -Recurse
    Copy-Item "$flutterBundle\$arch\app.so" "$stage\entry\libs\$arch\libapp.so"
    Copy-Item "$env:FLUTTER_ROOT\bin\cache\artifacts\engine\ohos-$platform-release\flutter.har" "$stage\entry\flutter.har"
    $env:CC = '"{0}\llvm\bin\clang.exe" --target={1}-linux-ohos "--sysroot={0}\sysroot"' -f $native,$target
    & "$tools\bin\go.exe" build -mod=readonly -tags 'ohos,with_gvisor' -buildmode=c-shared -trimpath -ldflags '-s -w -extldflags=-Wl,-soname,libflowlens.so' -o $lib ./cmd/flowlens-ohos
    Assert-FlowLensSuccess
    $tls = & "$native\llvm\bin\llvm-readelf.exe" -r $lib | Select-String 'TPOFF|TPREL|TLSDESC'
    Assert-FlowLensSuccess
    if (@($tls).Count -ne 1 -or $tls[0] -notmatch 'TLSDESC') { throw "Unexpected TLS model for $arch" }
    Push-Location -LiteralPath $stage
    try {
        ohpm install
        Assert-FlowLensSuccess
        hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap --no-daemon
        Assert-FlowLensSuccess
        $hap = 'entry/build/default/outputs/default/entry-default-unsigned.hap'
        $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $hap).Path)
        try {
            $libs = @($archive.Entries | Where-Object { $_.FullName -like 'libs/*.so' })
            foreach ($library in 'libflowlens.so','libflutter.so','libapp.so') {
                if (!$archive.GetEntry("libs/$arch/$library")) { throw "Missing $library for $arch" }
            }
            if ($libs.Count -ne 3 -or !$archive.GetEntry('resources/rawfile/flutter_assets/NOTICES.Z') -or
                !$archive.GetEntry('resources/rawfile/licenses/LICENSES/Go.txt')) { throw "Invalid $arch HAP contents" }
        } finally { $archive.Dispose() }
        Copy-Item -LiteralPath $hap -Destination "$root\dist\$file" -Force
        Write-Host "$file ($arch, unsigned) built in $stage"
    } finally { Pop-Location }
}
if (!$PrivilegedBundleInfo) { Write-FlowLensChecksums -ProjectRoot $root -Release $release }
