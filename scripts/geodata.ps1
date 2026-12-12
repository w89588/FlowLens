# Build offline assets from the pinned FlClash checkout, without network access.
$ErrorActionPreference = 'Stop'
$base = Split-Path $PSScriptRoot
$target = Join-Path $base 'engine/geodata'
New-Item -ItemType Directory -Path $target -Force | Out-Null
foreach ($name in @('GEOIP.dat','GEOIP.metadb','GEOSITE.dat','ASN.mmdb')) {
    $file = Join-Path $base ".upstream/flclash/assets/data/$name"
    $digest = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    $dest = Join-Path $target "$name.gz"
    if ((Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath "$dest.sha256") -and
        ((Get-Content -LiteralPath "$dest.sha256" -Raw).Trim() -eq $digest)) { continue }
    $inputFile = [IO.File]::OpenRead($file)
    try {
        $outputFile = [IO.File]::Create("$dest.partial")
        try {
            $stream = [IO.Compression.GZipStream]::new($outputFile, [IO.Compression.CompressionLevel]::Optimal)
            try { $inputFile.CopyTo($stream) } finally { $stream.Dispose() }
        } finally { $outputFile.Dispose() }
    } finally { $inputFile.Dispose() }
    Move-Item -LiteralPath "$dest.partial" -Destination $dest -Force
    Set-Content -LiteralPath "$dest.sha256" -Encoding ascii -Value $digest
}
