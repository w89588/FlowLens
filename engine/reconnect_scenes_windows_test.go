package engine

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/windows"
)

func sceneFixture(t *testing.T) (*Engine, *fakeProxy, linkObservation) {
	t.Helper()
	e, proxy, _ := fakeWindowsEngine(t)
	proxy.state.Values["AutoConfigURL"] = nil
	e.listener = nil
	e.capture.Store(&Capture{Mode: "off"})
	e.profile = Profile{YAML: DefaultProfile}
	e.library = newLibrary()
	e.library.Entries = append(e.library.Entries, libraryEntry{Name: "Travel", ID: token()[:24], Saved: &Profile{YAML: "mode: rule\nrules:\n  - MATCH,REJECT\n"}})
	e.loadScenes()
	return e, proxy, linkObservation{known: true, online: true, kind: "Wi-Fi", scene: [32]byte{7}}
}
func sceneCmd(e *Engine, action, id string) sceneRequest {
	s := &e.health.scenes
	return sceneRequest{Action: action, ID: id, Version: s.version, Revision: e.library.Revision, Network: s.network, Confirm: true}
}
func sameScene() bool { return true }

func TestScenePersistenceAndApproval(t *testing.T) {
	e, f, link := sceneFixture(t)
	now := time.Now()
	s := &e.health.scenes
	s.observe(now, link, e.library)
	id := e.library.Entries[1].ID
	if s.prefs.Enabled || s.pending != nil {
		t.Fatal("default enabled")
	}
	bind := sceneCmd(e, "bind", id)
	if e.editScene(bind, now, func() bool { return false }) == nil {
		t.Fatal("move during confirmation")
	}
	if err := e.editScene(bind, now, sameScene); err != nil {
		t.Fatal(err)
	}
	if s.prefs.Enabled || s.pending != nil || len(s.prefs.Items) != 1 {
		t.Fatal("binding alone started automation")
	}
	if e.editScene(bind, now, sameScene) == nil {
		t.Fatal("stale binding accepted")
	}
	if err := e.editScene(sceneCmd(e, "enable", ""), now, sameScene); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(e.home, sceneFile))
	if err != nil || !bytes.HasPrefix(b, []byte(localHeader)) || bytes.Contains(b, []byte(id)) {
		t.Fatal("not device encrypted")
	}
	metadata, _ := json.Marshal(e.sceneView())
	if bytes.Contains(metadata, []byte(s.prefs.Key)) || bytes.Contains(metadata, []byte(s.prefs.Items[0].Digest)) {
		t.Fatal("network identity in API")
	}
	e.loadScenes()
	s.observe(now, link, e.library)
	if !s.prefs.Enabled || e.pendingScene(now.Add(2*time.Second)) != nil {
		t.Fatal("unstable activation")
	}
	later := now.Add(4 * time.Second)
	ticket := e.pendingScene(later)
	if ticket == nil {
		t.Fatal("not restored after restart")
	}
	old := e.library.Active
	e.applyScene(sceneRequest{Action: "apply", Ticket: ticket.nonce}, later, sameScene)
	if old != e.library.Active {
		t.Fatal("missing UI approval")
	}
	q := sceneRequest{Action: "apply", Ticket: ticket.nonce, Ready: true}
	e.applyScene(q, later, sameScene)
	if e.library.Active != id || e.capture.Load().Mode != "off" || e.listener != nil || len(f.writes) != 0 {
		t.Fatal("unexpected activation", s.message)
	}
	rev := e.library.Revision
	e.applyScene(q, later, sameScene)
	if e.library.Revision != rev {
		t.Fatal("replayed ticket")
	}
	if err := e.switchSceneProfile(old); err != nil {
		t.Fatal(err)
	}
	link.identity[0] = 99
	s.observe(later, link, e.library)
	s.observe(later, linkObservation{known: true}, e.library)
	s.observe(later, link, e.library)
	if s.pending != nil || e.library.Active != old {
		t.Fatal("DHCP or brief outage overrode user")
	}
	if err := e.editScene(sceneCmd(e, "pause", ""), later, sameScene); err != nil {
		t.Fatal(err)
	}
	e.loadScenes()
	if s.prefs.Enabled || len(s.prefs.Items) != 1 {
		t.Fatal("pause did not persist")
	}
	if err := e.editScene(sceneCmd(e, "remove", s.prefs.Items[0].ID), later, sameScene); err != nil || len(s.prefs.Items) != 0 {
		t.Fatal(err)
	}
}

