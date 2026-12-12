package engine

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/mintfog/sniffy/internal/service"
)

const captureDir = "http-history"
const capturePins = "capture-favorites.dat"
const archiveCleanBatch = 24

var captureKey = regexp.MustCompile(`^[0-9]{13}-[0-9a-f]{32}\.dat$`)

func archiveKey(at int64, id string) string {
	hash := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%013d-%x.dat", at, hash[:16])
}

// Keep the encrypted 0.8 session files unchanged. Rebuild the date/size index
// once, then use binary search for ranges. Summaries are bounded in memory and
// are never persisted as a second unencrypted index.
type archiveIndex struct {
	mu             sync.Mutex
	ready          bool
	files          []archiveFile
	bytes          int64
	processed      map[string]bool
	previous       map[string]bool
	deleted        []archiveDeletedRange
	trimmedThrough string
	summaries      map[string]map[string]any
	summaryKeys    [512]string
	nextSummary    int
	// Bounded, in-memory search keys avoid decrypting an entire large archive
	// again when moving to the next page of a keyword query.
	terms     map[string]string
	termBytes int
	pins      map[string]archivePin
	limits    archivePolicy
}
type archivePin struct {
	ID    string `json:"id"`
	Group string `json:"group"`
}
type archiveDeletedRange struct{ from, through string }
type archiveFile struct {
	key      string
	at, size int64
}

func newArchiveFile(key string, size int64) archiveFile {
	at, _ := strconv.ParseInt(key[:13], 10, 64)
	return archiveFile{key, at, size}
}
func (idx *archiveIndex) position(key string) int {
	return sort.Search(len(idx.files), func(i int) bool { return idx.files[i].key >= key })
}
func (idx *archiveIndex) known(key string) bool {
	i := idx.position(key)
	return i < len(idx.files) && idx.files[i].key == key
}
func (idx *archiveIndex) removed(key string) bool {
	if key <= idx.trimmedThrough {
		return true
	}
	for _, r := range idx.deleted {
		if key >= r.from && key <= r.through {
			return true
		}
	}
	return false
}
func (idx *archiveIndex) insert(f archiveFile) {
	i := idx.position(f.key)
	idx.files = slices.Insert(idx.files, i, f)
	idx.bytes += f.size
}
func (idx *archiveIndex) cache(key string, row map[string]any) {
	req, _ := row["request"].(map[string]any)
	// A single URL can be arbitrarily long. Keep at most 512 short summaries,
	// regardless of the number or size of records in the archive.
	budget := len(str(req["url"])) + len(str(req["method"])) + len(str(req["host"])) + len(str(req["path"])) +
		len(str(row["id"])) + len(str(row["processName"])) + len(str(row["status"]))
	if budget > 8192 {
		return
	}
	if _, exists := idx.summaries[key]; !exists {
		delete(idx.summaries, idx.summaryKeys[idx.nextSummary])
		idx.summaryKeys[idx.nextSummary] = key
		idx.nextSummary = (idx.nextSummary + 1) % len(idx.summaryKeys)
	}
	idx.summaries[key] = row
	if _, exists := idx.terms[key]; !exists && len(idx.terms) < 65536 && idx.termBytes < 16<<20 {
		term := archiveSearchKey(row)
		if len(term) <= 4096 && idx.termBytes+len(term) <= 16<<20 {
			idx.terms[key] = term
			idx.termBytes += len(term)
		}
	}
}
func archiveSearchKey(summary map[string]any) string {
	req, _ := summary["request"].(map[string]any)
	return strings.ToLower(str(req["method"]) + " " + str(req["url"]) + " " + str(summary["processName"]))
}
func (idx *archiveIndex) cutoff(now time.Time) int64 {
	if idx.limits.Days == 0 {
		return 0
	}
	return now.Add(-time.Duration(idx.limits.Days) * 24 * time.Hour).UnixMilli()
}
func (idx *archiveIndex) between(from, until int64) []archiveFile {
	start := sort.Search(len(idx.files), func(i int) bool { return idx.files[i].at >= from })
	end := len(idx.files)
	if until > 0 {
		end = sort.Search(len(idx.files), func(i int) bool { return idx.files[i].at >= until })
	}
	return idx.files[start:end]
}

