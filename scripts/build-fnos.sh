#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
[[ $(uname -sm) == "Linux x86_64" ]] || exit 1
version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+[0-9]+\r?$/\1/p' client/pubspec.yaml)
[[ -n "$version" ]] && grep -Fqx "const Version = \"$version\"" engine/version.go || exit 1
mkdir -p build dist
fnpack=$(command -v "${FNPACK:-fnpack}") || { echo "Install fnpack or set FNPACK" >&2; exit 1; }
fnpack=$(realpath "$fnpack")
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
pkg="$stage/flowlens"
mkdir -p "$pkg"/{app/ui/images,config,cmd}
case "$#" in
  0)
    pwsh -NoProfile -File scripts/prepare.ps1
    (cd client && flutter pub get --enforce-lockfile && flutter build web --release --no-pub --no-web-resources-cdn --no-wasm-dry-run)
    export GOOS=linux GOARCH=amd64 CGO_ENABLED=0 GOTOOLCHAIN=go1.27.3
    go build -mod=readonly -tags=fnos,with_gvisor -trimpath -ldflags '-s -w' -o build/flowlens-fnos ./cmd/flowlens-fnos
    binary=build/flowlens-fnos ;;
  2) [[ "$1" == --binary ]] || exit 2; binary=$2 ;;
  *) exit 2 ;;
esac
[[ $(od -An -tx1 -N5 "$binary" | tr -d ' ') == 7f454c4602 && $(od -An -tu2 -j18 -N2 "$binary" | tr -d ' ') == 62 ]]
# cmd is managed by root. Never grant capabilities to a binary in the
# application-writable web/socket directory.
install -m755 "$binary" "$pkg/cmd/flowlens-fnos"
web="$pkg/app/web"
mkdir -p "$web/assets"
python3 - "$version" <<'PY'
import json, sys
with open('client/build/web/version.json') as f:
    if json.load(f)['version'] != sys.argv[1]:
        raise SystemExit('Flutter web version does not match')
PY
cp -r client/build/web/{assets,canvaskit,index.html,flutter_bootstrap.js,main.dart.js,version.json} "$web/"
# Bundle Chinese glyphs for offline use. Verify the font and its license.
font_dir=build/fnos-font
mkdir -p "$font_dir"
font_asset() {
  local dest="$font_dir/$1"
  if [[ ! -f "$dest" ]]; then
    curl -fLsS --retry 3 "https://raw.githubusercontent.com/google/fonts/main/ofl/notosanssc/$2" -o "$stage/$1"
    echo "$3  $stage/$1" | sha256sum -c -
    cp "$stage/$1" "$dest"
  fi
  echo "$3  $dest" | sha256sum -c -
  cp "$dest" "$web/assets/"
}
font_asset NotoSansSC.ttf 'NotoSansSC%5Bwght%5D.ttf' a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da
font_asset OFL.txt OFL.txt 1c05c68c34f9708415aada51f17e1b0092d2cea709bf4a94cd38114f9e73d7d9
python3 scripts/fnos/assets.py "$web" "$version"
cp -r LICENSE LICENSES NOTICE.md "$pkg/app/"
install -m755 scripts/fnos/main.sh "$pkg/cmd/main"
cp scripts/fnos/config.json "$pkg/app/ui/config"
for phase in install uninstall upgrade config; do
  for hook in init callback; do
    script="$pkg/cmd/${phase}_$hook"
    printf '#!/bin/bash\nexit 0\n' > "$script"
    chmod 755 "$script"
  done
done
echo '{"defaults":{"run-as":"root"},"username":"flowlens","groupname":"flowlens"}' > "$pkg/config/privilege"
echo '{}' > "$pkg/config/resource"
cat > "$pkg/manifest" <<EOF
appname = flowlens
version = $version
display_name = FlowLens
desc = FlowLens 网络与抓包工作台，支持代理、订阅、节点、分流、流量分析、HTTPS 调试、断点与重放。仅限管理员。
platform = x86
source = thirdparty
maintainer = w89588
distributor = w89588
desktop_uidir = ui
desktop_applaunchname = flowlens.Application
EOF
# Reuse the original PNG frames in the project's multi-size icon.
python3 - "$pkg/app/ui/images" <<'PY'
import pathlib, struct, sys
ico = pathlib.Path('client/windows/runner/resources/app_icon.ico').read_bytes()
for i in range(struct.unpack_from('<H', ico, 4)[0]):
    width, length, offset = struct.unpack_from('<B7xII', ico, 6 + 16*i)
    size = width or 256
    if size in (64, 256):
        png = ico[offset:offset+length]
        assert png.startswith(b'\x89PNG') and struct.unpack_from('>II', png, 16) == (size, size)
        (pathlib.Path(sys.argv[1]) / f'icon_{size}.png').write_bytes(png)
PY
cp "$pkg/app/ui/images/icon_64.png" "$pkg/ICON.PNG"
cp "$pkg/app/ui/images/icon_256.png" "$pkg/ICON_256.PNG"
# Keep unsigned builds out of the public release manifest.
args=(--nosign)
suffix=unsigned
if [[ ${FNOS_SIGN:-0} == 1 ]]; then
  args=()
  suffix=signed
fi
(cd "$pkg" && "$fnpack" build "${args[@]}")
name="FlowLens-$version-fnos-x64-$suffix.fpk"
cp "$pkg/flowlens.fpk" "$root/dist/$name"
(cd "$root/dist" && sha256sum "$name" | tee "$name.sha256")
