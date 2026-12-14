package winservice

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"

	tun "github.com/metacubex/sing-tun"
	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
)

const maxRequest = 4096

var errProtocol = errors.New("TUN 服务参数或通信格式无效")

// No executable, filesystem path, interface name, gateway, DNS server, or
// outbound destination can be selected over the privileged channel.
type request struct {
	Version int            `json:"version"`
	MTU     uint32         `json:"mtu"`
	Exclude []netip.Prefix `json:"exclude"`
	// Omitted for dual stack, as in older clients. Older services reject
	// unknown fields instead of silently creating unwanted IPv6 routes.
	IPv4Only bool `json:"ipv4Only,omitempty"`
}

func parseRequest(raw []byte) (tun.Options, error) {
	var req request
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if len(raw) > maxRequest || dec.Decode(&req) != nil || dec.Decode(&struct{}{}) != io.EOF || req.Version != 1 ||
		req.MTU < 1280 || req.MTU > 9000 || len(req.Exclude) > 64 {
		return tun.Options{}, errProtocol
	}
	opts := tun.Options{Name: "FlowLens", AutoRoute: true, MTU: req.MTU,
		Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.22.44.1/30")}}
	if !req.IPv4Only {
		opts.Inet6Address = []netip.Prefix{netip.MustParsePrefix("fd42:7072::1/126")}
	}
	for _, p := range req.Exclude {
		if !p.IsValid() || p.Bits() == 0 || p.Addr().Is4In6() || p.Masked() != p {
			return tun.Options{}, errProtocol
		}
		if p.Addr().Is4() {
			opts.Inet4RouteExcludeAddress = append(opts.Inet4RouteExcludeAddress, p)
		} else if !req.IPv4Only {
			opts.Inet6RouteExcludeAddress = append(opts.Inet6RouteExcludeAddress, p)
		}
	}
	return opts, nil
}

func writeFrame(w io.Writer, p []byte) error {
	if len(p) == 0 || len(p) > 65535 {
		return errProtocol
	}
	buf := make([]byte, 2+len(p))
	binary.BigEndian.PutUint16(buf, uint16(len(p)))
	copy(buf[2:], p)
	n, err := w.Write(buf)
	if err == nil && n != len(buf) {
		return io.ErrShortWrite
	}
	return err
}

func readFrame(r io.Reader, b []byte) (int, error) {
	var head [2]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return 0, err
	}
	n := int(binary.BigEndian.Uint16(head[:]))
	if n == 0 || n > len(b) {
		return 0, errProtocol
	}
	return io.ReadFull(r, b[:n])
}

func ipFrame(packet []byte) bool {
	if len(packet) < 20 {
		return false
	}
	switch packet[0] >> 4 {
	case 4:
		h := int(packet[0]&15) * 4
		return h >= 20 && h <= len(packet) && int(binary.BigEndian.Uint16(packet[2:4])) == len(packet)
	case 6:
		return len(packet) >= 40 && int(binary.BigEndian.Uint16(packet[4:6]))+40 == len(packet)
	}
	return false
}

// Device is a userspace adapter for Mihomo. The OS closes the pipe if either
// process exits. Close also wakes any active reader immediately.
type Device struct {
	conn   net.Conn
	closed chan struct{}
	once   sync.Once
	mtu    uint32
}

func (d *Device) Done() <-chan struct{} { return d.closed }
func (d *Device) Close() error {
	d.once.Do(func() { _ = d.conn.Close(); close(d.closed) })
	return nil
}
func (d *Device) Read(p []byte) (int, error) {
	if len(p) > int(d.mtu) {
		p = p[:d.mtu]
	}
	n, err := readFrame(d.conn, p)
	if err != nil || !ipFrame(p[:n]) {
		d.Close()
		return 0, os.ErrClosed
	}
	return n, nil
}
func (d *Device) Write(p []byte) (int, error) {
	if len(p) > int(d.mtu) || !ipFrame(p) {
		return 0, errProtocol
	}
	if err := writeFrame(d.conn, p); err != nil {
		d.Close()
		return 0, os.ErrClosed
	}
	return len(p), nil
}

