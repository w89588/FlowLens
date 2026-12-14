//go:build !android

package engine

import (
	"bytes"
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

// On Linux the account boundary protects the key. The HarmonyOS host
// installs a HUKS-derived key wrapper before opening the configuration.
var keyMu sync.Mutex
var settingsKeyWrapper cipher.AEAD

const wrapDomain = "FlowLens/settings.key/v1"

func wrapLocalKey(key []byte) []byte {
	if settingsKeyWrapper == nil {
		return key
	}
	return settingsKeyWrapper.Seal(nil, nil, key, []byte(wrapDomain))
}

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
		if _, err = f.Write(wrapLocalKey(key)); err == nil {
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
	if !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || (st.Size() != 32 && (settingsKeyWrapper == nil || st.Size() != int64(32+settingsKeyWrapper.Overhead()))) || st.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) {
		return nil, errors.New("配置密钥格式或权限无效")
	}
	key := make([]byte, st.Size())
	if _, err = io.ReadFull(f, key); err != nil {
		return nil, err
	}
	if settingsKeyWrapper == nil {
		return key, nil
	}
	if len(key) != 32 {
		return settingsKeyWrapper.Open(nil, nil, key, []byte(wrapDomain))
	}
	// Migrate the original 0.17 sandbox key. Verify and sync the replacement
	// before the atomic rename. An interrupted migration leaves a usable key.
	wrapped := wrapLocalKey(key)
	check, err := settingsKeyWrapper.Open(nil, nil, wrapped, []byte(wrapDomain))
	if err != nil || !bytes.Equal(check, key) {
		return nil, errors.New("系统密钥校验失败")
	}
	clear(check)
	tmp, err := os.CreateTemp(dir, ".key-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(tmp.Name())
	if _, err = tmp.Write(wrapped); err == nil {
		err = tmp.Sync()
	}
	if err = errors.Join(err, tmp.Close()); err != nil {
		return nil, err
	}
	if err = os.Rename(tmp.Name(), path); err != nil {
		return nil, err
	}
	return key, nil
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
	plain, err := a.Open(nil, nil, data, []byte(localHeader))
	if err != nil {
		return a.Open(nil, nil, data, []byte(legacyLocalHeader))
	}
	return plain, nil
}
