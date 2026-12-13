# Build a source archive from the project allowlist, without local build state.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root
New-Item -ItemType Directory -Force -Path dist | Out-Null
. "$PSScriptRoot/version.ps1"
$release = Get-ProcsVersion -ProjectRoot $root
$source = "$root\dist\$($release.BaseName)-source.zip"
$files = git -c core.quotepath=false ls-files --cached --others --exclude-standard -- .gitattributes .gitignore go.mod go.sum LICENSE LICENSES NOTICE.md README.md README_EN.md CONTRIBUTING.md client cmd engine internal mobile patches scripts
if ($LASTEXITCODE -ne 0 -or !$files) { throw 'Cannot list project files' }
# Only publish the screenshots selected for the repository.
$images = git -c core.quotepath=false ls-files --cached -- 'docs/images/*.png'
if ($LASTEXITCODE -ne 0 -or !$images) { throw 'Cannot list README images' }
$files += $images
$stream = [IO.File]::Open($source,'Create','Write')
$archive = [IO.Compression.ZipArchive]::new($stream,'Create')
try {
    foreach ($item in ($files | Sort-Object -Unique)) {
        if ($item -match '(^|/)(local.properties|key.properties|\.env.*|build|\.gradle|\.idea|\.dart_tool|ephemeral)(/|$)|\.(apk|aar|log|pem|p12|jks|key|exe|dll|keystore)$') { throw "Unexpected input: $item" }
        $path = [IO.Path]::GetFullPath((Join-Path $root $item))
        if (!$path.StartsWith("$root\",[StringComparison]::OrdinalIgnoreCase)) { throw 'Untrusted input path' }
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$path,"$($release.BaseName)/$item") | Out-Null
    }
} finally {
    $archive.Dispose()
    $stream.Dispose()
}
Write-ProcsChecksums -ProjectRoot $root -Release $release
