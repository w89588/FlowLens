package engine

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/metacubex/mihomo/config"
)

// The active profile stays at the v0.3 routing.json root. Only inactive entries
// store another profile. The entire state is sealed and replaced in one rename.
type routingStore struct {
	Profile
	Library profileLibrary `json:"library"`
}

type profileLibrary struct {
	Active   string         `json:"active"`
	Revision string         `json:"revision"`
	Entries  []libraryEntry `json:"entries"`
}

type libraryEntry struct {
	ID       string               `json:"id"`
	Name     string               `json:"name"`
	Updated  int64                `json:"updated"`
	Saved    *Profile             `json:"saved,omitempty"`
	Sources  []string             `json:"sources,omitempty"`
	History  []librarySnapshot    `json:"history,omitempty"`
	Schedule subscriptionSchedule `json:"schedule,omitzero"`
}

type librarySnapshot struct {
	ID      string   `json:"id"`
	At      int64    `json:"at"`
	Reason  string   `json:"reason"`
	Profile Profile  `json:"profile"`
	Sources []string `json:"sources,omitempty"`
}

const libraryHistoryLimit = 10

func newLibrary() profileLibrary {
	id := token()[:24]
	return profileLibrary{Active: id, Revision: token()[:24], Entries: []libraryEntry{{ID: id, Name: "默认配置", Updated: time.Now().UnixMilli()}}}
}

// Entries are copied before editing. Profiles and history items are immutable
// until replaced, including when a failed write leaves the previous file live.
func (e *Engine) copyLibrary() profileLibrary {
	if e.library.Active == "" {
		e.library = newLibrary()
	}
	l := e.library
	l.Entries = slices.Clone(l.Entries)
	return l
}
func (l profileLibrary) find(id string) *libraryEntry {
	for i := range l.Entries {
		if l.Entries[i].ID == id {
			return &l.Entries[i]
		}
	}
	return nil
}
func (x libraryEntry) profile(active Profile) Profile {
	if x.Saved != nil {
		return *x.Saved
	}
	return active
}
func (x *libraryEntry) remember(old Profile, reason string) {
	x.Updated = time.Now().UnixMilli()
	if old.YAML == "" {
		return
	}
	previous := librarySnapshot{ID: token()[:24], At: x.Updated, Reason: reason, Profile: old, Sources: x.Sources}
	x.History = append([]librarySnapshot{previous}, x.History[:min(len(x.History), libraryHistoryLimit-1)]...)
}
func (x libraryEntry) snapshot(id string) *librarySnapshot {
	for i := range x.History {
		if x.History[i].ID == id {
			return &x.History[i]
		}
	}
	return nil
}

func (l profileLibrary) checkName(id, name string) error {
	if strings.TrimSpace(name) == "" || utf8.RuneCountInString(name) > 64 || strings.IndexFunc(name, unicode.IsControl) >= 0 {
		return errors.New("配置名需要 1 至 64 个可见字符")
	}
	for _, x := range l.Entries {
		if x.ID != id && strings.EqualFold(x.Name, name) {
			return errors.New("已有同名配置，请换一个名称")
		}
	}
	return nil
}

func decodeRouting(b []byte) (routingStore, error) {
	invalid := errors.New("配置库数据不完整或格式无效")
	var store routingStore
	if json.Unmarshal(b, &store) != nil || strings.TrimSpace(store.YAML) == "" {
		return routingStore{}, invalid
	}
	l := store.Library
	if l.Active == "" && l.Entries == nil && l.Revision == "" {
		store.Library = newLibrary()
		return store, nil
	}
	if l.find(l.Active) == nil || l.Revision == "" {
		return routingStore{}, invalid
	}
	ids := map[string]bool{}
	for _, x := range l.Entries {
		if x.ID == "" || ids[x.ID] || (x.Saved == nil) != (x.ID == l.Active) || l.checkName(x.ID, x.Name) != nil ||
			(len(x.Sources) != 0 && len(x.Sources) != 2) || len(x.History) > libraryHistoryLimit {
			return routingStore{}, invalid
		}
		ids[x.ID] = true
		versions := map[string]bool{}
		for _, v := range x.History {
			if v.ID == "" || versions[v.ID] || v.Profile.YAML == "" || (len(v.Sources) != 0 && len(v.Sources) != 2) {
				return routingStore{}, invalid
			}
			versions[v.ID] = true
		}
	}
	return store, nil
}

func (e *Engine) loadRouting() (Profile, error) {
	encoded, err := os.ReadFile(filepath.Join(e.home, "routing.json"))
	if os.IsNotExist(err) {
		e.library = newLibrary()
		return Profile{YAML: DefaultProfile}, nil
	}
	if err != nil {
		return Profile{}, errors.New("无法读取配置库")
	}
	plain, err := e.openSettings(encoded)
	if err != nil {
		return Profile{}, err
	}
	store, err := decodeRouting(plain)
	if err != nil {
		return Profile{}, err
	}
	e.library = store.Library
	if bytes.Equal(plain, encoded) {
		if err = e.saveLibrary(store.Profile, store.Library); err != nil {
			return Profile{}, err
		}
	}
	return store.Profile, nil
}

func (e *Engine) writeRouting(name string, plain []byte) error {
	data, err := e.sealSettings(plain)
	if err != nil {
		return err
	}
	path := filepath.Join(e.home, name)
	if os.WriteFile(path+".new", data, 0600) != nil || os.Rename(path+".new", path) != nil {
		return errors.New("配置库写入失败，请检查磁盘和目录权限")
	}
	return nil
}
func (e *Engine) saveLibrary(p Profile, l profileLibrary) error {
	if e.trial != nil {
		return errTrialActive
	}
	l.Revision = token()[:24]
	data, err := json.Marshal(routingStore{p, l})
	if err != nil {
		return errors.New("无法保存配置库")
	}
	if err = e.writeRouting("routing.json", data); err != nil {
		return err
	}
	e.library = l
	return nil
}

// The caller holds Engine.mu and is responsible for transport encryption.
func (e *Engine) exportLibrary() ([]byte, error) {
	return e.exportProfiles(false)
}
func (e *Engine) exportProfiles(currentOnly bool) ([]byte, error) {
	l := e.copyLibrary()
	p := e.profile
	if e.trial != nil {
		p = e.trial.prior
	}
	if currentOnly {
		entry := *l.find(l.Active)
		entry.History = nil
		entry.Sources = nil
		l.Entries = []libraryEntry{entry}
	}
	return json.Marshal(routingStore{p, l})
}
func validateLibraryProfile(p Profile) error {
	previous := config.GetProxyNameList()
	defer config.SetProxyNameList(previous)
	_, err := compileProfile(p)
	return err
}
func (e *Engine) importLibrary(b []byte) error {
	if e.trial != nil {
		return errTrialActive
	}
	in, err := decodeRouting(b)
	if err != nil {
		return err
	}
	for i, x := range in.Library.Entries {
		if err = validateLibraryProfile(x.profile(in.Profile)); err != nil {
			return fmt.Errorf("备份中的第 %d 份配置未通过校验，%w", i+1, err)
		}
	}
	old, err := e.exportLibrary()
	if err != nil {
		return err
	}
	if err = e.writeRouting("routing.before-import.json", old); err != nil {
		return err
	}
	return e.applyLibrary(in.Profile, true, &in.Library)
}
