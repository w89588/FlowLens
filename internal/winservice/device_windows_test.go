package winservice

import (
	"bytes"
	"io"
	"net"
	"net/netip"
	"os"
	"strings"
	"syscall"
	"testing"
	"time"

	tun "github.com/metacubex/sing-tun"
)

const account = "S-1-5-21-123-456-789-1001"

func TestTunBrokerIdentity(t *testing.T) {
	const exe = testService
	cmd := syscall.EscapeArg(exe) + " serve " + account
	if !isOurService(cmd, exe) {
		t.Fatal("did not recognise registered executable")
	}
	for _, value := range []string{cmd + " extra", strings.Replace(cmd, "FlowLens", "Other", 1), "other.exe serve " + account, strings.Replace(cmd, account, "S-1-5-18", 1)} {
		if isOurService(value, exe) {
			t.Fatal("accepted unrelated registration")
		}
	}
	acl, err := pipeACL(account)
	if err != nil || !strings.Contains(acl, account) || !strings.Contains(acl, "(D;;GA;;;NU)") || strings.Contains(acl, ";;;WD") {
		t.Fatal("bad pipe permissions")
	}
	for _, sid := range []string{"", "S-1-5-18", "S-1-5-32-544", "S-1-1-0", "S-1-5-21-123", "S-1-12-1-12", account + ")(A;;GA;;;WD"} {
		if _, err := pipeACL(sid); err == nil {
			t.Fatal("unsafe trustee")
		}
	}
}

func TestTunBrokerRequests(t *testing.T) {
	opts, err := parseRequest([]byte(`{"version":1,"mtu":1420,"exclude":["192.168.0.0/16","fc00::/7"]}`))
	if err != nil || !opts.AutoRoute || opts.Name != "FlowLens" || opts.MTU != 1420 || len(opts.Inet4RouteExcludeAddress) != 1 ||
		len(opts.Inet6RouteExcludeAddress) != 1 || len(opts.Inet6Address) != 1 || opts.StrictRoute || opts.FileDescriptor != 0 || opts.Inet4Address[0].String() != "172.22.44.1/30" {
		t.Fatal("unexpected tun options", err)
	}
	for _, bad := range []string{
		`{"version":1,"mtu":1420,"exec":"example.exe"}`, `{"version":1,"mtu":1420,"path":"config"}`, `{"version":1,"mtu":1420,"dns":"1.2.3.4"}`,
		`{"version":1,"mtu":1420,"name":"other"}`, `{"version":1,"mtu":1279}`, `{"version":2,"mtu":1500}`,
		`{"version":1,"mtu":1500,"exclude":["0.0.0.0/0"]}`, `{"version":1,"mtu":1500,"exclude":["::/0"]}`,
		`{"version":1,"mtu":1500,"exclude":["192.168.1.0/16"]}`, `{"version":1,"mtu":9001}`,
		`{"version":1,"mtu":1500,"ipv4Only":true,"exclude":["::/0"]}`, `{"version":1,"mtu":1500,"ipv4Only":"true"}`,
		`{"version":1,"mtu":1500}{}`, strings.Repeat(" ", maxRequest+1),
	} {
		if _, err := parseRequest([]byte(bad)); err == nil {
			t.Fatal("invalid option accepted")
		}
	}
}

