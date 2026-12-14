package engine

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"unicode/utf8"

	"golang.org/x/crypto/scrypt"
)

// On-device encryption is deliberately independent of portable backup keys.
const localHeader = "FLOWLENS-LOCAL\x01"
const backupHeader = "FLOWLENS-BACKUP\x01"
const legacyLocalHeader = "PROCS-LOCAL\x01"
const legacyBackupHeader = "PROCS-BACKUP\x01"

func settingsHeader(data []byte) string {
	for _, h := range []string{localHeader, legacyLocalHeader} {
		if bytes.HasPrefix(data, []byte(h)) {
			return h
		}
	}
	return ""
}

const backupLimit = 64 << 20

func (e *Engine) sealSettings(plain []byte) ([]byte, error) {
	if len(plain) == 0 {
		return nil, errors.New("不能保存空配置")
	}
	encrypted, err := localCrypt(plain, true)
	if err != nil || len(encrypted) == 0 {
		return nil, errors.New("无法使用系统密钥加密配置，未保存")
	}
	return append([]byte(localHeader), encrypted...), nil
}

func (e *Engine) openSettings(data []byte) ([]byte, error) {
	header := settingsHeader(data)
	if header == "" {
		// Migration from v0.3 and earlier. Never reinterpret corrupt ciphertext.
		if bytes.HasPrefix(bytes.TrimSpace(data), []byte("{")) && json.Valid(data) {
			return data, nil
		}
		return nil, errors.New("本机配置格式损坏，原件已保留")
	}
	plain, err := localCrypt(data[len(header):], false)
	if err != nil || len(plain) == 0 {
		return nil, errors.New("系统密钥无法解密配置，请在原设备和用户下导出备份")
	}
	return plain, nil
}

func portableCrypt(data []byte, pass string, seal bool) ([]byte, error) {
	if utf8.RuneCountInString(pass) < 10 || len(pass) > 1024 {
		return nil, errors.New("备份密码至少 10 个字符，最多 1024 字节")
	}
	invalid := errors.New("备份文件损坏、版本不兼容或密码错误")
	header := []byte(backupHeader)
	if len(data) > backupLimit {
		return nil, errors.New("备份超过 64 MiB，请先清理不需要的历史版本")
	}
	var salt []byte
	if seal {
		salt = make([]byte, 16)
		if _, err := rand.Read(salt); err != nil {
			return nil, err
		}
	} else {
		// Backups authenticate the exact original header as additional data.
		if bytes.HasPrefix(data, []byte(legacyBackupHeader)) {
			header = []byte(legacyBackupHeader)
		}
		if !bytes.HasPrefix(data, header) || len(data) < len(header)+16+12+16 {
			return nil, invalid
		}
		salt = data[len(header) : len(header)+16]
		data = data[len(header)+16:]
	}
	key, err := scrypt.Key([]byte(pass), salt, 1<<15, 8, 1, 32)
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
		if len(data)+a.Overhead()+len(header)+len(salt) > backupLimit {
			return nil, errors.New("备份超过 64 MiB")
		}
		return a.Seal(append([]byte(backupHeader), salt...), nil, data, header), nil
	}
	out, err := a.Open(nil, nil, data, header)
	if err != nil {
		return nil, invalid
	}
	return out, nil
}

func (e *Engine) backupAPI(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Error(w, "POST required", 405)
		return
	}
	// The password is part of the local, authenticated request body, never the URL.
	var req struct {
		Action, Password string
		CurrentOnly      bool
		File             []byte
	}
	if json.NewDecoder(io.LimitReader(r.Body, 90<<20)).Decode(&req) != nil {
		send(w, nil, errors.New("无法读取备份请求"))
		return
	}
	switch req.Action {
	case "export":
		e.mu.Lock()
		b, err := e.exportProfiles(req.CurrentOnly)
		e.mu.Unlock()
		if err != nil {
			send(w, nil, err)
			return
		}
		defer clear(b)
		encrypted, err := portableCrypt(b, req.Password, true)
		e.logAction("/flowlens/backup", err)
		if err != nil {
			send(w, nil, err)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Write(encrypted)
	case "import":
		plain, err := portableCrypt(req.File, req.Password, false)
		if err != nil {
			send(w, nil, err)
			return
		}
		defer clear(plain)
		e.mu.Lock()
		defer e.mu.Unlock()
		if e.listener != nil {
			send(w, nil, errors.New("恢复配置库前请先停止代理"))
			return
		}
		err = e.importLibrary(plain)
		e.logAction("/flowlens/backup", err)
		send(w, nil, err)
	default:
		send(w, nil, errors.New("未知的备份操作"))
	}
}
