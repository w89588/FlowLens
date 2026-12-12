package engine

import (
	"slices"
	"strings"
	"testing"
)

func TestAndroidNetworkSnapshot(t *testing.T) {
	ips, err := parseLocalIPs("10.0.2.16 127.0.0.1 169.254.0.1 ::1 fe80::a 0.0.0.0 192.168.1.3 172.16.4.5 10.0.2.16 100.64.2.3 198.18.0.1 8.8.8.8 fd00::1")
	if err != nil {
		t.Fatal(err)
	}
	if got := privateLANAddresses(ips); !slices.Equal(got, []string{"10.0.2.16", "192.168.1.3", "172.16.4.5"}) {
		t.Fatalf("unexpected pairing addresses %v", got)
	}
	if empty, err := parseLocalIPs(""); err != nil || len(privateLANAddresses(empty)) != 0 {
		t.Fatal("offline snapshot")
	}
	for _, bad := range []string{"denied", "unavailable", "10.0.2.1 bad", "::ffff:192.168.0.1", "fe80::1%tun0", "10.1.2.3:80"} {
		if ips, err := parseLocalIPs(bad); err == nil || len(ips) > 0 || strings.Contains(err.Error(), bad) {
			t.Fatalf("accepted or leaked invalid data %s", bad)
		}
	}
}
func TestPairRejectsUnselectedOrNonLANAddress(t *testing.T) {
	e := &Engine{}
	defer e.closePairing()
	for _, host := range []string{"", "127.0.0.1", "::1", "0.0.0.0", "198.51.100.1", "example.invalid", "10.0.0.1:80"} {
		if _, err := e.pair(true, true, host, false); err == nil || e.pairing.active.Load() || e.pairPort.Load() != 0 {
			t.Fatalf("bound %q", host)
		}
	}
}
func TestNodeLabels(t *testing.T) {
	if nodeStatKey("HK/01 #2") != "HK/01 #2" || nodeStatKey("https://example.test/abc") != "其他" || nodeStatKey("u:p@a") != "其他" {
		t.Fatal("node label filtering")
	}
}
