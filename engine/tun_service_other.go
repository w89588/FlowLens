//go:build android || linux

package engine

import "net/http"

func (e *Engine) tunServiceAPI(w http.ResponseWriter, r *http.Request) {
	http.NotFound(w, r)
}