func TestTunBrokerAddressFamilies(t *testing.T) {
	for _, ipv6 := range []bool{false, true} {
		opts := tun.Options{Name: "FlowLens", AutoRoute: true, MTU: 1420,
			Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.22.44.1/30")}}
		if ipv6 {
			opts.Inet6Address = []netip.Prefix{netip.MustParsePrefix("fd42:7072::1/126")}
		}
		b, err := encodeRequest(opts)
		if err != nil || bytes.Contains(b, []byte("ipv4Only")) == ipv6 {
			t.Fatal("incompatible service request", string(b), err)
		}
		device, err := parseRequest(b)
		if err != nil || (len(device.Inet6Address) > 0) != ipv6 {
			t.Fatal("wrong adapter addresses", device, err)
		}
		routes, err := device.BuildAutoRouteRanges(false)
		if err != nil || len(routes) == 0 || routes[0].String() != "0.0.0.0/0" ||
			(ipv6 && (len(routes) != 2 || routes[1].String() != "::/0")) || (!ipv6 && len(routes) != 1) {
			t.Fatal("unexpected Windows routes", routes, err)
		}
		dns, err := device.Inet6DNSAddress()
		if err != nil || (len(dns) > 0) != ipv6 {
			t.Fatal("unexpected IPv6 DNS servers", dns, err)
		}
	}
	device, err := parseRequest([]byte(`{"version":1,"mtu":1420,"ipv4Only":true,"exclude":["10.0.0.0/8","fc00::/7"]}`))
	if err != nil || len(device.Inet6RouteExcludeAddress) != 0 || len(device.Inet4RouteExcludeAddress) != 1 {
		t.Fatal("wrong service exclusions", err)
	}
}

func TestTunBrokerFrames(t *testing.T) {
	var b bytes.Buffer
	if writeFrame(&b, nil) == nil || writeFrame(&b, make([]byte, 65536)) == nil {
		t.Fatal("frame limit not enforced")
	}
	if _, err := readFrame(bytes.NewBuffer([]byte{1, 1}), make([]byte, 10)); err == nil {
		t.Fatal("oversize frame")
	}
	v4 := make([]byte, 20)
	v4[0], v4[3] = 0x45, 20
	v6 := make([]byte, 48)
	v6[0], v6[5] = 0x60, 8
	if !ipFrame(v4) || !ipFrame(v6) || ipFrame(v4[:19]) || ipFrame(v6[:45]) || ipFrame(make([]byte, 50)) {
		t.Fatal("bad protocol validation")
	}
	for _, raw := range [][]byte{v4, v6} {
		if err := writeFrame(&b, raw); err != nil {
			t.Fatal(err)
		}
		dst := make([]byte, 100)
		n, err := readFrame(&b, dst)
		if err != nil || !bytes.Equal(dst[:n], raw) {
			t.Fatal("frame corrupted")
		}
	}
}

func TestTunBrokerLifetime(t *testing.T) {
	// Test both directions and cleanup entirely in memory. Neither the Windows
	// Service Manager nor an actual network device is required.
	user, system := net.Pipe()
	adapter, stack := net.Pipe()
	defer user.Close()
	defer adapter.Close()
	defer stack.Close()
	deadline := time.Now().Add(3 * time.Second)
	for _, c := range []net.Conn{user, adapter, stack} {
		c.SetDeadline(deadline)
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		handleDevice(system, func(tun.Options) (tun.Tun, error) { return adapter, nil })
	}()
	if err := writeFrame(user, []byte(`{"version":1,"mtu":1500}`)); err != nil {
		t.Fatal(err)
	}
	var ok [1]byte
	if _, err := io.ReadFull(user, ok[:]); err != nil || ok[0] != 1 {
		t.Fatal(err)
	}
	device := &Device{conn: user, closed: make(chan struct{}), mtu: 1500}
	raw := make([]byte, 20)
	raw[0], raw[3] = 0x45, 20
	if _, err := device.Write(raw); err != nil {
		t.Fatal(err)
	}
	dst := make([]byte, 30)
	if n, err := stack.Read(dst); err != nil || !bytes.Equal(raw, dst[:n]) {
		t.Fatal("downstream", err)
	}
	if _, err := stack.Write(raw); err != nil {
		t.Fatal(err)
	}
	if n, err := device.Read(dst); err != nil || !bytes.Equal(raw, dst[:n]) {
		t.Fatal("upstream", err)
	}
	device.Close()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("service failed to release adapter")
	}
	if _, err := stack.Read(dst); err != io.EOF && err != os.ErrClosed {
		t.Fatal("adapter retained", err)
	}
}

func TestTunBrokerRejectsUnknownCommands(t *testing.T) {
	user, system := net.Pipe()
	defer user.Close()
	user.SetDeadline(time.Now().Add(2 * time.Second))
	done := make(chan struct{})
	go func() {
		defer close(done)
		handleDevice(system, func(tun.Options) (tun.Tun, error) {
			t.Error("opened adapter for unknown request")
			return nil, os.ErrInvalid
		})
	}()
	if err := writeFrame(user, []byte(`{"version":1,"mtu":1500,"config":"other"}`)); err != nil {
		t.Fatal(err)
	}
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("command did not terminate")
	}
}
