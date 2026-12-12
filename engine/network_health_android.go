package engine

func (e *Engine) entryHealth(s *entryReport) {
	s.Proxy = "由 Android VPN 管理"
	if !e.tunActive() {
		return
	}
	s.Adapter = "VPN 文件描述符已接入"
	if routes, err := s.Settings.routes(); err == nil {
		s.Routes = routes[:min(64, len(routes))]
		s.RouteCount = len(routes)
	}
}
