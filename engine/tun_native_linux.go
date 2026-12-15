//go:build !android && !ohos && !fnos

package engine

import LC "github.com/metacubex/mihomo/listener/config"

func (e *Engine) linuxTunOptions() (LC.Tun, error) { return e.tunOptions(), nil }
