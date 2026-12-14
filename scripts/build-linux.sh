#!/usr/bin/env bash
# Native Linux builds prepare the same pinned modules as the Windows build.
# --core also lets release builders compile the Go process on a separate host.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
[[ "$(uname -sm)" == "Linux x86_64" ]] || { echo 'Requires Linux x86_64' >&2; exit 1; }
version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\r?$/\1/p' client/pubspec.yaml)
[[ -n "$version" ]] && grep -Fqx "const Version = \"$version\"" engine/version.go || {
  echo 'Check client/pubspec.yaml and engine/version.go' >&2; exit 1;
}
name="FlowLens-$version-linux-x64"
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true GOTOOLCHAIN=go1.27.3 CGO_ENABLED=0
mkdir -p dist build
case "$#" in
  0)
    pwsh -NoProfile -File scripts/prepare.ps1
    go vet -mod=readonly -tags=with_gvisor ./...
    go test -mod=readonly -tags=with_gvisor -count=1 -timeout=120s ./...
    go build -mod=readonly -tags=with_gvisor -trimpath -ldflags '-s -w' -o build/flowlens-core ./cmd/flowlens
    core="$root/build/flowlens-core"
    ;;
  2)
    [[ "$1" == "--core" ]] || exit 2
    core=$(realpath "$2")
    ;;
  *) echo 'Usage: bash scripts/build-linux.sh [--core /path/to/flowlens-core]' >&2; exit 2 ;;
esac
stage=$(mktemp -d "$root/build/linux.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
out="$stage/$name"
mkdir -p "$out/docs/images"
install -m755 "$core" "$out/flowlens-core"
(
  cd client
  flutter pub get --enforce-lockfile
  flutter analyze --no-pub
  flutter test --no-pub -r expanded
  flutter build linux --release --no-pub
  cp -a build/linux/x64/release/bundle/. "$out/"
  FLOWLENS_RELEASE_DIR="$out" flutter test --no-pub test/integration_test.dart --plain-name 'Packaged Linux core'
)
test -x "$out/flowlens"
cp -a LICENSE LICENSES NOTICE.md README.md README_EN.md CONTRIBUTING.md "$out/"
cp docs/images/{logo,dashboard,capture,topology,traffic,health}.png "$out/docs/images/"
tar --owner=0 --group=0 --numeric-owner -C "$stage" -czf "dist/$name.tar.gz" "$name"
sha256sum "dist/$name.tar.gz"
