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
[[ $("${http[@]}" -H 'X-Trim-Isadmin: false' -o /dev/null -w '%{http_code}' "$url/api") == 403 ]]
http+=(-H 'X-Trim-Isadmin: true')
"${http[@]}" -f "$url" | grep -q 'FlowLens'
[[ $("${http[@]}" -d '{}' -o /dev/null -w '%{http_code}' "$url/api") == 403 ]]
post() { "${http[@]}" -f -H 'X-FlowLens: 1' -H 'Content-Type: application/json' -d "$1" "$url/api"; }
post '{"action":"apply","yaml":"mode: direct\nrules:\n  - MATCH,DIRECT\n"}'
cmd/main stop
if cmd/main status; then exit 1; else [[ $? == 3 ]]; fi
cmd/main start
"${http[@]}" -f "$url/api" | tee status
grep -qi '"mode":"direct"' status
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
post "{\"action\":\"start\",\"port\":$port}"
"${http[@]}" -f "$url/api" | grep -q '"lan":false'
python3 - "$port" <<'PY'
import http.server, threading, subprocess, sys
with http.server.HTTPServer(('127.0.0.1',0),http.server.SimpleHTTPRequestHandler) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    for scheme in ['http', 'socks5']:
        response = subprocess.check_output(['curl','-fsS','--max-time','8','--noproxy','','-x',scheme+'://127.0.0.1:'+sys.argv[1],f'http://127.0.0.1:{server.server_port}/status'])
        assert response == open('status','rb').read()
    server.shutdown()
PY
post '{"action":"stop"}'
"${http[@]}" -f "$url/api" | grep -q '"port":0'
echo 'FPK smoke test passed'
