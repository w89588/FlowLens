"""Finalize a verified FlowLens draft and sync the personal Scoop manifest."""
import argparse
import base64
import hashlib
import json
import re
import subprocess
import tempfile
import time
import zipfile
from pathlib import Path

REPO = "w89588/FlowLens"
BUCKET = "repos/w89588/scoop-bucket/contents/bucket/flowlens.json"
DIST = Path(__file__).resolve().parents[1] / "dist"
SUFFIXES = ("windows-x64.zip", "windows-x64-setup.exe", "android-arm64-test.apk",
            "harmonyos-arm64-unsigned.hap", "harmonyos-x64-emulator.hap",
            "linux-x64.tar.gz", "source.zip")


def gh(*args, payload=None):
    data = json.dumps(payload).encode() if payload else None
    return subprocess.check_output(["gh", *args], input=data).decode("utf-8")


def version(value):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
        raise ValueError(f"Expected X.Y.Z, got {value}")
    return tuple(map(int, value.split(".")))


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def check_assets(release, tag):
    if release["tagName"] != tag or release["isPrerelease"]:
        raise ValueError("Expected a stable release of " + tag)
    assets = release["assets"]
    names = {f"FlowLens-{tag[1:]}-{suffix}" for suffix in SUFFIXES}
    if len(assets) != 8 or {a["name"] for a in assets} != names | {"SHA256SUMS.txt"}:
        raise ValueError("Expected exactly seven packages and SHA256SUMS.txt")
    hashes = {}
    for asset in assets:
        name = asset["name"]
        sha = digest(DIST / name)
        if asset["state"] != "uploaded" or asset["digest"] != "sha256:" + sha:
            raise ValueError("GitHub asset mismatch: " + name)
        if name in names:
            hashes[name] = sha
    lines = (DIST / "SHA256SUMS.txt").read_text("ascii").splitlines()
    if len(lines) != 7 or set(lines) != {f"{sha}  {name}" for name, sha in hashes.items()}:
        raise ValueError("Incorrect SHA256SUMS.txt")
    return hashes[f"FlowLens-{tag[1:]}-windows-x64.zip"]


def latest():
    return json.loads(gh("api", f"repos/{REPO}/releases/latest"))["tag_name"]


def read_bucket():
    item = json.loads(gh("api", BUCKET + "?ref=main"))
    return item["sha"], json.loads(base64.b64decode(item["content"]))


def update_manifest(manifest, tag, sha):
    number = tag[1:]
    if version(manifest["version"]) > version(number):
        raise ValueError("Refusing Scoop downgrade")
    folder = f"FlowLens-{number}-windows-x64"
    url = f"https://github.com/{REPO}/releases/download/{tag}/{folder}.zip"
    arch = manifest["architecture"]["64bit"]
    if manifest["version"] == number and arch["hash"] != sha:
        raise ValueError("Refusing replacement of an existing version's hash")
    manifest["version"] = number
    arch.update(url=url, hash=sha, extract_dir=folder)


def sync(tag, sha):
    blob, manifest = read_bucket()
    before = json.dumps(manifest)
    update_manifest(manifest, tag, sha)
    arch = manifest["architecture"]["64bit"]
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "portable.zip"
        subprocess.run(["curl", "-fsSL", "--retry", "4", "--retry-all-errors",
                        "--max-time", "240", "-o", path, arch["url"]], check=True)
        if digest(path) != sha:
            raise ValueError("Public ZIP checksum mismatch")
        with zipfile.ZipFile(path) as archive:
            for entry in ("FlowLens.exe", "flowlens-core.exe", "flowlens-tun.exe",
                          "flutter_windows.dll", "data/app.so", "data/icudtl.dat"):
                if not archive.getinfo(arch["extract_dir"] + "/" + entry).file_size:
                    raise ValueError("Empty ZIP entry: " + entry)
    if latest() != tag:
        raise ValueError("Latest release changed, stopping Scoop sync")
    if before != json.dumps(manifest):
        content = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode()
        result = json.loads(gh("api", "-X", "PUT", BUCKET, "--input", "-", payload={
            "branch": "main", "sha": blob, "message": f"更新 FlowLens 至 {tag}",
            "content": base64.b64encode(content).decode()}))
        print(result["commit"]["html_url"])
    if read_bucket()[1] != manifest:
        raise ValueError("Remote Scoop verification failed")
    print("Verified Scoop", tag, sha)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    args = parser.parse_args()
    tag = args.tag
    if not tag.startswith("v"):
        parser.error("Expected vX.Y.Z")
    target = version(tag[1:])
    release = json.loads(gh("release", "view", tag, "--repo", REPO, "--json",
                            "tagName,isDraft,isPrerelease,assets"))
    sha = check_assets(release, tag)
    current = latest()
    if release["isDraft"]:
        if target <= version(current.removeprefix("v")):
            raise ValueError("Draft must be newer than " + current)
        read_bucket()  # Check private repository access before publishing.
        gh("release", "edit", tag, "--repo", REPO, "--draft=false", "--latest")
        print("Published", tag, flush=True)
        for _ in range(10):
            current = latest()
            if current == tag:
                break
            time.sleep(3)
    if current != tag:
        raise ValueError(f"Expected latest {tag}, got {current}")
    sync(tag, sha)


if __name__ == "__main__":
    main()
