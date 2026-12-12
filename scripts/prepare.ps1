. "$PSScriptRoot/env.ps1"
. "$PSScriptRoot/dependencies.ps1"
function Initialize-ProcsSource($path, $repo, $tag, $commit) {
    if (!(Test-Path -LiteralPath "$path/.git")) {
        git -c core.autocrlf=false -c core.longpaths=true clone --depth 1 --single-branch --branch $tag "https://github.com/$repo.git" $path
        Assert-ProcsSuccess
    }
    if ((git -C $path rev-parse HEAD) -ne $commit) { throw "Unexpected revision in $path" }
}
function Add-ProcsPatch($path,$name) {
    $patch = "$root/patches/$name.patch"
    git -C $path apply --reverse --check --quiet $patch 2>$null
    if ($LASTEXITCODE -ne 0) {
        git -C $path apply --check $patch
        Assert-ProcsSuccess
        git -C $path apply $patch
        Assert-ProcsSuccess
    }
}
$source = $procsUpstreams.FlClash
Initialize-ProcsSource $source.Path $source.Repository $source.Tag $source.Revision
$source = $procsUpstreams.Sniffy
Initialize-ProcsSource $source.Path $source.Repository $source.Tag $source.Revision
git -C .upstream/flclash -c 'url.https://github.com/.insteadOf=git@github.com:' -c core.autocrlf=false submodule update --init --depth 1 -- core/Clash.Meta
Assert-ProcsSuccess
if ((git -C .upstream/flclash/core/Clash.Meta rev-parse HEAD) -ne $procsUpstreams.Mihomo.Revision) { throw 'Unexpected core' }
Add-ProcsPatch '.upstream/flclash/core/Clash.Meta' 'mihomo'
Add-ProcsPatch '.sources/sniffy' 'sniffy'
Assert-ProcsSources -ProjectRoot $root
& "$PSScriptRoot/geodata.ps1"
go mod download
Assert-ProcsSuccess
