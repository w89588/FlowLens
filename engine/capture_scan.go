package engine

import (
	"context"
	"errors"
	"maps"
	"sort"
	"strings"
	"sync"
	"time"
)

const archivePageSize = 30
const archiveBatchSize = 64

// One bounded slice per call. Keys sort by request time, then a stable id
// digest. Continuing before the last inspected key survives inserts and
// deletes, even if several captures share a millisecond.
func (idx *archiveIndex) archiveRange(q workspaceRequest, before string) ([]archiveFile, int) {
	files := idx.between(q.From, q.Until)
	if q.Anchor != "" {
		files = files[:sort.Search(len(files), func(i int) bool { return files[i].key > q.Anchor })]
	}
	count := len(files)
	if before != "" {
		files = files[:sort.Search(len(files), func(i int) bool { return files[i].key >= before })]
	}
	return files, count
}

type archiveCandidate struct {
	file archiveFile
	row  map[string]any
	test bool
}

// Limit simultaneous platform key-store operations even if multiple windows
// request a cold page. No index lock is held across file reads or decryption.
var archiveReadSlots = make(chan struct{}, 4)

func (e *Engine) loadCandidates(ctx context.Context, items []archiveCandidate, search string) error {
	var wg sync.WaitGroup
	for i := range items {
		item := &items[i]
		if item.row != nil {
			continue
		}
		select {
		case <-ctx.Done():
			wg.Wait()
			return ctx.Err()
		case archiveReadSlots <- struct{}{}:
		}
		wg.Go(func() {
			defer func() { <-archiveReadSlots }()
			item.row = e.archiveRow(item.file)
		})
	}
	wg.Wait()
	for i := range items {
		item := &items[i]
		if item.test && !strings.Contains(archiveSearchKey(item.row), search) {
			item.row = nil
		}
	}
	return ctx.Err()
}

// Progressive queries stop at a complete page or after one short slice of
// cold reads. Existing callers can still ask for an exact total in one call.
func (e *Engine) queryArchive(q workspaceRequest) (any, error) {
	ctx := q.ctx
	if ctx == nil {
		ctx = context.Background()
	}
	if q.Limit < 0 || q.Limit > archivePageSize || q.Cursor != "" && !captureKey.MatchString(q.Cursor) || q.Anchor != "" && !captureKey.MatchString(q.Anchor) {
		return nil, errors.New("无效的历史分页参数")
	}
	page := max(q.Page, 1)
	limit := archivePageSize
	if q.Progressive && q.Limit > 0 {
		limit = q.Limit
	}
	search := strings.ToLower(strings.TrimSpace(q.Search))
	filtered := q.Favorites || search != ""
	before := q.Cursor
	skip := 0
	if !q.Progressive {
		skip = (page - 1) * archivePageSize
	}
	idx := &e.captureWorkspace.files
	rows := make([]any, 0, limit)
	start := time.Now()
	inspected, matched, total, remaining, cold := 0, 0, 0, 0, 0
	var batch [archiveBatchSize]archiveCandidate
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		idx.mu.Lock()
		files, count := idx.archiveRange(q, before)
		if q.Anchor == "" && len(files) > 0 {
			q.Anchor = files[len(files)-1].key
		}
		total = count
		if !filtered && skip > 0 {
			files = files[:max(0, len(files)-skip)]
			skip = 0
		}
		n := len(files)
		take := min(n, archiveBatchSize)
		if !filtered {
			take = min(take, limit-len(rows))
		}
		candidates := batch[:0]
		for i := n - 1; i >= n-take; i-- {
			f := files[i]
			before = f.key
			pin := idx.pins[f.key]
			if q.Favorites && (pin.Group == "" || q.Group != "" && pin.Group != q.Group) {
				continue
			}
			needsTest := false
			if search != "" {
				term, ok := idx.terms[f.key]
				if ok && !strings.Contains(term, search) {
					continue
				}
				needsTest = !ok
			}
			// Once a legacy page is full, known matches require only a count.
			if !q.Progressive && len(rows) == limit && !needsTest {
				matched++
				continue
			}
			row := idx.summaries[f.key]
			if row == nil {
				cold++
			}
			candidates = append(candidates, archiveCandidate{file: f, row: row, test: needsTest})
			if q.Progressive && (len(rows)+len(candidates) >= limit || cold >= archiveBatchSize) {
				take = n - i
				break
			}
		}
		idx.mu.Unlock()
		remaining = n - take
		inspected += take
		if err := e.loadCandidates(ctx, candidates, search); err != nil {
			return nil, err
		}
		for _, v := range candidates {
			if v.row == nil {
				continue
			}
			matched++
			if matched <= skip || len(rows) >= limit {
				continue
			}
			rows = append(rows, v.row)
		}
		if remaining == 0 || !filtered || q.Progressive && (len(rows) >= limit || cold >= archiveBatchSize || time.Since(start) >= 120*time.Millisecond) {
			break
		}
	}
	if filtered && !q.Progressive {
		total = matched
	}
	// A cleanup or favorite edit can complete while a page is being decrypted.
	// Re-check only the returned rows, never hand back a deleted session.
	idx.mu.Lock()
	visible := rows[:0]
	for _, value := range rows {
		row := value.(map[string]any)
		key := row["key"].(string)
		if !idx.known(key) {
			continue
		}
		group := idx.pins[key].Group
		if q.Favorites && (group == "" || q.Group != "" && group != q.Group) {
			continue
		}
		if group != "" {
			row = maps.Clone(row)
			row["group"] = group
		}
		visible = append(visible, row)
	}
	rows = visible
	idx.mu.Unlock()
	data := map[string]any{"rows": rows, "page": page, "size": archivePageSize, "total": total}
	if q.Progressive {
		data["more"] = remaining > 0
		data["cursor"] = before
		data["anchor"] = q.Anchor
		data["scanned"] = inspected
		data["remaining"] = remaining
		data["estimate"] = filtered
	}
	return data, nil
}
