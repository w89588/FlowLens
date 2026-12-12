package engine

import (
	"bytes"
	"testing"
)

func TestSettingsEncryption(t *testing.T) {
	e := &Engine{}
	original := []byte(`{"yaml":"secret-example-fixture"}`)
	local, err := e.sealSettings(original)
	if err != nil || bytes.Contains(local, original) {
		t.Fatalf("protection failed: %v", err)
	}
	for _, data := range [][]byte{local, original} {
		plain, err := e.openSettings(data)
		if err != nil || !bytes.Equal(plain, original) {
			t.Fatal(err)
		}
	}
	local[len(local)-1] ^= 1
	if _, err = e.openSettings(local); err == nil {
		t.Fatal("modified local data accepted")
	}
	const pass = "test password 1234"
	out, err := portableCrypt(original, pass, true)
	if err != nil || bytes.Contains(out, original) {
		t.Fatal("backup not sealed")
	}
	recovered, err := portableCrypt(out, pass, false)
	if err != nil || !bytes.Equal(recovered, original) {
		t.Fatal("backup failed", err)
	}
	if _, err = portableCrypt(out, pass+"?", false); err == nil {
		t.Fatal("bad password accepted")
	}
	out[len(out)-1] ^= 1
	if _, err = portableCrypt(out, pass, false); err == nil {
		t.Fatal("modified backup accepted")
	}
}
