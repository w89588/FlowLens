//go:build linux && fnos

package engine

import (
	"io"
	"io/fs"
	"mime"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
)

// The entry document is always fresh. Only versioned, packaged files can
// be reused without contacting the NAS. RPCs never enter this handler.
func fnAssets(dir string) http.Handler {
	root := os.DirFS(dir)
	files := http.FileServer(http.FS(root))
	prefix := "/v" + Version + "/"
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		name := r.URL.Path
		if name == "/" {
			files.ServeHTTP(w, r)
			return
		}
		file, ok := strings.CutPrefix(name, prefix)
		if !ok || !fs.ValidPath(file) || file == "." || file == "index.html" || strings.HasSuffix(file, ".gz") {
			http.NotFound(w, r)
			return
		}
		info, err := fs.Stat(root, file)
		if err != nil || !info.Mode().IsRegular() {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "private, max-age=31536000, immutable")
		w.Header().Add("Vary", "Accept-Encoding")
		if acceptsGzip(r.Header.Get("Accept-Encoding")) && r.Header.Get("Range") == "" {
			if compressed, err := root.Open(file + ".gz"); err == nil {
				defer compressed.Close()
				if info, err := compressed.Stat(); err == nil {
					w.Header().Set("Content-Type", mime.TypeByExtension(path.Ext(file)))
					w.Header().Set("Content-Encoding", "gzip")
					w.Header().Set("Content-Length", strconv.FormatInt(info.Size(), 10))
					if r.Method != "HEAD" {
						_, _ = io.Copy(w, compressed)
					}
					return
				}
			}
		}
		r.URL.Path = "/" + file
		files.ServeHTTP(w, r)
	})
}

func acceptsGzip(header string) bool {
	for _, value := range strings.Split(header, ",") {
		encoding, params, weighted := strings.Cut(value, ";")
		if !strings.EqualFold(strings.TrimSpace(encoding), "gzip") {
			continue
		}
		if !weighted {
			return true
		}
		q, err := strconv.ParseFloat(strings.TrimPrefix(strings.TrimSpace(params), "q="), 64)
		return err == nil && q > 0 && q <= 1
	}
	return false
}
