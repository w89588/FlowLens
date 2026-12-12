# Checked for every build, including offline builds.
$procsUpstreams = [ordered]@{
    FlClash = @{ Path = '.upstream/flclash'; Revision = 'deba70d80d2af509171f9c6465de9d14719f0399'; Repository = 'concord-net/FlClash'; Tag = 'v0.9.5' }
    Mihomo = @{ Path = '.upstream/flclash/core/Clash.Meta'; Revision = 'fea29264f541cba170bb8b7dda84697aa1dbcc3b'; Patch = 'mihomo.patch' }
    Sniffy = @{ Path = '.sources/sniffy'; Revision = '8c7b66dcf15513f56bcf58977291f3b399dbf3de'; Repository = 'mintfog/sniffy'; Tag = 'v1.0.0'; Patch = 'sniffy.patch' }
}

function Assert-ProcsSources {
    param([string]$ProjectRoot)
    foreach ($entry in $procsUpstreams.GetEnumerator()) {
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
        $scratch = Join-Path ([IO.Path]::GetTempPath()) ("procs-index-" + [guid]::NewGuid().ToString('N'))
        $prior = $env:GIT_INDEX_FILE
        try {
            $env:GIT_INDEX_FILE = $scratch
            git -C $path read-tree HEAD
            Assert-ProcsSuccess
            git -C $path apply --cached --whitespace=error-all $patch
            Assert-ProcsSuccess
            $extra = git -C $path ls-files --others --exclude-standard
            Assert-ProcsSuccess
            $diff = git -C $path -c core.safecrlf=false diff --name-only
            Assert-ProcsSuccess
            if ($extra -or $diff) {
                throw "Unexpected $($entry.Key) files or stale patch. Preserve any edits, re-prepare in a clean checkout and retry."
            }
        } finally {
            $env:GIT_INDEX_FILE = $prior
            if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch }
        }
    }
}
