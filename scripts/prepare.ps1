. "$PSScriptRoot/env.ps1"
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
Initialize-ProcsSource '.upstream/flclash' 'concord-net/FlClash' 'v0.9.5' 'deba70d80d2af509171f9c6465de9d14719f0399'
Initialize-ProcsSource '.sources/sniffy' 'mintfog/sniffy' 'v1.0.0' '8c7b66dcf15513f56bcf58977291f3b399dbf3de'
git -C .upstream/flclash -c 'url.https://github.com/.insteadOf=git@github.com:' -c core.autocrlf=false submodule update --init --depth 1 -- core/Clash.Meta
Assert-ProcsSuccess
if ((git -C .upstream/flclash/core/Clash.Meta rev-parse HEAD) -ne 'fea29264f541cba170bb8b7dda84697aa1dbcc3b') { throw 'Unexpected core' }
Add-ProcsPatch '.upstream/flclash/core/Clash.Meta' 'mihomo'
Add-ProcsPatch '.sources/sniffy' 'sniffy'
& "$PSScriptRoot/geodata.ps1"
go mod download
Assert-ProcsSuccess