func (e *Engine) loadArchiveIndexLocked() error {
	idx := &e.captureWorkspace.files
	if idx.ready {
		return nil
	}
	dir := filepath.Join(e.home, captureDir)
	files, err := os.Open(dir)
	if err != nil && !os.IsNotExist(err) {
		return errors.New("无法读取存档目录")
	}
	idx.files = nil
	idx.bytes = 0
	idx.summaries = map[string]map[string]any{}
	clear(idx.summaryKeys[:])
	idx.nextSummary = 0
	idx.terms = map[string]string{}
	idx.termBytes = 0
	idx.processed = map[string]bool{}
	idx.previous = map[string]bool{}
	idx.deleted = nil
	idx.pins = map[string]archivePin{}
	if files != nil {
		defer files.Close()
		for {
			if e.lifecycle != nil && e.lifecycle.Err() != nil {
				return e.lifecycle.Err()
			}
			batch, err := files.ReadDir(512)
			if err != nil && err != io.EOF {
				return errors.New("无法枚举存档目录")
			}
			for _, entry := range batch {
				if !entry.Type().IsRegular() {
					continue
				}
				name := entry.Name()
				// Only the atomic rename commits an archive. Never promote an
				// interrupted write on restart or touch unrelated user files.
				if stem, ok := strings.CutSuffix(name, ".new"); ok && captureKey.MatchString(stem) {
					if os.Remove(filepath.Join(dir, name)) != nil {
						e.captureWorkspace.stats.failed.Add(1)
					}
					continue
				}
				if !captureKey.MatchString(name) {
					continue
				}
				info, err := entry.Info()
				if os.IsNotExist(err) {
					continue
				}
				if err != nil {
					return errors.New("无法读取存档大小")
				}
				idx.files = append(idx.files, newArchiveFile(name, info.Size()))
				idx.bytes += info.Size()
			}
			if err == io.EOF {
				break
			}
		}
		slices.SortFunc(idx.files, func(a, b archiveFile) int { return strings.Compare(a.key, b.key) })
	}
	if b, err := os.ReadFile(filepath.Join(e.home, capturePins)); err == nil {
		raw, err := e.openSettings(b)
		if err != nil || json.Unmarshal(raw, &idx.pins) != nil || idx.pins == nil {
			return errors.New("收藏分组无法解密或损坏")
		}
		defer clear(raw)
		count := len(idx.pins)
		for k := range idx.pins {
			if !idx.known(k) {
				delete(idx.pins, k)
			}
		}
		if len(idx.pins) != count {
			// A crash between deleting a record and updating the encrypted
			// favorites file must not recreate a dangling pin.
			if err := e.savePinsLocked(idx.pins); err != nil {
				return err
			}
		}
	} else if !os.IsNotExist(err) {
		return errors.New("无法读取收藏分组")
	}
	idx.ready = true
	return nil
}
func (e *Engine) savePinsLocked(pins map[string]archivePin) error {
	raw, err := json.Marshal(pins)
	if err != nil {
		return err
	}
	if err = e.writeRouting(capturePins, raw); err != nil {
		return err
	}
	e.captureWorkspace.files.pins = pins
	return nil
}
func (e *Engine) deleteArchiveLocked(remove []archiveFile, retention bool) (int, string, error) {
	if len(remove) == 0 {
		return 0, "", nil
	}
	c := &e.captureWorkspace
	idx := &c.files
	start := idx.position(remove[0].key)
	count := 0
	var last string
	pinsChanged := false
	var err error
	for _, f := range remove {
		if problem := os.Remove(filepath.Join(e.home, captureDir, f.key)); problem != nil && !os.IsNotExist(problem) {
			err = errors.New("部分存档无法删除，请检查目录权限")
			break
		}
		if gate := c.gate.Load(); retention && gate != nil && f.at >= gate.since.UnixMilli() {
			// Automatic cleanup always removes a prefix. Keep a high-water
			// mark instead of one tombstone per flow for long-running captures.
			idx.trimmedThrough = f.key
		}
		if _, pinned := idx.pins[f.key]; pinned {
			delete(idx.pins, f.key)
			pinsChanged = true
		}
		delete(idx.summaries, f.key)
		idx.termBytes -= len(idx.terms[f.key])
		delete(idx.terms, f.key)
		idx.bytes -= f.size
		last = f.key
		count++
	}
	if start == 0 {
		clear(idx.files[:count])
		idx.files = idx.files[count:]
	} else {
		idx.files = slices.Delete(idx.files, start, start+count)
	}
	if len(idx.files) == 0 {
		idx.files = nil
	}
	if pinsChanged {
		if saveErr := e.savePinsLocked(idx.pins); saveErr != nil {
			return count, last, saveErr
		}
	}
	return count, last, err
}
func (e *Engine) trimArchiveLocked(now time.Time) error {
	idx := &e.captureWorkspace.files
	limit := int64(idx.limits.MaxMiB) << 20
	cutoff := idx.cutoff(now)
	remaining := idx.bytes
	end := 0
	more := false
	for _, f := range idx.files {
		if f.at >= cutoff && (limit == 0 || remaining <= limit) {
			break
		}
		if end >= archiveCleanBatch && e.captureWorkspace.trim != nil {
			more = true
			break
		}
		remaining -= f.size
		end++
	}
	removed, _, err := e.deleteArchiveLocked(idx.files[:end], true)
	if more && err == nil {
		select {
		case e.captureWorkspace.trim <- struct{}{}:
		default:
		}
	}
	e.captureWorkspace.stats.expired.Add(uint64(removed))
	return err
}

