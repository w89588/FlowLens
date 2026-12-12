# Build a source archive from the project allowlist, without local build state.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root
New-Item -ItemType Directory -Force -Path dist | Out-Null
$source = "$root\dist\Procs-0.3.0-source.zip"
$files = git -c core.quotepath=false ls-files --cached --others --exclude-standard -- .gitattributes .gitignore go.mod go.sum LICENSE LICENSES NOTICE.md README.md client cmd engine mobile patches scripts
if ($LASTEXITCODE -ne 0 -or !$files) { throw 'Cannot list project files' }
$stream = [IO.File]::Open($source,'Create','Write')
$archive = [IO.Compression.ZipArchive]::new($stream,'Create')
try {
    foreach ($item in ($files | Sort-Object -Unique)) {
        if ($item -match '(^|/)(local.properties|key.properties|\.env.*|build|\.gradle|\.idea|\.dart_tool|ephemeral)(/|$)|\.(apk|aar|log|pem|p12|jks|key|exe|dll|keystore)$') { throw "Unexpected input: $item" }
        $path = [IO.Path]::GetFullPath((Join-Path $root $item))
        if (!$path.StartsWith("$root\",[StringComparison]::OrdinalIgnoreCase)) { throw 'Untrusted input path' }
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$path,"Procs-0.3.0/$item") | Out-Null
    }
} finally {
    $archive.Dispose()
    $stream.Dispose()
}
Get-ChildItem -LiteralPath dist -File | Where-Object { $_.Extension -in '.zip','.apk','.exe' } |
    Get-FileHash -Algorithm SHA256 | ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path $_.Path -Leaf)" } |
    Set-Content dist/SHA256SUMS.txt -Encoding ascii
