#!/usr/bin/env bash
# Run only in disposable mount and network namespaces. No host routes or users change.
set -euo pipefail
archive=$(realpath "$1")
exec unshare --mount --net --propagation private bash -seu -- "$archive" <<'TEST'
set -o pipefail
mount -t tmpfs -o suid,exec tmpfs /run
t=$(mktemp -d /run/test.XXXXXXXX)
trap 'cmd/main stop || true' EXIT
cd "$t"
chmod 755 .
tar xf "$1"
mkdir target data
tar xf app.tgz -C target
ln -s "$t/data" var
export TRIM_APPDEST="$t/target" TRIM_PKGVAR="$t/var"
grep -q '"run-as":"root"' config/privilege
if ! id flowlens 2>/dev/null; then
    cp /etc/passwd passwd
    cp /etc/group group
    echo 'flowlens:x:58969:58964::/nonexistent:/bin/false' >>passwd
    echo 'flowlens:x:58964:' >>group
    mount --bind passwd /etc/passwd
    mount --bind group /etc/group
fi
# Reproduce the ownership reset seen when upgrading from package to root.
mkdir -p data/FlowLens/plugins/example
touch data/service.log data/FlowLens/plugins/example/state.json
echo true >data/FlowLens/lan.json
chmod -R 700 data
touch outside shared
ln -s "$t/outside" data/FlowLens/link
ln shared data/FlowLens/hardlink
ip link set lo up
for nic in uplink NodeBabyLink docker0; do
    ip link add "$nic" type dummy
    ip link set "$nic" up
done
ip addr add 10.31.1.98/16 dev uplink
ip addr add 10.222.222.1/24 dev NodeBabyLink
ip addr add 172.22.0.1/16 dev docker0
ip route add default via 10.31.0.1 dev uplink
ip -6 addr add 2001:db8:1::1/64 dev uplink nodad
ip -6 route add default dev uplink
cmd/main start || { cat data/service.log; exit 1; }
test "$(stat -c %u outside)" = 0
test "$(stat -c %u shared)" = 0
test "$(stat -c %U data/service.log)" = flowlens
test "$(stat -c %U data/FlowLens/plugins/example/state.json)" = flowlens
test "$(cat data/FlowLens/lan.json)" = true
pid=$(cat /run/flowlens-fnos.pid)
grep -E '^(Uid|CapEff|CapAmb)' /proc/"$pid"/status
test "$(awk '/^Uid:/{print $2}' /proc/"$pid"/status)" = "$(id -u flowlens)"
grep -Eq '^CapEff:[[:space:]]+0000000000001000$' /proc/"$pid"/status
post() {
    curl --noproxy '*' --unix-socket target/app.sock -fsS -H 'X-Trim-Userid: 1000' -H 'X-Trim-Isadmin: true' -H 'X-FlowLens: 1' -H 'Content-Type: application/json' -d "$2" "http://localhost/app/flowlens/rpc/flowlens/$1" | tee /dev/stderr | grep -q '"success":true'
}
post start '{"port":17891}'
post tun '{"enabled":true}' || { tail -10 data/service.log; exit 1; }
ip rule
route() { ip route get "$@" | tee /dev/stderr; }
route 1.1.1.1 uid 1000 | grep 'dev FlowLens'
route 1.1.1.1 uid 0 | grep 'dev uplink'
for port in 22 5666 5667; do
    route 1.1.1.1 ipproto tcp sport "$port" uid 1000 | grep 'dev uplink'
done
route 1.1.1.1 uid "$(id -u flowlens)" | grep 'dev uplink'
route 192.168.33.1 uid 1000 | grep 'dev uplink'
route 10.31.0.1 uid 1000 | grep 'dev uplink'
route 10.222.222.2 uid 1000 | grep 'dev NodeBabyLink'
route 172.22.44.2 uid 1000 | grep 'dev docker0'
route 1.1.1.1 from 10.222.222.2 iif NodeBabyLink | grep 'dev uplink'
ip -6 route get 2001:db8:1::2 uid 1000 | grep 'dev uplink'
post tun '{"enabled":false}'
route 1.1.1.1 uid 1000 | grep 'dev uplink'
cmd/main stop
echo 'fnOS TUN isolation test passed'
TEST