func (e *Engine) archivePayload(key string) ([]byte, error) {
	invalid := errors.New("记录已删除、损坏或无法解密")
	if !captureKey.MatchString(key) {
		return nil, invalid
	}
	file, err := os.Open(filepath.Join(e.home, captureDir, key))
	if err != nil {
		return nil, invalid
	}
	defer file.Close()
	info, err := file.Stat()
	// Normal archives contain at most two 1 MiB text previews plus headers.
	// A corrupt or replaced file must not allocate memory based on arbitrary
	// disk contents, especially when several cold reads are in flight.
	if err != nil || !info.Mode().IsRegular() || info.Size() < int64(len(localHeader)) || info.Size() > 32<<20 {
		return nil, invalid
	}
	data := make([]byte, int(info.Size()))
	if _, err = io.ReadFull(file, data); err != nil || !bytes.HasPrefix(data, []byte(localHeader)) {
		return nil, invalid
	}
	data, err = e.openSettings(data)
	if err != nil {
		return nil, invalid
	}
	return data, nil
}
func (e *Engine) readArchivedSession(key string) (service.HTTPSessionDTO, error) {
	var row service.HTTPSessionDTO
	data, err := e.archivePayload(key)
	if err != nil {
		return row, err
	}
	defer clear(data)
	if json.Unmarshal(data, &row) != nil || archiveKey(newArchiveFile(key, 0).at, row.ID) != key {
		return service.HTTPSessionDTO{}, errors.New("存档内容与索引不一致")
	}
	return row, nil
}
func archiveSummary(key string, at int64, item service.HTTPSessionDTO) map[string]any {
	summary := map[string]any{"id": item.ID, "key": key, "at": at, "processName": item.ProcessName,
		"request":  map[string]any{"method": item.Request.Method, "url": item.Request.URL, "host": item.Request.Host, "path": item.Request.Path},
		"duration": item.Duration, "status": item.Status}
	if item.Response != nil {
		summary["response"] = map[string]int{"status": item.Response.Status}
	}
	return summary
}

type archiveListRow struct {
	ID, ProcessName, Status string
	Duration                int64
	Request                 struct{ Method, URL, Host, Path string }
	Response                *struct{ Status int }
}

func (e *Engine) archiveRow(f archiveFile) map[string]any {
	idx := &e.captureWorkspace.files
	idx.mu.Lock()
	cached := idx.summaries[f.key]
	idx.mu.Unlock()
	if cached != nil {
		return cached
	}
	data, err := e.archivePayload(f.key)
	defer clear(data)
	// Skip bodies, auth headers and cookies when building list rows.
	var row archiveListRow
	if err != nil || json.Unmarshal(data, &row) != nil || archiveKey(f.at, row.ID) != f.key {
		return map[string]any{"key": f.key, "at": f.at, "unavailable": true}
	}
	item := service.HTTPSessionDTO{ID: row.ID, ProcessName: row.ProcessName, Status: row.Status, Duration: row.Duration,
		Request: service.HTTPRequestDTO{Method: row.Request.Method, URL: row.Request.URL, Host: row.Request.Host, Path: row.Request.Path}}
	if row.Response != nil {
		item.Response = &service.HTTPResponseDTO{Status: row.Response.Status}
	}
	summary := archiveSummary(f.key, f.at, item)
	idx.mu.Lock()
	if idx.known(f.key) {
		idx.cache(f.key, summary)
	}
	idx.mu.Unlock()
	return summary
}