func encodeRequest(opts tun.Options) ([]byte, error) {
	if opts.StrictRoute {
		return nil, errors.New("严格路由需要以管理员身份运行 FlowLens，请先关闭严格路由或以管理员身份重启")
	}
	if opts.Name != "FlowLens" || !opts.AutoRoute || opts.FileDescriptor != 0 {
		return nil, errProtocol
	}
	req := request{Version: 1, MTU: opts.MTU, IPv4Only: len(opts.Inet6Address) == 0}
	req.Exclude = append(req.Exclude, opts.Inet4RouteExcludeAddress...)
	req.Exclude = append(req.Exclude, opts.Inet6RouteExcludeAddress...)
	b, err := json.Marshal(req)
	if err != nil {
		return nil, err
	}
	_, err = parseRequest(b)
	return b, err
}

func Connect(opts tun.Options) (*Device, error) {
	if _, err := trustedDirectory(clientBinary); err != nil {
		return nil, err
	}
	b, err := encodeRequest(opts)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	c, err := winio.DialPipeAccess(ctx, pipeName, windows.FILE_GENERIC_READ|windows.FILE_GENERIC_WRITE&^windows.FILE_APPEND_DATA)
	if err != nil {
		return nil, errors.New("无法连接 FlowLens TUN 服务。请确认服务已为当前安装账户启用")
	}
	if err := verifyServer(c); err != nil {
		c.Close()
		return nil, err
	}
	return openDevice(c, b, opts.MTU)
}

func openDevice(c net.Conn, b []byte, mtu uint32) (*Device, error) {
	ready := false
	defer func() {
		if !ready {
			c.Close()
		}
	}()
	if err := c.SetDeadline(time.Now().Add(20 * time.Second)); err != nil {
		return nil, err
	}
	if err := writeFrame(c, b); err != nil {
		return nil, err
	}
	var response [1]byte
	if _, err := io.ReadFull(c, response[:]); err != nil {
		return nil, errors.New("未收到虚拟网卡响应，请检查权限和 FlowLens 版本")
	}
	if response[0] != 1 {
		return nil, errors.New("服务创建虚拟网卡失败，请检查是否有其他 TUN 占用")
	}
	if err := c.SetDeadline(time.Time{}); err != nil {
		return nil, err
	}
	ready = true
	return &Device{conn: c, closed: make(chan struct{}), mtu: mtu}, nil
}

type deviceFactory func(tun.Options) (tun.Tun, error)

func handleDevice(conn net.Conn, open deviceFactory) {
	defer conn.Close()
	if conn.SetDeadline(time.Now().Add(10*time.Second)) != nil {
		return
	}
	var raw [maxRequest]byte
	n, err := readFrame(conn, raw[:])
	if err != nil {
		return
	}
	opts, err := parseRequest(raw[:n])
	if err != nil {
		return
	}
	device, err := open(opts)
	if err != nil {
		_, _ = conn.Write([]byte{0})
		return
	}
	if _, err = conn.Write([]byte{1}); err != nil || conn.SetDeadline(time.Time{}) != nil {
		device.Close()
		return
	}
	bridge(conn, device, opts.MTU)
}

// Either endpoint exiting ends the session. No active user process means no
// adapter or routes, even if the Windows service itself stays running.
func bridge(conn net.Conn, device tun.Tun, mtu uint32) {
	done := make(chan struct{}, 2)
	go func() {
		defer func() { done <- struct{}{} }()
		b := make([]byte, mtu)
		for {
			n, err := readFrame(conn, b)
			if err != nil || !ipFrame(b[:n]) {
				return
			}
			// Wintun indicates ring congestion by dropping a packet (0, nil).
			if n2, err := device.Write(b[:n]); err != nil || (n2 != n && n2 != 0) {
				return
			}
		}
	}()
	go func() {
		defer func() { done <- struct{}{} }()
		b := make([]byte, 65535)
		for {
			n, err := device.Read(b)
			if err != nil {
				return
			}
			if n > int(mtu) || !ipFrame(b[:n]) {
				continue
			}
			if conn.SetWriteDeadline(time.Now().Add(15*time.Second)) != nil || writeFrame(conn, b[:n]) != nil {
				return
			}
		}
	}()
	<-done
	_ = conn.Close()
	_ = device.Close()
	<-done
}
