//go:build with_gvisor

package winservice

import (
	"sync"

	"github.com/metacubex/gvisor/pkg/buffer"
	"github.com/metacubex/gvisor/pkg/tcpip"
	"github.com/metacubex/gvisor/pkg/tcpip/header"
	"github.com/metacubex/gvisor/pkg/tcpip/link/channel"
	"github.com/metacubex/gvisor/pkg/tcpip/stack"
	tun "github.com/metacubex/sing-tun"
)

// Both mixed and gVisor stacks require GVisorTun, even though mixed reads
// packets through io.Reader and never calls NewEndpoint.
var _ tun.GVisorTun = (*Device)(nil)

func (d *Device) WritePacket(pkt *stack.PacketBuffer) (int, error) {
	if pkt.Size() > int(d.mtu) {
		return 0, errProtocol
	}
	v := pkt.ToView()
	defer v.Release()
	return d.Write(v.AsSlice())
}

type pipeEndpoint struct {
	*channel.Endpoint
	device *Device
	start  sync.Once
}

func (d *Device) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	ep := channel.New(0, d.mtu, "")
	ep.LinkEPCapabilities = stack.CapabilityRXChecksumOffload
	return &pipeEndpoint{Endpoint: ep, device: d}, stack.NICOptions{}, nil
}

func (e *pipeEndpoint) Attach(dispatcher stack.NetworkDispatcher) {
	e.Endpoint.Attach(dispatcher)
	if dispatcher != nil {
		e.start.Do(func() { go e.receive() })
	}
}

func (e *pipeEndpoint) receive() {
	p := make([]byte, e.device.mtu)
	for {
		n, err := e.device.Read(p)
		if err != nil {
			return
		}
		protocol := header.IPv4ProtocolNumber
		if p[0]>>4 == 6 {
			protocol = header.IPv6ProtocolNumber
		}
		pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(p[:n]), IsForwardedPacket: true})
		e.InjectInbound(protocol, pkt)
		pkt.DecRef()
	}
}

func (e *pipeEndpoint) WritePackets(list stack.PacketBufferList) (int, tcpip.Error) {
	n := 0
	for _, pkt := range list.AsSlice() {
		if _, err := e.device.WritePacket(pkt); err != nil {
			return n, &tcpip.ErrAborted{}
		}
		n++
	}
	return n, nil
}