func (e *Engine) archiveFavoritesLocked(q workspaceRequest) (any, error) {
	idx := &e.captureWorkspace.files
	if q.Action == "favorite" {
		if q.Key == "" && q.ID != "" {
			if e.app == nil {
				return nil, errors.New("找不到当前会话")
			}
			if meta, ok := e.app.Service.SessionMetadata(q.ID); ok {
				q.Key = archiveKey(meta.RequestAt.UnixMilli(), q.ID)
			}
		}
		if !idx.known(q.Key) {
			return nil, errors.New("此会话尚未存档，收藏不会绕过保存策略")
		}
		name := strings.TrimSpace(q.Group)
		if utf8.RuneCountInString(name) > 48 || strings.IndexFunc(name, unicode.IsControl) >= 0 {
			return nil, errors.New("收藏分组名需要 1 至 48 个可见字符")
		}
		next := maps.Clone(idx.pins)
		if name == "" {
			delete(next, q.Key)
		} else {
			row, err := e.readArchivedSession(q.Key)
			if err != nil {
				return nil, err
			}
			next[q.Key] = archivePin{ID: row.ID, Group: name}
		}
		if err := e.savePinsLocked(next); err != nil {
			return nil, err
		}
	}
	ids := map[string]string{}
	groups := map[string]int{}
	for _, pin := range idx.pins {
		if !q.GroupsOnly {
			ids[pin.ID] = pin.Group
		}
		groups[pin.Group]++
	}
	return map[string]any{"pins": ids, "groups": groups}, nil
}
func (e *Engine) captureArchive(q workspaceRequest) (any, error) {
	if q.From < 0 || q.Until < 0 || (q.Until > 0 && q.From >= q.Until) || q.Page < 0 || q.Page > 10000000 || len(q.Search) > 1024 {
		return nil, errors.New("日期范围、页码或搜索词无效")
	}
	idx := &e.captureWorkspace.files
	idx.mu.Lock()
	if err := e.loadArchiveIndexLocked(); err != nil {
		idx.mu.Unlock()
		return nil, err
	}
	switch q.Action {
	case "read":
		ok := idx.known(q.Key)
		idx.mu.Unlock()
		if !ok {
			return nil, errors.New("记录已删除或不存在")
		}
		return e.readArchivedSession(q.Key)
	case "favorites", "favorite":
		defer idx.mu.Unlock()
		return e.archiveFavoritesLocked(q)
	case "clean":
		defer idx.mu.Unlock()
		if q.Until <= 0 {
			return nil, errors.New("清理时必须指定截止日期")
		}
		if q.Anchor != "" && !captureKey.MatchString(q.Anchor) {
			return nil, errors.New("无效的清理范围")
		}
		files, _ := idx.archiveRange(q, "")
		if len(files) == 0 {
			return map[string]any{"total": 0, "more": false}, nil
		}
		if q.Anchor == "" {
			q.Anchor = files[len(files)-1].key
		}
		limit := len(files)
		if q.Progressive {
			limit = min(limit, archiveCleanBatch)
		}
		count, last, err := e.deleteArchiveLocked(files[:limit], false)
		if gate := e.captureWorkspace.gate.Load(); gate != nil && count > 0 {
			// Bound recovery tombstones by date ranges rather than by count of
			// deleted sessions. Merge adjacent slices of one progressive clean.
			from := fmt.Sprintf("%013d-", q.From)
			if q.From == 0 {
				from = ""
			}
			record := archiveDeletedRange{from: from, through: last}
			n := len(idx.deleted)
			if n > 0 && idx.deleted[n-1].from == from {
				idx.deleted[n-1].through = max(idx.deleted[n-1].through, last)
			} else {
				idx.deleted = append(idx.deleted, record)
			}
		}
		return map[string]any{"total": count, "remaining": len(files) - count, "more": count < len(files), "anchor": q.Anchor}, err
	}
	idx.mu.Unlock()
	return e.queryArchive(q)
}
