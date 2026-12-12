package engine

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"slices"
	"strings"
	"time"
)

type libraryRequest struct {
	Action, Revision, ID, Other, Name, YAML, URL, Snapshot string
	Format                                                 string
	Auto                                                   bool
}

func (e *Engine) libraryAPI(w http.ResponseWriter, r *http.Request) {
	var cmd libraryRequest
	switch r.Method {
	case http.MethodPost:
		d := json.NewDecoder(r.Body)
		d.DisallowUnknownFields()
		if d.Decode(&cmd) != nil || d.Decode(&struct{}{}) != io.EOF || cmd.Action == "" {
			send(w, nil, errors.New("配置库请求格式错误"))
			return
		}
	case http.MethodGet:
	default:
		http.Error(w, "GET / POST", http.StatusMethodNotAllowed)
		return
	}
	result, err := e.libraryCommand(r.Context(), cmd, e.fetchSubscription)
	if len(cmd.Action) < 24 {
		e.logAction("library/"+cmd.Action, err)
	}
	send(w, result, err)
}

// List only metadata. Neither subscriptions nor credentials from a local
// override or an old version are exposed by the library API.
func (e *Engine) libraryView(applied bool) map[string]any {
	l := e.library
	now := time.Now()
	items := make([]any, 0, len(l.Entries))
	for _, x := range l.Entries {
		p := x.profile(e.profile)
		sources := []string{}
		linked := len(x.Sources) == 2
		for _, id := range x.Sources {
			if src := l.find(id); src != nil {
				sources = append(sources, src.Name)
			} else {
				sources = append(sources, "来源已删除")
				linked = false
			}
		}
		items = append(items, map[string]any{
			"id": x.ID, "name": x.Name, "updated": x.Updated, "history": len(x.History),
			"subscription": p.URL != "", "usage": p.Usage, "follow": p.Follow, "auto": p.Auto, "sources": sources, "linked": linked, "problem": x.Schedule.problem(),
			"lastSuccess": p.FetchedAt, "nextRefresh": x.nextRefresh(p, now), "retrying": x.Schedule.Retry, "failures": x.Schedule.Failures,
			"notice": subscriptionNotice(p, now),
		})
	}
	return map[string]any{"revision": l.Revision, "active": l.Active, "entries": items, "applied": applied}
}

type fetchProfile func(context.Context, string) (downloadedProfile, error)

var staleLibrary = errors.New("配置库已变更，请刷新列表后再试")

