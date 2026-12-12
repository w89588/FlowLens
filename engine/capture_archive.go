package engine

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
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

var captureKey = regexp.MustCompile(`^[0-9]{13}-[0-9a-f]{32}\.dat$`)

func archiveKey(at int64, id string) string {
	hash := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%013d-%x.dat", at, hash[:16])
}

// Keep the encrypted 0.8 session files unchanged. Rebuild the date/size index
// once, then use binary search for ranges. Summaries are bounded in memory and
// are never persisted as a second unencrypted index.
type archiveIndex struct {
	mu                 sync.Mutex
	ready              bool
	files              []archiveFile
	bytes              int64
	processed, deleted map[string]bool
	trimmedThrough     string
	summaries          map[string]map[string]any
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
	return key <= idx.trimmedThrough || idx.deleted[key]
}
func (idx *archiveIndex) insert(f archiveFile) {
	i := idx.position(f.key)
	idx.files = slices.Insert(idx.files, i, f)
	idx.bytes += f.size
}
func (idx *archiveIndex) cache(key string, row map[string]any) {
	if len(idx.summaries) >= 4096 {
		clear(idx.summaries)
	}
	idx.summaries[key] = row
	if _, exists := idx.terms[key]; !exists && len(idx.terms) < 65536 && idx.termBytes < 16<<20 {
		term := archiveSearchKey(row)
		if len(term) <= 4096 {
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
	files, err := os.ReadDir(filepath.Join(e.home, captureDir))
	if err != nil && !os.IsNotExist(err) {
		return errors.New("无法读取存档目录")
	}
	idx.files = nil
	idx.bytes = 0
	idx.summaries = map[string]map[string]any{}
	idx.terms = map[string]string{}
	idx.termBytes = 0
	idx.processed = map[string]bool{}
	idx.deleted = map[string]bool{}
	idx.pins = map[string]archivePin{}
	for _, entry := range files {
		if !entry.Type().IsRegular() || !captureKey.MatchString(entry.Name()) {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			return errors.New("无法读取存档大小")
		}
		idx.files = append(idx.files, newArchiveFile(entry.Name(), info.Size()))
		idx.bytes += info.Size()
	}
	if b, err := os.ReadFile(filepath.Join(e.home, capturePins)); err == nil {
		raw, err := e.openSettings(b)
		if err != nil || json.Unmarshal(raw, &idx.pins) != nil || idx.pins == nil {
			return errors.New("收藏分组无法解密或损坏")
		}
		for k := range idx.pins {
			if !idx.known(k) {
				delete(idx.pins, k)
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
func (e *Engine) deleteArchiveLocked(remove []archiveFile, retention bool) (int, error) {
	if len(remove) == 0 {
		return 0, nil
	}
	c := &e.captureWorkspace
	idx := &c.files
	start := idx.position(remove[0].key)
	count := 0
	pinsChanged := false
	var err error
	for _, f := range remove {
		if problem := os.Remove(filepath.Join(e.home, captureDir, f.key)); problem != nil && !os.IsNotExist(problem) {
			err = errors.New("部分存档无法删除，请检查目录权限")
			break
		}
		if gate := c.gate.Load(); gate != nil && f.at >= gate.since.UnixMilli() {
			// Automatic cleanup always removes a prefix. Keep a high-water
			// mark instead of one tombstone per flow for long-running captures.
			if retention {
				idx.trimmedThrough = f.key
			} else {
				idx.deleted[f.key] = true
			}
		}
		if _, pinned := idx.pins[f.key]; pinned {
			delete(idx.pins, f.key)
			pinsChanged = true
		}
		delete(idx.summaries, f.key)
		idx.termBytes -= len(idx.terms[f.key])
		delete(idx.terms, f.key)
		idx.bytes -= f.size
		count++
	}
	if start == 0 {
		clear(idx.files[:count])
		idx.files = idx.files[count:]
	} else {
		idx.files = slices.Delete(idx.files, start, start+count)
	}
	if pinsChanged {
		if saveErr := e.savePinsLocked(idx.pins); saveErr != nil {
			return count, saveErr
		}
	}
	return count, err
}
func (e *Engine) trimArchiveLocked(now time.Time) error {
	idx := &e.captureWorkspace.files
	limit := int64(idx.limits.MaxMiB) << 20
	cutoff := idx.cutoff(now)
	remaining := idx.bytes
	end := 0
	for _, f := range idx.files {
		if f.at >= cutoff && (limit == 0 || remaining <= limit) {
			break
		}
		remaining -= f.size
		end++
	}
	removed, err := e.deleteArchiveLocked(idx.files[:end], true)
	e.captureWorkspace.stats.expired.Add(uint64(removed))
	return err
}

func (e *Engine) readArchivedSession(key string) (service.HTTPSessionDTO, error) {
	var row service.HTTPSessionDTO
	invalid := errors.New("记录已删除、损坏或无法解密")
	if !captureKey.MatchString(key) {
		return row, invalid
	}
	data, err := os.ReadFile(filepath.Join(e.home, captureDir, key))
	if err != nil {
		return row, invalid
	}
	data, err = e.openSettings(data)
	if err != nil {
		return row, invalid
	}
	defer clear(data)
	if json.Unmarshal(data, &row) != nil {
		return row, invalid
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

func (e *Engine) archiveRow(f archiveFile) map[string]any {
	idx := &e.captureWorkspace.files
	idx.mu.Lock()
	cached := idx.summaries[f.key]
	idx.mu.Unlock()
	if cached != nil {
		return cached
	}
	item, err := e.readArchivedSession(f.key)
	if err != nil {
		return map[string]any{"key": f.key, "at": f.at, "unavailable": true}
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
		ids[pin.ID] = pin.Group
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
		count, err := e.deleteArchiveLocked(idx.between(q.From, q.Until), false)
		return map[string]any{"total": count}, err
	}
	const size = 30
	page := max(1, q.Page)
	selected := idx.between(q.From, q.Until)
	count := len(selected)
	search := strings.ToLower(strings.TrimSpace(q.Search))
	// The ordinary unfiltered list fetches only a single page, regardless of
	// directory size. Slow cold-start text queries never hold the writer lock.
	if !q.Favorites && search == "" {
		end := max(0, count-(page-1)*size)
		selected = selected[max(0, end-size):end]
	}
	selected = slices.Clone(selected)
	var pins map[string]archivePin
	if len(idx.pins) <= len(selected) {
		pins = maps.Clone(idx.pins)
	} else {
		pins = make(map[string]archivePin, len(selected))
		for _, f := range selected {
			if pin, ok := idx.pins[f.key]; ok {
				pins[f.key] = pin
			}
		}
	}
	idx.mu.Unlock()
	rows := make([]any, 0, size)
	if q.Favorites || search != "" {
		count = 0
	}
	for i := len(selected) - 1; i >= 0; i-- {
		f := selected[i]
		pin, pinned := pins[f.key]
		if q.Favorites && (!pinned || q.Group != "" && pin.Group != q.Group) {
			continue
		}
		var summary map[string]any
		if search != "" {
			idx.mu.Lock()
			term, ok := idx.terms[f.key]
			idx.mu.Unlock()
			if !ok {
				summary = e.archiveRow(f)
				term = archiveSearchKey(summary)
			}
			if !strings.Contains(term, search) {
				continue
			}
		}
		if q.Favorites || search != "" {
			count++
			if count <= (page-1)*size || count > page*size {
				continue
			}
		}
		if summary == nil {
			summary = e.archiveRow(f)
		}
		if pinned {
			summary = maps.Clone(summary)
			summary["group"] = pin.Group
		}
		rows = append(rows, summary)
	}
	return map[string]any{"rows": rows, "total": count, "size": size, "page": page}, nil
}
