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
    export GOOS=linux GOARCH=amd64 CGO_ENABLED=0 GOTOOLCHAIN=go1.27.3
    go build -mod=readonly -tags=fnos,with_gvisor -trimpath -ldflags '-s -w' -o build/flowlens-fnos ./cmd/flowlens-fnos
    binary=build/flowlens-fnos ;;
  2) [[ "$1" == --binary ]] || exit 2; binary=$2 ;;
  *) exit 2 ;;
esac
[[ $(od -An -tx1 -N5 "$binary" | tr -d ' ') == 7f454c4602 && $(od -An -tu2 -j18 -N2 "$binary" | tr -d ' ') == 62 ]]
install -m755 "$binary" "$pkg/app/flowlens-fnos"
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
echo '{"defaults":{"run-as":"package"}}' > "$pkg/config/privilege"
echo '{}' > "$pkg/config/resource"
cat > "$pkg/manifest" <<EOF
appname = flowlens
version = $version
display_name = FlowLens
desc = 通过飞牛统一网关管理 HTTP 和 SOCKS5 代理、导入 Clash YAML、查看实时流量。仅限管理员。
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
