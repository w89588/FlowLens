package engine

import (
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"slices"
	"strings"
	"unsafe"

	"github.com/mintfog/sniffy/flowlens/internal/winservice"
	"golang.org/x/sys/windows"
)

// Read only the local IPv4 listener tables, never connect to or bind an
// endpoint. Do not expose other listeners, PIDs, PAC addresses or proxy URLs.
func portInUse(port int, tcp bool) (bool, error) {
	const listenTable = 3 // TCP_TABLE_OWNER_PID_LISTENER
	const udpTable = 1    // UDP_TABLE_OWNER_PID
	name, class, width, addr := "GetExtendedUdpTable", udpTable, 12, 0
	if tcp {
		name, class, width, addr = "GetExtendedTcpTable", listenTable, 24, 4
	}
	fn := windows.NewLazySystemDLL("iphlpapi.dll").NewProc(name)
	if err := fn.Find(); err != nil {
		return false, err
	}
	var size uint32
	var data []byte
	for i := 0; i < 4; i++ {
		var ptr *byte
		if len(data) > 0 {
			ptr = &data[0]
		}
		ret, _, _ := fn.Call(uintptr(unsafe.Pointer(ptr)), uintptr(unsafe.Pointer(&size)), 0, windows.AF_INET, uintptr(class), 0)
		if ret == 0 {
			if len(data) < 4 {
				return false, errors.New("端口表不可用")
			}
			count := int(binary.LittleEndian.Uint32(data[:4]))
			if count < 0 || count > (len(data)-4)/width {
				return false, errors.New("端口表不完整")
			}
			for j := 0; j < count; j++ {
				off := 4 + j*width + addr
				host := binary.LittleEndian.Uint32(data[off:])
				if (host == 0 || host == 0x0100007f) && int(binary.BigEndian.Uint16(data[off+4:])) == port {
					return true, nil
				}
			}
			return false, nil
		}
		if ret != uintptr(windows.ERROR_INSUFFICIENT_BUFFER) || size < 4 || size > 32<<20 {
			break
		}
		data = make([]byte, size)
	}
	return false, errors.New("无法读取系统端口表")
}

func winPrefix(value windows.IpAddressPrefix) netip.Prefix {
	var a netip.Addr
	switch value.Prefix.Family {
	case windows.AF_INET:
		a = netip.AddrFrom4((*windows.RawSockaddrInet4)(unsafe.Pointer(&value.Prefix)).Addr)
	case windows.AF_INET6:
		a = netip.AddrFrom16((*windows.RawSockaddrInet6)(unsafe.Pointer(&value.Prefix)).Addr)
	default:
		return netip.Prefix{}
	}
	return netip.PrefixFrom(a, int(value.PrefixLength))
}

func inspectRoutes(index int) ([]string, bool, error) {
	var table *windows.MibIpForwardTable2
	if err := windows.GetIpForwardTable2(windows.AF_UNSPEC, &table); err != nil {
		return nil, false, err
	}
	defer windows.FreeMibTable(unsafe.Pointer(table))
	routes := []string{}
	covers := false
	for _, row := range table.Rows() {
		if int(row.InterfaceIndex) != index || row.Loopback != 0 {
			continue
		}
		p := winPrefix(row.DestinationPrefix)
		if !p.IsValid() {
			continue
		}
		if p.Bits() < 8 {
			covers = true
		}
		routes = append(routes, p.String())
	}
	slices.Sort(routes)
	return routes, covers, nil
}

