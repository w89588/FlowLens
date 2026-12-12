package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

// Marketplace entries are curated snapshots. A download never edits the
// active profile, runs a script, or follows a user-controlled URL.
const marketBase = "https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/"

type marketEntry struct{ id, name, behavior, description string }

var ruleCatalog = []marketEntry{
	{"private", "局域网与私有域名", "domain", "内部网络和保留域名"},
	{"apple", "Apple 服务", "domain", "Apple 服务和内容分发域名"},
	{"icloud", "iCloud", "domain", "iCloud 相关域名"},
	{"google", "Google 服务", "domain", "Google 相关域名"},
	{"telegramcidr", "Telegram 网段", "ipcidr", "Telegram IPv4 和 IPv6 地址段"},
}

func marketItem(id string) (marketEntry, bool) {
	for _, entry := range ruleCatalog {
		if entry.id == id {
			return entry, true
		}
	}
	return marketEntry{}, false
}
func (m marketEntry) url() string { return marketBase + m.id + ".txt" }

func readMarketSet(ctx context.Context, transport http.RoundTripper, id string) (map[string]any, error) {
	m, ok := marketItem(id)
	if !ok {
		return nil, errors.New("未收录的规则集")
	}
	client := &http.Client{Timeout: 20 * time.Second, Transport: transport, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, m.url(), nil)
	if err != nil {
		return nil, errors.New("规则来源不可用")
	}
	req.Header.Set("User-Agent", "FlowLens-RuleCatalog/"+Version)
	resp, err := client.Do(req)
	failure := errors.New("获取失败，请检查网络或稍后重试。现有规则未修改")
	if err != nil {
		return nil, failure
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, failure
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20+1))
	if err != nil || len(data) > 2<<20 {
		return nil, failure
	}
	invalid := errors.New("来源返回的规则格式变更、为空或超限，现有规则未修改")
	var body struct{ Payload []string }
	dec := yaml.NewDecoder(bytes.NewReader(data))
	dec.KnownFields(true)
	if dec.Decode(&body) != nil || dec.Decode(&struct{}{}) != io.EOF || len(body.Payload) > 20000 {
		return nil, invalid
	}
	list := make([]string, 0, len(body.Payload))
	seen := map[string]bool{}
	for _, line := range body.Payload {
		value := strings.TrimSpace(line)
		if value == "" || len(value) > 512 {
			return nil, invalid
		}
		if !seen[value] {
			list = append(list, value)
			seen[value] = true
		}
	}
	raw := map[string]any{"market": m.id, "name": m.name, "type": "inline", "behavior": m.behavior, "payload": list}
	if _, err := editSets(nil, []any{raw}); err != nil {
		return nil, invalid
	}
	return raw, nil
}

func (e *Engine) ruleMarket(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodGet:
		items := []map[string]string{}
		for _, item := range ruleCatalog {
			items = append(items, map[string]string{"id": item.id, "name": item.name, "url": item.url(), "behavior": item.behavior, "description": item.description})
		}
		send(w, items, nil)
	case http.MethodPost:
		var cmd struct{ ID string }
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024))
		dec.DisallowUnknownFields()
		if dec.Decode(&cmd) != nil || dec.Decode(&struct{}{}) != io.EOF {
			send(w, nil, errors.New("仅能指定已收录的规则集"))
			return
		}
		transport := &http.Transport{DialContext: e.maintenanceDial}
		defer transport.CloseIdleConnections()
		snapshot, err := readMarketSet(r.Context(), transport, cmd.ID)
		send(w, snapshot, err)
	default:
		http.Error(w, "GET / POST", http.StatusMethodNotAllowed)
	}
}
