package engine

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"

	"github.com/mintfog/sniffy/internal/service"
)

// File names expose only the request timestamp and an opaque digest. Never
// include a hostname, URL, path, user name or process in the directory index.
const captureDir = "http-history"

var captureKey = regexp.MustCompile(`^[0-9]{13}-[0-9a-f]{32}\.dat$`)

func archiveKey(at int64, id string) string {
	hash := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%013d-%x.dat", at, hash[:16])
}
func (e *Engine) archiveSession(id string) {
	c := &e.captureWorkspace
	if !c.enabled.Load() {
		return
	}
	meta, ok := e.app.Service.SessionMetadata(id)
	if !ok {
		return
	}
	at := meta.RequestAt.UnixMilli()
	key := archiveKey(at, id)
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.enabled.Load() || meta.RequestAt.Before(c.since) || c.deleted[key] {
		return
	}
	dir := filepath.Join(e.home, captureDir)
	if _, err := os.Stat(filepath.Join(dir, key)); err == nil {
		return
	}
	row, ok := e.app.Service.Session(id)
	if !ok || row.Status == "pending" {
		return
	}
	if err := e.saveArchivedSession(key, row); err != nil {
		c.problem = "存档写入失败，请检查磁盘空间和本机密钥"
	}
}
func (e *Engine) saveArchivedSession(key string, row service.HTTPSessionDTO) error {
	if !captureKey.MatchString(key) {
		return errors.New("历史记录索引无效")
	}
	dir := filepath.Join(e.home, captureDir)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	row.IconData, row.ProcessPath, row.ProcessUser = "", "", ""
	plain, err := json.Marshal(row)
	if err != nil {
		return err
	}
	defer clear(plain)
	return e.writeRouting(filepath.Join(captureDir, key), plain)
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
func (e *Engine) captureArchive(q workspaceRequest) (any, error) {
	if q.Action == "read" {
		return e.readArchivedSession(q.Key)
	}
	if q.From < 0 || q.Until < 0 || (q.Until > 0 && q.From >= q.Until) || q.Page < 0 || q.Page > 100000000 {
		return nil, errors.New("日期范围或页码无效")
	}
	if q.Action == "clean" && q.Until <= 0 {
		return nil, errors.New("清理时必须指定截止日期")
	}
	dir := filepath.Join(e.home, captureDir)
	files, err := os.ReadDir(dir)
	if err != nil && !os.IsNotExist(err) {
		return nil, errors.New("无法读取存档目录")
	}
	rows := []any{}
	const size = 30
	page := max(1, q.Page)
	count := 0
	for i := len(files) - 1; i >= 0; i-- {
		f := files[i]
		key := f.Name()
		if !f.Type().IsRegular() || !captureKey.MatchString(key) {
			continue
		}
		at, _ := strconv.ParseInt(key[:13], 10, 64)
		if at < q.From || q.Until > 0 && at >= q.Until {
			continue
		}
		count++
		if q.Action == "clean" {
			if err := os.Remove(filepath.Join(dir, key)); err != nil {
				return nil, errors.New("部分文件无法删除，请刷新存档")
			}
			if at >= e.captureWorkspace.since.UnixMilli() && e.captureWorkspace.deleted != nil {
				e.captureWorkspace.deleted[key] = true
			}
			continue
		}
		if count <= (page-1)*size || count > page*size {
			continue
		}
		item, err := e.readArchivedSession(key)
		if err != nil {
			rows = append(rows, map[string]any{"key": key, "at": at, "unavailable": true})
			continue
		}
		summary := map[string]any{"id": item.ID, "key": key, "at": at, "processName": item.ProcessName,
			"request":  map[string]any{"method": item.Request.Method, "url": item.Request.URL, "host": item.Request.Host, "path": item.Request.Path},
			"duration": item.Duration, "status": item.Status}
		if item.Response != nil {
			summary["response"] = map[string]int{"status": item.Response.Status}
		}
		rows = append(rows, summary)
	}
	return map[string]any{"rows": rows, "total": count, "size": size, "page": page}, nil
}
