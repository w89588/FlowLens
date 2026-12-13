# Build in a separate pwsh process. No system Go files or signing settings are changed.
param(
    [string]$DevEco = $env:DEVECO_HOME,
    [ValidateSet('all', 'arm64-v8a', 'x86_64')][string]$Abi = 'all',
    [switch]$Offline
)
. "$PSScriptRoot/env.ps1"
. "$PSScriptRoot/version.ps1"
$release = Get-ProcsVersion -ProjectRoot $root
if (!$IsWindows -or !$DevEco) { throw 'Supply -DevEco <DevEco Studio 6.1.1 directory> on Windows x64' }
$DevEco = (Resolve-Path -LiteralPath $DevEco).Path
$env:DEVECO_SDK_HOME = "$DevEco\sdk"
$env:JAVA_HOME = "$DevEco\jbr"
$env:PATH = "$DevEco\tools\node;$DevEco\tools\ohpm\bin;$DevEco\tools\hvigor\bin;$env:JAVA_HOME\bin;$env:PATH"
$native = "$DevEco\sdk\default\openharmony\native"
if (!(Test-Path "$native\llvm\bin\clang.exe")) { throw 'Install the HarmonyOS API 24 SDK in DevEco Studio' }
if ($Offline) {
    . "$PSScriptRoot/dependencies.ps1"
    Assert-ProcsSources -ProjectRoot $root
    $env:GOPROXY = 'off'
    & "$PSScriptRoot/geodata.ps1"
} else {
    & "$PSScriptRoot/prepare.ps1"
}
$stock = go env GOROOT
Assert-ProcsSuccess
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
    Assert-ProcsSuccess
    git -C $tmp -c core.autocrlf=false apply --whitespace=error-all $patch
    Assert-ProcsSuccess
    $dest = "$tmp\pkg\tool\windows_amd64"
    foreach ($name in 'asm','compile') { (Get-Item "$dest\$name.exe").IsReadOnly = $false }
    $overlay = @{ Replace = @{ (Join-Path $stock $asm) = (Join-Path $tmp $asm) } }
    $overlay | ConvertTo-Json | Set-Content -LiteralPath "$tmp\overlay.json" -Encoding utf8NoBOM
    $oldCache = $env:GOMODCACHE
    try {
        $env:GOMODCACHE = "$root\build\ohos-gomod"
        & "$stock\bin\go.exe" build "-overlay=$tmp\overlay.json" -o "$dest\" cmd/asm cmd/compile
        Assert-ProcsSuccess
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
    'entry/build-profile.json5', 'entry/hvigorfile.ts', 'entry/oh-package.json5',
    'entry/oh-package-lock.json5', 'entry/src/main/cpp', 'entry/src/main/ets',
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
    $lib = "$stage\entry\libs\$arch\libflowlens.so"
    $licenses = "$stage\entry\src\main\resources\rawfile\licenses"
    New-Item -ItemType Directory -Force -Path (Split-Path $lib),$licenses | Out-Null
    Copy-Item 'LICENSE','LICENSES','NOTICE.md' $licenses -Recurse
    $env:CC = '"{0}\llvm\bin\clang.exe" --target={1}-linux-ohos "--sysroot={0}\sysroot"' -f $native,$target
    & "$tools\bin\go.exe" build -mod=readonly -tags 'ohos,with_gvisor' -buildmode=c-shared -trimpath -ldflags '-s -w -extldflags=-Wl,-soname,libflowlens.so' -o $lib ./cmd/flowlens-ohos
    Assert-ProcsSuccess
    $tls = & "$native\llvm\bin\llvm-readelf.exe" -r $lib | Select-String 'TPOFF|TPREL|TLSDESC'
    Assert-ProcsSuccess
    if (@($tls).Count -ne 1 -or $tls[0] -notmatch 'TLSDESC') { throw "Unexpected TLS model for $arch" }
    Push-Location -LiteralPath $stage
    try {
        ohpm install
        Assert-ProcsSuccess
        hvigorw --mode module -p module=entry@default -p product=default -p buildMode=debug assembleHap --no-daemon
        Assert-ProcsSuccess
        $hap = 'entry/build/default/outputs/default/entry-default-unsigned.hap'
        $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path $hap).Path)
        try {
            $libs = @($archive.Entries | Where-Object { $_.FullName -like 'libs/*.so' })
            if ($libs.Count -ne 1 -or $libs[0].FullName -ne "libs/$arch/libflowlens.so" -or
                !$archive.GetEntry('resources/rawfile/licenses/LICENSES/Go.txt')) { throw "Invalid $arch HAP contents" }
        } finally { $archive.Dispose() }
        Copy-Item -LiteralPath $hap -Destination "$root\dist\$file" -Force
        Write-Host "$file ($arch, unsigned) built in $stage"
    } finally { Pop-Location }
}
Write-ProcsChecksums -ProjectRoot $root -Release $release
