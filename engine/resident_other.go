//go:build android || (linux && !fnos)

package engine

import "net/http"

type residentState struct{ recovery bool }

func (e *Engine) configureStartup(enabled bool) error     { return setStartup(enabled) }
func (e *Engine) restorePriorProxy()                      {}
func (e *Engine) loadResident()                           {}
func (e *Engine) recoverNetwork()                         {}
func (e *Engine) trackResident(_ string, err error) error { return err }
func (e *Engine) residentStatus(_ map[string]any)         {}
func (e *Engine) residentAPI(w http.ResponseWriter, _ *http.Request) {
	http.Error(w, "Windows only", 404)
}
