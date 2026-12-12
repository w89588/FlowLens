param([ValidateSet("arm64","amd64")][string]$Arch = "arm64", [string]$ExpectedVersion)
. "$PSScriptRoot/env.ps1"
. "$PSScriptRoot/version.ps1"
$release = Get-ProcsVersion -ProjectRoot $root
if ($ExpectedVersion -and $ExpectedVersion -ne $release.Flutter) { throw 'Version changed during Android build' }
$env:ANDROID_NDK_HOME="$env:ANDROID_HOME\ndk\28.2.13676358"
$env:Path="$env:JAVA_HOME\bin;$root\.tools\bin;$env:Path"
$env:GOBIN="$root\.tools\bin"
if (!(Test-Path "$env:GOBIN\gomobile.exe")) {
    Push-Location .upstream/flclash/core
    try {
        go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
        Assert-ProcsSuccess
    } finally { Pop-Location }
}
New-Item -Path 'client/android/app/libs' -ItemType Directory -Force | Out-Null
$priorGoFlags = $env:GOFLAGS
$out = "client/android/app/libs/procs.aar"
if ($Arch -eq 'amd64') {
    New-Item -Path 'build' -ItemType Directory -Force | Out-Null
    $out = 'build/procs.aar'
}
try {
    $env:GOFLAGS='-mod=mod'
    gomobile bind -tags=with_gvisor -androidapi 29 -target "android/$Arch" -ldflags="-s -w" -o $out ./mobile
    Assert-ProcsSuccess
} finally { $env:GOFLAGS = $priorGoFlags }
