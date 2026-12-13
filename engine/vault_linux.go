//go:build !android

package engine

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sync"
	"syscall"

	"github.com/mintfog/sniffy/internal/platform"
)

// Desktop user files and the HarmonyOS sandbox have no DPAPI/Android
// Keystore. Protect the local key with the OS account boundary. A copy of
// the entire directory (including this key) is not a password backup.
var keyMu sync.Mutex

func settingsKey(dir string, create bool) ([]byte, error) {
	keyMu.Lock()
	defer keyMu.Unlock()
	path := filepath.Join(dir, "settings.key")
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if errors.Is(err, os.ErrNotExist) && create {
		key := make([]byte, 32)
		if _, err = rand.Read(key); err != nil {
			return nil, err
		}
		f, err = os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return nil, err
		}
		if _, err = f.Write(key); err == nil {
			err = f.Sync()
		}
		if err = errors.Join(err, f.Close()); err != nil {
			_ = os.Remove(path)
			return nil, err
		}
		return key, nil
	}
	if err != nil {
		return nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || st.Size() != 32 || st.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) {
		return nil, errors.New("配置密钥格式或权限无效")
	}
	key := make([]byte, 32)
	_, err = io.ReadFull(f, key)
	return key, err
}

func localCrypt(data []byte, seal bool) ([]byte, error) {
	dir, err := platform.ConfigDir()
	if err != nil {
		return nil, err
	}
	key, err := settingsKey(dir, seal)
	if err != nil {
		return nil, err
	}
	defer clear(key)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	a, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, err
	}
	if seal {
		return a.Seal(nil, nil, data, []byte(localHeader)), nil
	}
	return a.Open(nil, nil, data, []byte(localHeader))
}
