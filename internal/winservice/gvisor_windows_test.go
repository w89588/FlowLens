//go:build with_gvisor

package winservice

import (
	"bytes"
	"context"
	"net"
	"testing"
	"time"

	"github.com/metacubex/gvisor/pkg/buffer"
	"github.com/metacubex/gvisor/pkg/tcpip"
	"github.com/metacubex/gvisor/pkg/tcpip/header"
	"github.com/metacubex/gvisor/pkg/tcpip/stack"
	tun "github.com/metacubex/sing-tun"
)

type dispatcher chan tcpip.NetworkProtocolNumber

func (d dispatcher) DeliverLinkPacket(tcpip.NetworkProtocolNumber, *stack.PacketBuffer) {}
func (d dispatcher) DeliverNetworkPacket(p tcpip.NetworkProtocolNumber, _ *stack.PacketBuffer) {
	d <- p
}

func TestTunBrokerStackCompatibility(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	a.SetDeadline(time.Now().Add(3 * time.Second))
	b.SetDeadline(time.Now().Add(3 * time.Second))
	dev := &Device{mtu: 1500, conn: a, closed: make(chan struct{})}
	defer dev.Close()
	// Construct the real sing-tun wrappers but never call Start or create an adapter.
	for _, raw := range []string{`{"version":1,"mtu":1500}`, `{"version":1,"mtu":1500,"ipv4Only":true}`} {
		opts, err := parseRequest([]byte(raw))
		if err != nil {
			t.Fatal(err)
		}
		options := tun.StackOptions{Context: context.Background(), Tun: dev, TunOptions: opts}
		if _, err := tun.NewMixed(options); err != nil {
			t.Fatal(err)
		}
		if _, err := tun.NewGVisor(options); err != nil {
			t.Fatal(err)
		}
	}
	ep, _, err := dev.NewEndpoint()
	if err != nil {
		t.Fatal(err)
	}
	defer ep.Close()
	d := make(dispatcher, 1)
	ep.Attach(d)
	defer ep.Attach(nil)
	raw := make([]byte, 20)
	raw[0], raw[3] = 0x45, 20
	if err := writeFrame(b, raw); err != nil {
		t.Fatal(err)
	}
	select {
	case p := <-d:
		if p != header.IPv4ProtocolNumber {
			t.Fatal("wrong protocol")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("gVisor receive timed out")
	}
	done := make(chan bool, 1)
	go func() {
		var list stack.PacketBufferList
		list.PushBack(stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(raw)}))
		defer list.Reset()
		n, err := ep.WritePackets(list)
		done <- n == 1 && err == nil
	}()
	buf := make([]byte, 50)
	if n, err := readFrame(b, buf); err != nil || !bytes.Equal(raw, buf[:n]) || !<-done {
		t.Fatal("gVisor send failed", err)
	}
}
