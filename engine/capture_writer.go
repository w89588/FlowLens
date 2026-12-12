package engine

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"sync/atomic"
	"time"

	"github.com/mintfog/sniffy/internal/service"
)

type archiveJob struct {
	id       string
	gate     *archiveGate
	recovery bool
}
type archiveStats struct {
	overflow, missed, filtered, failed, written, recovered, expired atomic.Uint64
}

func (c *captureWorkspace) archiveStatus() map[string]any {
	idx := &c.files
	idx.mu.Lock()
	defer idx.mu.Unlock()
	s := &c.stats
	return map[string]any{
		"queued": len(c.queue), "capacity": cap(c.queue), "overflow": s.overflow.Load(), "missed": s.missed.Load(),
		"failed": s.failed.Load(), "written": s.written.Load(), "filtered": s.filtered.Load(), "recovered": s.recovered.Load(),
		"expired": s.expired.Load(), "bytes": idx.bytes, "count": len(idx.files),
	}
}

func (e *Engine) changeArchive(settings captureSettings) error {
	c := &e.captureWorkspace
	p := settings.Policy
	if p.Mode == "" {
		return errors.New("请选择保存策略")
	}
	gate, err := compileArchivePolicy(p)
	if err != nil {
		return err
	}
	// Copy even when called in-process. The rule used by workers must never
	// share mutable arrays with a temporary UI request or a display policy.
	if p.Filter != nil {
		encoded, _ := json.Marshal(p.Filter)
		var copy displayFilters
		if err = json.Unmarshal(encoded, &copy); err != nil {
			return err
		}
		p.Filter = copy
		settings.Policy = p
	}
	idx := &c.files
	idx.mu.Lock()
	defer idx.mu.Unlock()
	if err = e.loadArchiveIndexLocked(); err != nil {
		return err
	}
	previous := c.settings
	if err = e.saveCaptureSettings(settings); err != nil {
		return err
	}
	idx.limits = p
	if !settings.Archive {
		c.enabled.Store(false)
		c.gate.Store(nil)
	} else {
		if !previous.Archive || previous.Policy.Mode != p.Mode || !sameValue(previous.Policy.Filter, p.Filter) {
			gate.since = time.Now()
			c.gate.Store(gate)
			idx.deleted = nil
			idx.trimmedThrough = ""
			clear(idx.processed)
			clear(idx.previous)
		}
		c.enabled.Store(true)
	}
	c.problem = ""
	if err = e.trimArchiveLocked(time.Now()); err != nil {
		c.problem = err.Error()
	}
	return nil
}

// Keep all session reads, encryption, disk IO and recovery outside the bus.
func (e *Engine) archiveFlow(id string) {
	c := &e.captureWorkspace
	gate := c.gate.Load()
	if !c.enabled.Load() || gate == nil || id == "" {
		return
	}
	select {
	case c.queue <- archiveJob{id: id, gate: gate}:
	default:
		c.stats.overflow.Add(1)
	}
}
func (e *Engine) startArchiveWorkers(ctx context.Context) {
	c := &e.captureWorkspace
	c.files.limits = c.settings.Policy
	var workers sync.WaitGroup
	ready := make(chan struct{})
	if c.settings.Archive || c.settings.Policy.Days > 0 || c.settings.Policy.MaxMiB > 0 {
		// Enumerating an old archive must not delay startup of the proxy.
		// Keep new events in the bounded queue while the index is prepared.
		workers.Go(func() {
			defer close(ready)
			c.mu.Lock()
			defer c.mu.Unlock()
			c.files.mu.Lock()
			defer c.files.mu.Unlock()
			if err := e.loadArchiveIndexLocked(); err != nil {
				c.problem = err.Error()
				c.settings.Archive = false
				c.enabled.Store(false)
				c.gate.Store(nil)
			} else if err = e.trimArchiveLocked(time.Now()); err != nil {
				c.problem = err.Error()
			}
		})
	} else {
		close(ready)
	}
	for range min(4, max(2, runtime.GOMAXPROCS(0))) {
		workers.Go(func() {
			<-ready
			for {
				select {
				case <-ctx.Done():
					return
				case job := <-c.queue:
					e.consumeArchive(job)
				}
			}
		})
	}
	go func() {
		defer close(c.done)
		defer workers.Wait()
		recovery := time.NewTicker(10 * time.Second)
		expiry := time.NewTicker(30 * time.Minute)
		defer recovery.Stop()
		defer expiry.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-c.trim:
				idx := &c.files
				idx.mu.Lock()
				if idx.ready && e.trimArchiveLocked(time.Now()) != nil {
					c.stats.failed.Add(1)
				}
				idx.mu.Unlock()
			case <-expiry.C:
				idx := &c.files
				idx.mu.Lock()
				if idx.ready && e.trimArchiveLocked(time.Now()) != nil {
					c.stats.failed.Add(1)
				}
				idx.mu.Unlock()
			case <-recovery.C:
				e.recoverArchive()
			}
		}
	}()
}

