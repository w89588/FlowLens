//go:build android || (linux && !fnos)

package engine

import "net/http"

// Builds without the local MCP integration do not link the server, publish capabilities or claim any routes.
type mcpState struct{}

func (*Engine) closeMCP()                                         {}
func (*Engine) mcpStatus(map[string]any, bool)                    {}
func (*Engine) serveMCP(http.ResponseWriter, *http.Request) bool  { return false }
func (*Engine) manageMCP(http.ResponseWriter, *http.Request) bool { return false }
