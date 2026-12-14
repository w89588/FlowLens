# Checked for every build, including offline builds.
$flowlensUpstreams = [ordered]@{
    FlClash = @{ Path = '.upstream/flclash'; Revision = 'deba70d80d2af509171f9c6465de9d14719f0399'; Repository = 'concord-net/FlClash'; Tag = 'v0.9.5' }
    Mihomo = @{ Path = '.upstream/flclash/core/Clash.Meta'; Revision = 'fea29264f541cba170bb8b7dda84697aa1dbcc3b'; Patch = 'mihomo.patch'; PreviousFiles = @('hub/executor/procs_test.go', 'dns/patch_mobile.go'); PreviousTree = @('97fe35cefe544d23cc6e29c8a54041a4ea3a3534', 'b3acb662cf0320ab8bd29c4411d4fc634f2a5f0b', '215c8a48cdb55178019643cc67912fcb32118375') }
    Sniffy = @{
        Path = '.sources/sniffy'; Revision = '8c7b66dcf15513f56bcf58977291f3b399dbf3de'
        Repository = 'mintfog/sniffy'; Tag = 'v1.0.0'; Patch = 'sniffy.patch'
        PreviousTree = @('e01aec2a9d7e755979fee025febcdb372c5a402e', '5b62b160ec39d4a202d435d03f2e1a3e8a9d61a1', '16e583ca28ff8ea47336a99c0ba73720c3fd19d4', '399d458779072e22e35b125d400b302bc54ebd80', 'cba3a7352430b98bd0c36bae1280b2d2f0a73309', '2cb979db9e19426320ff87967a683ddbb97cf57b',
            '7114443b0cb34ec1831fb3a7de75b613c40322ff')
    }
}

function Add-FlowLensPatch($ProjectRoot, $Source) {
    $path = Join-Path $ProjectRoot $Source.Path
    $patch = Join-Path $ProjectRoot "patches/$($Source.Patch)"
    git -C $path apply --reverse --check --quiet $patch 2>$null
    if ($LASTEXITCODE -eq 0) { return }
    git -C $path apply --check --quiet $patch 2>$null
    if ($LASTEXITCODE -eq 0) {
        git -C $path apply --whitespace=error-all $patch
        Assert-FlowLensSuccess
        return
    }

    # Migrate only an exact prior patched tree. Never reset a checkout, touch
    # the user's index, or apply a partial patch over local dependency edits.
    $conflict = "Unexpected edits in $path. Preserve them and prepare a clean checkout."
    if (!$Source.PreviousTree -or (git -C $path rev-parse HEAD) -ne $Source.Revision) { throw $conflict }
    git -C $path diff --cached --quiet
    if ($LASTEXITCODE -ne 0) { throw $conflict }
    $extra = git -C $path ls-files --others --exclude-standard
    if ($LASTEXITCODE -ne 0 -or ($extra | Where-Object { $_ -notin $Source.PreviousFiles })) { throw $conflict }
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ("flowlens-update-" + [guid]::NewGuid().ToString('N'))
    $prior = $env:GIT_INDEX_FILE
    try {
        $env:GIT_INDEX_FILE = $scratch
        git -C $path read-tree HEAD
        Assert-FlowLensSuccess
        # Files introduced by the previous patch are untracked in the real
        # checkout. Include only those known paths in the temporary index.
        foreach ($file in $extra) {
            git -C $path -c core.safecrlf=false add -- $file
            Assert-FlowLensSuccess
        }
        git -C $path -c core.safecrlf=false add --update
        Assert-FlowLensSuccess
        $tree = git -C $path write-tree
        if ($LASTEXITCODE -ne 0 -or $tree -notin $Source.PreviousTree) { throw $conflict }
        git -C $path read-tree HEAD
        Assert-FlowLensSuccess
        git -C $path apply --cached --whitespace=error-all $patch
        Assert-FlowLensSuccess
        git -C $path diff --cached --binary --output="$scratch.patch" $tree --
        Assert-FlowLensSuccess
        git -C $path apply --whitespace=error-all "$scratch.patch"
        Assert-FlowLensSuccess
    } finally {
        $env:GIT_INDEX_FILE = $prior
        foreach ($file in @($scratch, "$scratch.patch")) {
            if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
        }
    }
}

function Assert-FlowLensSources {
    param([string]$ProjectRoot)
    foreach ($entry in $flowlensUpstreams.GetEnumerator()) {
        $dep = $entry.Value
        $path = Join-Path $ProjectRoot $dep.Path
        if (!(Test-Path -LiteralPath "$path/.git") -or (git -C $path rev-parse HEAD) -ne $dep.Revision) {
            throw "Missing or unexpected $($entry.Key) source. Run scripts/prepare.ps1."
        }
        if (!$dep.Patch) {
            $dirty = git -C $path status --porcelain --untracked-files=no -- assets/data
            if ($LASTEXITCODE -ne 0 -or $dirty) { throw 'The pinned offline data has been modified.' }
            continue
        }
        $patch = Join-Path $ProjectRoot "patches/$($dep.Patch)"
        # Compare the expected patched tree against the working files without
        # writing to the checkout's actual Git index or resetting local edits.
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ("flowlens-index-" + [guid]::NewGuid().ToString('N'))
        $prior = $env:GIT_INDEX_FILE
        try {
            $env:GIT_INDEX_FILE = $scratch
            git -C $path read-tree HEAD
            Assert-FlowLensSuccess
            git -C $path apply --cached --whitespace=error-all $patch
            Assert-FlowLensSuccess
            $extra = git -C $path ls-files --others --exclude-standard
            Assert-FlowLensSuccess
            $diff = git -C $path -c core.safecrlf=false diff --name-only
            Assert-FlowLensSuccess
            if ($extra -or $diff) {
                throw "Unexpected $($entry.Key) files or stale patch. Preserve any edits, re-prepare in a clean checkout and retry."
            }
        } finally {
            $env:GIT_INDEX_FILE = $prior
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch }
        }
    }
}