func (e *Engine) libraryCommand(ctx context.Context, r libraryRequest, fetch fetchProfile) (any, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	l := e.copyLibrary()
	if r.Action == "" {
		return e.libraryView(false), nil
	}
	if r.Revision != l.Revision {
		return nil, staleLibrary
	}
	if r.Action == "file-check" {
		return inspectProfileDocument(r)
	}
	if e.trial != nil && r.Action != "history" && r.Action != "diff" {
		return nil, errTrialActive
	}
	x := l.find(r.ID)
	creating := r.Action == "create" || r.Action == "merge" || r.Action == "clone"
	if x == nil && r.Action != "create" {
		return nil, errors.New("配置不存在")
	}
	r.Name = strings.TrimSpace(r.Name)
	if creating || r.Action == "rename" {
		id := ""
		if !creating {
			id = x.ID
		}
		if err := l.checkName(id, r.Name); err != nil {
			return nil, err
		}
	}

	// Downloading can take seconds. Don't block capture or edits, and refuse
	// to replace an item if anything was changed during the request.
	download := func(url string) (downloadedProfile, error) {
		e.mu.Unlock()
		body, err := fetch(ctx, url)
		e.mu.Lock()
		if err != nil {
			return downloadedProfile{}, err
		}
		if ctx.Err() != nil {
			return downloadedProfile{}, errors.New("更新已取消")
		}
		if e.library.Revision != l.Revision {
			return downloadedProfile{}, staleLibrary
		}
		return body, nil
	}
	var p Profile
	if x != nil {
		p = x.profile(e.profile)
	}
	var sources []string
	var reason string
	switch r.Action {
	case "history":
		versions := []any{}
		for _, v := range x.History {
			versions = append(versions, map[string]any{"id": v.ID, "at": v.At, "reason": v.Reason})
		}
		return map[string]any{"versions": versions}, nil
	case "diff", "rollback":
		version := x.snapshot(r.Snapshot)
		if version == nil {
			return nil, errors.New("历史版本已过期，请刷新列表")
		}
		if r.Action == "diff" {
			return libraryDiff(p, version.Profile), nil
		}
		p, sources, reason = version.Profile, version.Sources, "回滚"
	case "clone":
		// Independent scene. Do not schedule a second automatic download by default.
		p.Auto = false
	case "create":
		if r.Format != "" {
			var err error
			p, err = profileDocument(r)
			if err != nil {
				return nil, err
			}
			break
		}
		endpoint := strings.TrimSpace(r.URL)
		if (endpoint == "") == (strings.TrimSpace(r.YAML) == "") {
			return nil, errors.New("请选择 YAML 或 HTTPS 订阅之一")
		}
		p = Profile{YAML: r.YAML, URL: endpoint, Auto: endpoint != "" && r.Auto}
		if endpoint != "" {
			text, err := download(endpoint)
			if err != nil {
				return nil, err
			}
			p.YAML, p.Usage, p.Follow, p.FetchedAt = text.YAML, text.Usage, true, time.Now().UnixMilli()
		}
	case "refresh", "auto":
		if p.URL == "" {
			return nil, errors.New("请先选择订阅配置")
		}
		if r.Action == "refresh" {
			text, err := download(p.URL)
			if err != nil {
				return nil, err
			}
			if err := p.updateSubscription(text); err != nil {
				return nil, err
			}
			reason = "更新订阅"
		} else {
			p.Auto, reason = r.Auto, "更改自动更新"
		}
	case "merge", "remerge":
		sources = []string{r.ID, r.Other}
		if r.Action == "remerge" {
			sources = x.Sources
		}
		if len(sources) != 2 || sources[0] == sources[1] || l.find(sources[0]) == nil || l.find(sources[1]) == nil {
			return nil, errors.New("合并需要两份不同且仍存在的配置")
		}
		merged, err := mergeProfiles(l.find(sources[0]).profile(e.profile), l.find(sources[1]).profile(e.profile))
		if err != nil {
			return nil, err
		}
		p, reason = merged, "重新汇入"
	case "rename":
		x.Name = r.Name
	case "clear-history":
		x.History = nil
	case "delete":
		if x.ID == l.Active {
			return nil, errors.New("使用中的配置不能删除，请先切换")
		}
		l.Entries = slices.DeleteFunc(l.Entries, func(y libraryEntry) bool { return y.ID == x.ID })
	case "switch":
		if x.ID == l.Active {
			return e.libraryView(false), nil
		}
		prev := e.profile
		l.find(l.Active).Saved = &prev
		l.Active, x.Saved = x.ID, nil
		if err := e.applyLibrary(p, true, &l); err != nil {
			return nil, err
		}
		return e.libraryView(true), nil
	default:
		return nil, errors.New("不支持的配置库操作")
	}

	active := e.profile
	created := ""
	if creating {
		if err := validateLibraryProfile(p); err != nil {
			return nil, err
		}
		if ctx.Err() != nil {
			return nil, errors.New("操作已取消，未保存配置")
		}
		created = token()[:24]
		l.Entries = append(l.Entries, libraryEntry{ID: created, Name: r.Name, Updated: time.Now().UnixMilli(), Saved: &p, Sources: sources})
	} else if reason != "" {
		old := x.profile(active)
		x.Schedule = subscriptionSchedule{}
		if p.Auto && (r.Action == "auto" || r.Action == "rollback") {
			x.Schedule.Next = time.Now().Add(refreshInterval).UnixMilli()
		}
		if !sameRouting(old, p) || !slices.Equal(x.Sources, sources) {
			x.remember(old, reason)
			x.Sources = sources
			if x.ID == l.Active {
				if r.Action != "auto" {
					if err := e.applyLibrary(p, true, &l); err != nil {
						return nil, err
					}
					return e.libraryView(true), nil
				}
				active = p
			} else {
				if r.Action != "auto" {
					if err := validateLibraryProfile(p); err != nil {
						return nil, err
					}
				}
				x.Saved = &p
			}
		} else if r.Action == "refresh" {
			x.Updated = time.Now().UnixMilli()
			if x.ID == l.Active {
				active = p
			} else {
				x.Saved = &p
			}
		}
	}
	if err := e.saveLibrary(active, l); err != nil {
		return nil, err
	}
	e.profile = active
	// Actual switches and changed active profiles returned above. Updating
	// usage or the refresh schedule must not dismiss a dirty visual editor.
	result := e.libraryView(false)
	if created != "" {
		result["createdID"] = created
	}
	return result, nil
}