func TestSceneManualAndFailure(t *testing.T) {
	for _, which := range []string{"weak", "other-proxy", "manual-switch", "broken", "deleted", "move", "other-vpn"} {
		t.Run(which, func(t *testing.T) {
			e, f, link := sceneFixture(t)
			s := &e.health.scenes
			link.manual = which == "weak"
			now := time.Now().Add(-10 * time.Second)
			s.observe(now, link, e.library)
			old := e.library.Active
			if err := e.editScene(sceneCmd(e, "bind", e.library.Entries[1].ID), now, sameScene); err != nil {
				t.Fatal(err)
			}
			if err := e.editScene(sceneCmd(e, "enable", ""), now, sameScene); err != nil {
				t.Fatal(err)
			}
			check := sameScene
			switch which {
			case "weak":
				if s.pending != nil {
					t.Fatal("ambiguous network applied")
				}
				if err := e.editScene(sceneCmd(e, "use", s.prefs.Items[0].ID), now, sameScene); err != nil {
					t.Fatal(err)
				}
				if s.pending == nil || !s.pending.approved {
					t.Fatal("no explicit authorization")
				}
				link.identity[0]++
				s.observe(now, link, e.library)
			case "other-proxy":
				f.state = proxyClaim(3128)
			case "manual-switch":
				e.library.Revision = token()[:24]
			case "broken":
				e.library.Entries[1].Saved.YAML = "not-a-profile"
			case "deleted":
				e.library.Entries = e.library.Entries[:1]
			case "move":
				check = func() bool { return false }
			case "other-vpn":
				link.external = true
				s.observe(now, link, e.library)
			}
			if v := e.pendingScene(time.Now()); v != nil {
				e.applyScene(sceneRequest{Ticket: v.nonce, Ready: true}, time.Now(), check)
			}
			if e.library.Active != old || e.profile.YAML != DefaultProfile || len(f.writes) > 0 || s.pending != nil {
				t.Fatal("unsafe switch", s.message)
			}
		})
	}
}

func TestSceneIdentityAndLocalAPI(t *testing.T) {
	a := linkAdapter{network: windows.GUID{Data1: 4321}, kind: "Wi-Fi", signature: "192.168.1.100"}
	snap := func() linkObservation {
		return selectLink(map[uint32]linkAdapter{2: a}, []linkRoute{{index: 2}}, false)
	}
	first := snap()
	a.signature = "192.168.1.111"
	if snap().scene != first.scene || snap().identity == first.identity {
		t.Fatal("DHCP alters scene")
	}
	a.network.Data1++
	if snap().scene == first.scene {
		t.Fatal("different Windows network ignored")
	}
	if id, manual := decodeAndroidScene("m" + strings.Repeat("a", 64)); id == [32]byte{} || !manual {
		t.Fatal("weak Android identity")
	}
	if id, _ := decodeAndroidScene("s192.168.0.1"); id != [32]byte{} {
		t.Fatal("unexpected raw identity")
	}
	e, _, _ := sceneFixture(t)
	for _, verb := range []string{"GET", "POST"} {
		r := httptest.NewRequest(verb, "/flowlens/network-health?scenes=1", nil)
		w := httptest.NewRecorder()
		e.dispatch(w, r, true)
		if w.Code != 403 {
			t.Fatal("remote scene access")
		}
	}
	if err := os.WriteFile(filepath.Join(e.home, sceneFile), []byte(`{"enabled":true}`), 0600); err != nil {
		t.Fatal(err)
	}
	e.loadScenes()
	if !e.health.scenes.damaged || e.health.scenes.prefs.Enabled {
		t.Fatal("invalid settings accepted")
	}
}

func TestSceneFirstBindPreservesDefaultAcrossRestart(t *testing.T) {
	e, _, link := sceneFixture(t)
	e.library = newLibrary()
	old := e.library.Active
	e.health.scenes.observe(time.Now(), link, e.library)
	if err := e.editScene(sceneCmd(e, "bind", old), time.Now(), sameScene); err != nil {
		t.Fatal(err)
	}
	if _, err := e.loadRouting(); err != nil {
		t.Fatal(err)
	}
	e.loadScenes()
	if e.library.Active != old || len(e.health.scenes.prefs.Items) != 1 || e.health.scenes.prefs.Items[0].Profile != old {
		t.Fatal("default profile association lost after restart")
	}
}
