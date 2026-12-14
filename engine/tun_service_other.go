//go:build android || linux

package engine

import (
	"context"
	"net/http"
)

func (e *Engine) manualTun(_ context.Context, on bool) error {
	return e.setEntryEnabled("tun", on)
}

func (e *Engine) dataDirectoryAPI(w http.ResponseWriter, r *http.Request) { http.NotFound(w, r) }

func (e *Engine) tunServiceAPI(w http.ResponseWriter, r *http.Request) {
	http.NotFound(w, r)
}