func proxyState(s *entryReport, cur previousProxy, err error, owned bool) {
	if err != nil {
		s.Proxy = "无法读取当前账户的代理设置"
		return
	}
	enabled := cur.Enabled != nil && *cur.Enabled == 1
	pac := cur.Values["AutoConfigURL"] != nil && strings.TrimSpace(*cur.Values["AutoConfigURL"]) != ""
	matches := matchesProxyField(cur, proxyClaim(s.Port), "ProxyServer")
	switch {
	case owned && matches && enabled && !pac:
		s.Proxy = "FlowLens 已接管"
	case owned:
		s.Proxy = "系统代理已被其他程序更改"
		s.Conflict = true
		s.Notices = append(s.Notices, "系统代理已发生变化。请确认原代理客户端状态，FlowLens 不会强制接管。")
	case enabled && matches:
		s.Proxy = "系统代理指向本机配置端口"
		if !s.Listening {
			s.Conflict = true
			s.Notices = append(s.Notices, "此端口当前并非由 FlowLens 监听。请检查系统代理，避免网络中断。")
		}
	case enabled || pac:
		s.Proxy = "其他代理或 PAC 已启用"
		if s.Entry == "TUN" {
			s.Conflict = true
			s.Notices = append(s.Notices, "其他代理可能与 TUN 叠加，请检查 Windows 系统代理和其他 VPN 应用。")
		}
	case cur.AutoDetect != nil && *cur.AutoDetect:
		s.Proxy = "自动检测已启用"
	default:
		s.Proxy = "已关闭"
	}
}

func (e *Engine) entryHealth(s *entryReport) {
	cur, err := e.proxyStore().read()
	proxyState(s, cur, err, e.platform.system)
	r := &e.resident
	s.Retry = r.recovery || r.stopPending || r.retry && !r.portConflict
	if r.recovery {
		s.Notices = append(s.Notices, "原系统代理尚未完全恢复，已保留恢复记录。请检查权限后重试。")
	}
	if r.stopPending {
		s.Notices = append(s.Notices, "上次停止未完成，请重试停止。")
	}
	if r.displaced {
		s.Notices = append(s.Notices, "检测到外部更改，已保留其他程序的设置。")
	}
	if !s.Listening {
		for _, tcp := range []bool{true, false} {
			busy, err := portInUse(s.Port, tcp)
			if err != nil {
				s.Notices = append(s.Notices, "无法核对本机监听端口。")
				break
			}
			if busy {
				proto := "UDP"
				if tcp {
					proto = "TCP"
				}
				s.Conflict = true
				s.FreePort = !r.recovery
				s.Notices = append(s.Notices, fmt.Sprintf("%s 端口 %d 已被占用。", proto, s.Port))
			}
		}
		if r.portConflict && !s.Conflict && !r.recovery {
			s.FreePort = true
			s.Notices = append(s.Notices, "上次端口监听失败，请检查端口保留策略或更换端口。")
		}
	}
	switch {
	case windows.GetCurrentProcessToken().IsElevated():
		s.Service = "管理员直接运行"
	case winservice.Portable():
		s.Service = "便携版 · 开启 TUN 时临时授权"
		if e.platform.prompt != nil {
			s.Service = "等待管理员授权"
		} else if e.tunActive() {
			s.Service = "便携版 · 临时授权运行中"
		}
	case winservice.CheckAvailable() == nil:
		s.Service = "后台服务已运行"
	default:
		s.Service = "后台服务不可用，开启 TUN 需要管理员权限"
	}
	if !e.tunActive() {
		return
	}
	if notice := e.tunRouteNotice(); notice != "" {
		s.Notices = append(s.Notices, notice)
	}
	iface, err := net.InterfaceByName("FlowLens")
	if err != nil || iface.Flags&net.FlagUp == 0 {
		s.Adapter = "未找到活动网卡"
		s.Notices = append(s.Notices, "TUN 已请求启动，但网卡未就绪。请检查其他 VPN 后重启入口。")
		return
	}
	s.Adapter = fmt.Sprintf("FlowLens · MTU %d", iface.MTU)
	routes, covers, err := inspectRoutes(iface.Index)
	if err != nil {
		s.Notices = append(s.Notices, "无法读取 TUN 实际路由，请检查网络权限。")
		return
	}
	s.RoutesActual = true
	s.RouteCount = len(routes)
	s.Routes = routes[:min(64, len(routes))]
	if len(routes) == 0 || !covers && len(s.Settings.Exclude) == 0 {
		s.Notices = append(s.Notices, "没有发现覆盖外部流量的 TUN 路由，请检查其他 VPN 或重启入口。")
	}
}
