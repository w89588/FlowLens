# Build a source archive from the project allowlist, without local build state.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root
New-Item -ItemType Directory -Force -Path dist | Out-Null
. "$PSScriptRoot/version.ps1"
$release = Get-FlowLensVersion -ProjectRoot $root
$source = "$root\dist\$($release.BaseName)-source.zip"
$files = git -c core.quotepath=false ls-files --cached -- .gitattributes .gitignore go.mod go.sum LICENSE LICENSES NOTICE.md README.md README_EN.md CONTRIBUTING.md client cmd engine harmony internal mobile patches scripts
if ($LASTEXITCODE -ne 0 -or !$files) { throw 'Cannot list project files' }
# Include the tracked Pages site and screenshots, excluding local previews.
$site = git -c core.quotepath=false ls-files --cached -- docs/.nojekyll docs/index.html docs/site.css docs/site.js 'docs/images/*.png'
if ($LASTEXITCODE -ne 0 -or $site -notcontains 'docs/index.html') { throw 'Cannot list project site files' }
$files += $site
$stream = [IO.File]::Open($source,'Create','Write')
$archive = [IO.Compression.ZipArchive]::new($stream,'Create')
try {
    foreach ($item in ($files | Sort-Object -Unique)) {
        if ($item -match '(^|/)(local.properties|key.properties|\.env.*|build|\.gradle|\.idea|\.dart_tool|ephemeral)(/|$)|\.(apk|aar|log|pem|p12|jks|key|exe|dll|keystore|hap|p7b|cer|so|app)$') { throw "Unexpected input: $item" }
        $path = [IO.Path]::GetFullPath((Join-Path $root $item))
        if (!$path.StartsWith("$root\",[StringComparison]::OrdinalIgnoreCase)) { throw 'Untrusted input path' }
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$path,"$($release.BaseName)/$item") | Out-Null
    }
} finally {
    $archive.Dispose()
    $stream.Dispose()
}
Write-FlowLensChecksums -ProjectRoot $root -Release $release