func (e *Engine) recoverArchive() {
	c := &e.captureWorkspace
	gate := c.gate.Load()
	if e.app == nil || !c.enabled.Load() || gate == nil || len(c.queue) > cap(c.queue)/2 {
		return
	}
	// No request body is materialized during reconciliation. Stop as soon
	// as spare queue capacity drops below half so new completions take priority.
	ids := e.app.Service.SessionIDs()
	for _, id := range ids[:min(len(ids), 2048)] {
		if !c.enabled.Load() || len(c.queue) >= cap(c.queue)/2 || gate != c.gate.Load() {
			return
		}
		idx := &c.files
		idx.mu.Lock()
		done := idx.processed[id] || idx.previous[id]
		idx.mu.Unlock()
		if done {
			continue
		}
		select {
		case c.queue <- archiveJob{id: id, gate: gate, recovery: true}:
		default:
			return
		}
	}
}

// Keep two generations so a rollover never forgets the latest 2048 sessions
// checked by recovery. Clearing all IDs at once counted filtered records twice.
func (idx *archiveIndex) remember(id string) {
	if len(idx.processed) >= 4096 {
		clear(idx.previous)
		idx.previous, idx.processed = idx.processed, idx.previous
	}
	idx.processed[id] = true
}

func (e *Engine) consumeArchive(job archiveJob) {
	c := &e.captureWorkspace
	gate := job.gate
	if gate == nil || c.gate.Load() != gate || !c.enabled.Load() || e.app == nil {
		return
	}
	meta, ok := e.app.Service.SessionMetadata(job.id)
	if !ok {
		c.stats.missed.Add(1)
		return
	}
	if meta.RequestAt.Before(gate.since) {
		return
	}
	key := archiveKey(meta.RequestAt.UnixMilli(), job.id)
	idx := &c.files
	idx.mu.Lock()
	if gate != c.gate.Load() || idx.processed[job.id] || idx.previous[job.id] || idx.removed(key) || idx.known(key) {
		idx.mu.Unlock()
		return
	}
	idx.remember(job.id)
	idx.mu.Unlock()
	failed := func() {
		idx.mu.Lock()
		if c.gate.Load() == gate {
			delete(idx.processed, job.id)
			delete(idx.previous, job.id)
		}
		idx.mu.Unlock()
	}
	row, ok := e.app.Service.SessionWithBodyPreviews(job.id, false, false)
	if !ok || row.Status == "pending" {
		failed()
		return
	}
	row.ProcessName = e.archiveProcess(job.id, row.ProcessName)
	if !gate.match(row) {
		// Process information may arrive after the completion event. Missing
		// constrained metadata must fail closed and can be retried in recovery.
		if row.ProcessName == "" && len(gate.filter["apps"])+len(gate.filter["excludeApps"]) > 0 {
			failed()
		}
		c.stats.filtered.Add(1)
		return
	}
	full, ok := e.app.Service.Session(job.id)
	if !ok {
		c.stats.missed.Add(1)
		return
	}
	full.ProcessName = row.ProcessName
	if full.Status == "pending" || !gate.match(full) {
		c.stats.filtered.Add(1)
		return
	}
	if err := e.commitArchivedSession(key, full, gate, job.recovery); err != nil {
		c.stats.failed.Add(1)
		failed()
	}
}

func (e *Engine) commitArchivedSession(key string, row service.HTTPSessionDTO, gate *archiveGate, recovery bool) error {
	if !captureKey.MatchString(key) || gate == nil {
		return errors.New("历史记录索引无效")
	}
	row.IconData, row.ProcessPath, row.ProcessUser = "", "", ""
	plain, err := json.Marshal(row)
	if err != nil {
		return err
	}
	encoded, err := e.sealSettings(plain)
	clear(plain)
	if err != nil {
		return err
	}
	c := &e.captureWorkspace
	idx := &c.files
	idx.mu.Lock()
	defer idx.mu.Unlock()
	if gate != c.gate.Load() || !c.enabled.Load() {
		return nil
	}
	if err = e.loadArchiveIndexLocked(); err != nil {
		return err
	}
	if idx.known(key) || idx.removed(key) {
		return nil
	}
	file := newArchiveFile(key, int64(len(encoded)))
	if idx.limits.MaxMiB > 0 && file.size > int64(idx.limits.MaxMiB)<<20 || file.at < idx.cutoff(time.Now()) {
		c.stats.expired.Add(1)
		return nil
	}
	dir := filepath.Join(e.home, captureDir)
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	path := filepath.Join(dir, key)
	if err = os.WriteFile(path+".new", encoded, 0600); err != nil {
		return err
	}
	if err = os.Rename(path+".new", path); err != nil {
		return err
	}
	idx.insert(file)
	idx.cache(key, archiveSummary(key, file.at, row))
	c.stats.written.Add(1)
	if recovery {
		c.stats.recovered.Add(1)
	}
	return e.trimArchiveLocked(time.Now())
}
