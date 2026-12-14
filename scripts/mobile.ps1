param([ValidateSet("arm64","amd64")][string]$Arch = "arm64", [string]$ExpectedVersion)
. "$PSScriptRoot/env.ps1"
. "$PSScriptRoot/version.ps1"
$release = Get-FlowLensVersion -ProjectRoot $root
if ($ExpectedVersion -and $ExpectedVersion -ne $release.Flutter) { throw 'Version changed during Android build' }
$env:ANDROID_NDK_HOME="$env:ANDROID_HOME\ndk\28.2.13676358"
$env:Path="$env:JAVA_HOME\bin;$root\.tools\bin;$env:Path"
$env:GOBIN="$root\.tools\bin"
# Check the mobile import graph, including transitive dependencies from Sniffy.
$oldOS,$oldArch,$oldCGO=$env:GOOS,$env:GOARCH,$env:CGO_ENABLED
try {
    $env:GOOS='android'
    $env:GOARCH=$Arch
    $env:CGO_ENABLED='1'
    $packages = go list -mod=readonly -deps -tags=with_gvisor ./mobile
    Assert-FlowLensSuccess
    if ($packages -match '^github\.com/(modelcontextprotocol/go-sdk|mintfog/sniffy/internal/mcp)(/|$)') {
        throw 'The Android engine must not link MCP. Check the mobile imports and Sniffy patch.'
    }
} finally {
    $env:GOOS,$env:GOARCH,$env:CGO_ENABLED=$oldOS,$oldArch,$oldCGO
}
$work=Join-Path $root ".tools\mobile-build-$Arch"
New-Item -ItemType Directory -Path $work,$env:GOBIN,'client/android/app/libs','build' -Force | Out-Null

# -trimpath cleans file names but gomobile also emits absolute local module
# replacements in the generated go.mod. Make only those paths relative, using
# a private build of the pinned tool. Do not modify the shared module cache.
$utf8 = [Text.UTF8Encoding]::new($false)
Push-Location .upstream/flclash/core
try {
    $toolDir = go list -mod=readonly -f '{{.Dir}}' golang.org/x/mobile/cmd/gomobile
    Assert-FlowLensSuccess
    $source = Join-Path $toolDir 'bind.go'
    $text = [IO.File]::ReadAllText($source)
    $marker = 'bs, err := f.Format()'
    if ([regex]::Matches($text,[regex]::Escape($marker)).Count -ne 1) {
        throw 'Review gomobile writeGoMod before using this tool version'
    }
    $patch = @'
for _, replacement := range f.Replace {
            path := replacement.New.Path
            if replacement.New.Version != "" || !filepath.IsAbs(path) { continue }
            rel, relErr := filepath.Rel(dir, path)
            if relErr != nil { return relErr }
            rel = filepath.ToSlash(rel)
            if !strings.HasPrefix(rel, "../") { rel = "./" + rel }
            if err := f.AddReplace(replacement.Old.Path, replacement.Old.Version, rel, ""); err != nil { return err }
        }
        bs, err := f.Format()
'@
    $pin = go list -mod=readonly -m -f '{{.Version}}' golang.org/x/mobile
    Assert-FlowLensSuccess
    $build = Join-Path $work "tool-$pin"
    New-Item -ItemType Directory -Path $build -Force | Out-Null
    Get-ChildItem -LiteralPath $toolDir -File -Filter '*.go' | Where-Object { $_.Name -notlike '*_test.go' -and $_.Name -ne 'bind.go' } | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $build -Force
    }
    [IO.File]::WriteAllText((Join-Path $build 'bind.go'), $text.Replace($marker,$patch), $utf8)
    $toolModules = go list -mod=readonly -deps -f '{{with .Module}}require {{.Path}} {{.Version}}{{end}}' golang.org/x/mobile/cmd/gomobile
    Assert-FlowLensSuccess
    $requirements = $toolModules | Where-Object { $_ } | Sort-Object -Unique
    @("module golang.org/x/mobile/cmd/flowlensbind","go 1.27.3") + $requirements | Set-Content -LiteralPath "$build\go.mod" -Encoding ascii
    Copy-Item -LiteralPath 'go.sum' -Destination "$build\go.sum" -Force
    Push-Location $build
    try {
        go build -mod=mod -trimpath -o "$work\gomobile.exe" .
        Assert-FlowLensSuccess
    } finally { Pop-Location }
    go build -mod=readonly -trimpath -o "$work\gobind.exe" golang.org/x/mobile/cmd/gobind
    Assert-FlowLensSuccess
} finally { Pop-Location }
$out = if ($Arch -eq 'amd64') { 'build/flowlens.aar' } else { 'client/android/app/libs/flowlens.aar' }
$priorGoFlags,$priorTemp,$priorTmp,$priorPath=$env:GOFLAGS,$env:TEMP,$env:TMP,$env:Path
try {
    $env:Path="$work;$priorPath"
    $env:TEMP=$work
    $env:TMP=$work
    $env:GOFLAGS='-mod=mod'
    & "$work\gomobile.exe" bind -trimpath -tags=with_gvisor -androidapi 29 -target "android/$Arch" -ldflags="-s -w" -o $out ./mobile
    Assert-FlowLensSuccess
} finally {
    $env:GOFLAGS,$env:TEMP,$env:TMP,$env:Path=$priorGoFlags,$priorTemp,$priorTmp,$priorPath
}
