package engine

import (
	"bytes"
	"crypto/sha256"
	"crypto/x509"
	"fmt"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/mintfog/sniffy/ca"
	"golang.org/x/sys/windows"
)

func testPublicCA(t *testing.T) *x509.Certificate {
	t.Helper()
	fresh, err := ca.NewInMemorySelfSignedCA()
	if err != nil {
		t.Fatal(err)
	}
	return fresh.GetCA()
}

func TestCALocalOnly(t *testing.T) {
	e := &Engine{addr: "127.0.0.1:56812", token: "local-only"}
	for path, method := range map[string]string{"/flowlens/ca": "GET", "/flowlens/ca/install": "POST"} {
		req := httptest.NewRequest(method, "http://"+e.addr+path, nil)
		reply := httptest.NewRecorder()
		e.serve(reply, req)
		if reply.Code != 401 {
			t.Fatalf("unauthenticated %s returned %d", path, reply.Code)
		}
		reply = httptest.NewRecorder()
		e.dispatch(reply, req, true)
		if reply.Code != 403 {
			t.Fatalf("paired peer %s returned %d", path, reply.Code)
		}
	}
}

func TestCAConfirmation(t *testing.T) {
	current, other := testPublicCA(t), testPublicCA(t)
	status := describeCA(current, time.Now())
	if !status.Valid || status.SHA256 != fmt.Sprintf("%X", sha256.Sum256(current.Raw)) ||
		!bytes.Equal(status.DER, current.Raw) || status.Trusted != nil {
		t.Fatal("unexpected public root metadata")
	}
	if err := confirmRoot(current, status.SHA256); err != nil {
		t.Fatal(err)
	}
	if confirmRoot(current, "") == nil || confirmRoot(other, status.SHA256) == nil {
		t.Fatal("missing or stale confirmation accepted")
	}
	if describeCA(current, current.NotBefore.Add(-time.Hour)).Valid ||
		describeCA(current, current.NotAfter.Add(time.Hour)).Valid {
		t.Fatal("certificate reported valid outside validity interval")
	}
}

func TestCAMemoryStore(t *testing.T) {
	// This store is private to the test and never affects Windows trust.
	store, err := windows.CertOpenStore(windows.CERT_STORE_PROV_MEMORY, 0, 0, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer windows.CertCloseStore(store, 0)
	current, old := testPublicCA(t), testPublicCA(t)
	check := func(exact bool, others int) {
		t.Helper()
		got, count, err := matchingRoots(store, current)
		if err != nil || got != exact || count != others {
			t.Fatalf("present=%v oldCount=%d error=%v, want %v %d", got, count, err, exact, others)
		}
	}
	check(false, 0)
	if err := addRoot(store, old); err != nil {
		t.Fatal(err)
	}
	check(false, 1)
	for _, cert := range []*x509.Certificate{current, current, old} {
		if err := addRoot(store, cert); err != nil {
			t.Fatal(err)
		}
		check(true, 1)
	}
}
