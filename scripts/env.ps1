$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root
$env:GOTOOLCHAIN = 'go1.27.3'
$env:CI = 'true'
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
if ($IsWindows) { $env:PATH = "$root\.tools\flutter\bin;$env:PATH" }
if (Test-Path -LiteralPath "$root\.tools\android\platform-tools") {
    $env:ANDROID_HOME = "$root\.tools\android"
    $env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
}
function Assert-FlowLensSuccess {
    if ($LASTEXITCODE -ne 0) { throw "Command failed with exit code $LASTEXITCODE" }
}
