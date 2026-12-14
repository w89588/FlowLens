package engine

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/mintfog/sniffy/ca"
	wsproc "github.com/mintfog/sniffy/capture/processors/http/websocket"
	"github.com/mintfog/sniffy/internal/outboundtls"
)

// Use independent messages in each direction so two incorrect transformations cannot cancel out.
func TestCompressedWSS(t *testing.T) {
	e, err := New(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	if err = e.apply(Profile{YAML: "rules:\n  - MATCH,DIRECT\n"}, false); err != nil {
		t.Fatal(err)
	}
	if err = e.start(0, false); err != nil {
		t.Fatal(err)
	}
	pu, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", e.proxyPort.Load()))
	local, err := ca.NewInMemorySelfSignedCA()
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := local.IssueCert("localhost")
	if err != nil {
		t.Fatal(err)
	}
	upRoots := x509.NewCertPool()
	upRoots.AddCert(local.GetCA())
	wsproc.SetOutboundTLSPolicy(outboundtls.NewWithRootCAs(upRoots))
	defer wsproc.SetOutboundTLSPolicy(nil)
	trusted := upRoots.Clone()
	trusted.AddCert(e.app.Engine.CA().GetCA())
	const sample = "subscribe:abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmn"
	const reply = "acknowledged:abcdefghijklmnopqrstuvwxyz0123456789"
	for _, tc := range []struct {
		name                       string
		capture, decrypt, compress bool
	}{
		{"capture_off_deflate", false, false, true},
		{"tls_passthrough_deflate", true, false, true},
		{"decrypt_plain", true, true, false},
		{"decrypt_deflate", true, true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			mode := "off"
			if tc.capture {
				mode = "all"
			}
			if err := e.applyCapture(Capture{Mode: mode}, HTTPSSettings{Enabled: tc.decrypt, Mode: "allow", Allow: []string{"localhost"}}); err != nil {
				t.Fatal(err)
			}
			result := make(chan string, 1)
			s := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{EnableCompression: tc.compress}
				c, err := up.Upgrade(w, r, nil)
				if err != nil {
					result <- err.Error()
					return
				}
				defer c.Close()
				c.SetReadDeadline(time.Now().Add(4 * time.Second))
				_, b, err := c.ReadMessage()
				if err != nil {
					result <- err.Error()
					return
				}
				result <- string(b)
				if err := c.WriteMessage(websocket.TextMessage, []byte(reply)); err != nil {
					t.Error(err)
				}
			}))
			s.TLS = &tls.Config{Certificates: []tls.Certificate{*leaf}}
			s.StartTLS()
			defer s.Close()
			d := websocket.Dialer{Proxy: http.ProxyURL(pu), EnableCompression: tc.compress, HandshakeTimeout: 5 * time.Second, TLSClientConfig: &tls.Config{RootCAs: trusted, ServerName: "localhost", NextProtos: []string{"http/1.1"}}}
			c, resp, err := d.Dial(strings.Replace(s.URL, "https://127.0.0.1", "wss://localhost", 1)+"/echo", nil)
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			tlsPeer := c.UnderlyingConn().(*tls.Conn).ConnectionState().PeerCertificates[0]
			intercepted := tlsPeer.CheckSignatureFrom(e.app.Engine.CA().GetCA()) == nil
			deflate := strings.Contains(resp.Header.Get("Sec-WebSocket-Extensions"), "permessage-deflate")
			if intercepted != tc.decrypt || deflate != tc.compress {
				t.Fatal("unexpected handshake conditions", intercepted, resp.Header.Get("Sec-WebSocket-Extensions"))
			}
			c.SetReadDeadline(time.Now().Add(5 * time.Second))
			if err := c.WriteMessage(websocket.TextMessage, []byte(sample)); err != nil {
				t.Fatal(err)
			}
			_, b, err := c.ReadMessage()
			if err != nil {
				t.Fatal(err)
			}
			var sent string
			select {
			case sent = <-result:
			case <-time.After(5 * time.Second):
				t.Fatal("origin read timed out")
			}
			if sent != sample || string(b) != reply {
				t.Errorf("wrong WSS payloads: origin received %q, client received %q", sent, b)
			}
		})
	}
}
