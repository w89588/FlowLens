. "$PSScriptRoot/env.ps1"
. "$PSScriptRoot/dependencies.ps1"
function Initialize-FlowLensSource($path, $repo, $tag, $commit) {
    if (!(Test-Path -LiteralPath "$path/.git")) {
        git -c core.autocrlf=false -c core.longpaths=true clone --depth 1 --single-branch --branch $tag "https://github.com/$repo.git" $path
        Assert-FlowLensSuccess
    }
    if ((git -C $path rev-parse HEAD) -ne $commit) { throw "Unexpected revision in $path" }
}
$source = $flowlensUpstreams.FlClash
Initialize-FlowLensSource $source.Path $source.Repository $source.Tag $source.Revision
$source = $flowlensUpstreams.Sniffy
Initialize-FlowLensSource $source.Path $source.Repository $source.Tag $source.Revision
git -C .upstream/flclash -c 'url.https://github.com/.insteadOf=git@github.com:' -c core.autocrlf=false submodule update --init --depth 1 -- core/Clash.Meta
Assert-FlowLensSuccess
if ((git -C .upstream/flclash/core/Clash.Meta rev-parse HEAD) -ne $flowlensUpstreams.Mihomo.Revision) { throw 'Unexpected core' }
Add-FlowLensPatch $root $flowlensUpstreams.Mihomo
Add-FlowLensPatch $root $flowlensUpstreams.Sniffy
Assert-FlowLensSources -ProjectRoot $root
& "$PSScriptRoot/geodata.ps1"
go mod download
Assert-FlowLensSuccess
