#!/usr/bin/env bash
# Test a built FPK as an unprivileged Linux user without installing it.
set -euo pipefail
archive=$(realpath "$1")
work=$(mktemp -d)
cd "$work"
export TRIM_APPDEST="$work/target" TRIM_PKGVAR="$work/data"
mkdir target data
tar xf "$archive"
tar xf app.tgz -C target
trap 'cmd/main stop || true; rm -rf -- "$work"' EXIT
cmd/main start || { cat data/service.log; exit 1; }
cmd/main status
url=http://localhost/app/flowlens
http=(curl -sS --noproxy '*' --unix-socket target/app.sock)
[[ $("${http[@]}" -o /dev/null -w '%{http_code}' "$url") == 403 ]]
http+=(-H 'X-Trim-Userid: 1000')
[[ $("${http[@]}" -H 'X-Trim-Isadmin: false' -o /dev/null -w '%{http_code}' "$url/rpc/flowlens/status") == 403 ]]
http+=(-H 'X-Trim-Isadmin: true')
version=$(awk '$1=="version" {print $3}' manifest)
[[ -n "$version" ]]
"${http[@]}" -fD headers "$url" -o page
grep -Fiq 'Cache-Control: no-store' headers
grep -Fq "<base href=\"/app/flowlens/v$version/\">" page
for asset in main.dart.js canvaskit/chromium/canvaskit.wasm assets/NotoSansSC.ttf; do
    "${http[@]}" -fD headers --compressed -H 'Accept-Encoding: gzip' "$url/v$version/$asset" -o decoded
    grep -Fiq 'Content-Encoding: gzip' headers
    grep -Fiq 'Cache-Control: private, max-age=31536000, immutable' headers
    cmp "target/web/$asset" decoded
done
"${http[@]}" -fD headers -H 'Accept-Encoding: gzip;q=0' "$url/v$version/main.dart.js" -o decoded
cmp target/web/main.dart.js decoded
[[ $("${http[@]}" -o /dev/null -w '%{http_code}' "$url/v0.0.0/main.dart.js") == 404 ]]
[[ $("${http[@]}" -d '{}' -o /dev/null -w '%{http_code}' "$url/rpc/flowlens/status") == 403 ]]
http+=(-H 'X-FlowLens: 1')
post() { "${http[@]}" -f -H 'Content-Type: application/json' -d "$2" "$url/rpc/flowlens/$1"; }
post profile '{"profile":{"yaml":"mode: direct\nrules:\n  - MATCH,DIRECT\n"}}'
cmd/main stop
if cmd/main status; then exit 1; else [[ $? == 3 ]]; fi
cmd/main start
"${http[@]}" -fD headers "$url/rpc/flowlens/status" | tee status
grep -Fiq 'Cache-Control: no-store' headers
grep -qi '"mode":"direct"' status
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
post port "{\"port\":$port}"
post startup '{"enabled":true}'
post start "{\"port\":$port}"
"${http[@]}" -f "$url/rpc/flowlens/status" | grep -q '"lan":false'
post capture '{"capture":{"mode":"all"}}'
python3 - "$port" <<'PY'
import http.server, threading, subprocess, sys
with http.server.HTTPServer(('127.0.0.1',0),http.server.SimpleHTTPRequestHandler) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    for scheme in ['http', 'socks5']:
        response = subprocess.check_output(['curl','-fsS','--max-time','8','--noproxy','','-x',scheme+'://127.0.0.1:'+sys.argv[1],f'http://127.0.0.1:{server.server_port}/status'])
        assert response == open('status','rb').read()
    server.shutdown()
PY
"${http[@]}" -f "$url/rpc/api/sessions" > sessions.json
python3 -c "import json; assert any('/status' in str(s) for s in json.load(open('sessions.json'))['data'])"
post capture '{"capture":{"mode":"off"}}'
post mcp '{"enabled":true}' | grep -q '"enabled":true'
post mcp '{"enabled":false}' | grep -q '"enabled":false'
"${http[@]}" -fN --max-time 1 "$url/rpc/flowlens/changes" > changes 2>/dev/null || [[ $? == 28 ]]
grep -q '"kind":"ready"' changes
cmd/main stop
cmd/main start
"${http[@]}" -f "$url/rpc/flowlens/status" | grep -q "\"port\":$port"
post stop '{}'
cmd/main stop
cmd/main start
"${http[@]}" -f "$url/rpc/flowlens/status" | grep -q '"port":0'
echo 'FPK smoke test passed'
