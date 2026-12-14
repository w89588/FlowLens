# The Flutter manifest owns the public version and build number. Fail early
# if the update client would announce a different running version.
function Get-FlowLensVersion {
    param([string]$ProjectRoot = (Split-Path $PSScriptRoot))
    $manifest = Get-Content -LiteralPath (Join-Path $ProjectRoot 'client/pubspec.yaml') -Raw
    $found = [regex]::Matches($manifest, '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([1-9][0-9]*)\s*$')
    if ($found.Count -ne 1) { throw 'Expected a single version: X.Y.Z+N in client/pubspec.yaml' }
    $version = $found[0].Groups[1].Value
    $build = [int]$found[0].Groups[2].Value
    if ($build -gt 65535 -or ($version.Split('.') | Where-Object { [int]$_ -gt 65535 -or $_ -ne ([int]$_).ToString() })) {
        throw "Invalid Windows resource version $version+$build"
    }
    $engine = Get-Content -LiteralPath (Join-Path $ProjectRoot 'engine/version.go') -Raw
    $current = [regex]::Match($engine, '(?m)^(?:const|var)\s+Version\s*=\s*"([^"]+)"\s*$')
    if (!$current.Success -or $current.Groups[1].Value -ne $version) {
        throw "engine/version.go must agree with client/pubspec.yaml ($version)"
    }
    $harmony = (Get-Content -LiteralPath (Join-Path $ProjectRoot 'harmony/AppScope/app.json5') -Raw | ConvertFrom-Json).app
    if ($harmony.versionName -ne $version -or $harmony.versionCode -ne $build) {
        throw "HarmonyOS and Flutter versions must agree ($version+$build)"
    }
    [pscustomobject]@{
        Version = $version
        Build = $build
        Flutter = "$version+$build"
        BaseName = "FlowLens-$version"
        Windows = "FlowLens-$version-windows-x64"
        Linux = "FlowLens-$version-linux-x64.tar.gz"
        HarmonyArm = "FlowLens-$version-harmonyos-arm64-unsigned.hap"
        HarmonyEmulator = "FlowLens-$version-harmonyos-x64-emulator.hap"
        Android = "FlowLens-$version-android-arm64-test.apk"
    }
}

# Keep historical builds and unrelated files in dist out of a release manifest.
function Write-FlowLensChecksums {
    param([string]$ProjectRoot, $Release)
    $dir = Join-Path $ProjectRoot 'dist'
    $names = @("$($Release.Windows)-setup.exe", "$($Release.Windows).zip",
        $Release.Android, $Release.Linux, $Release.HarmonyArm, $Release.HarmonyEmulator, "$($Release.BaseName)-source.zip")
    $lines = foreach ($name in $names) {
        $file = Join-Path $dir $name
        if (Test-Path -LiteralPath $file -PathType Leaf) {
            $digest = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
            "$digest  $name"
        }
    }
    if (!$lines) { throw "No release artifacts found for $($Release.Version)" }
    $lines | Set-Content -LiteralPath (Join-Path $dir 'SHA256SUMS.txt') -Encoding ascii
}
