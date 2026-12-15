//go:build linux && fnos

package engine

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Use only host-installed tools, never an executable or command supplied by the UI.
func fnUSB(w http.ResponseWriter, r *http.Request) (*fnPhone, func(), error) {
	var cmd struct {
		Harmony      bool
		Serial, Code string
	}
	invalid := errors.New("请检查配对码和设备序列号")
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&cmd) != nil ||
		!regexp.MustCompile(`^[a-zA-Z0-9_.:-]{0,128}$`).MatchString(cmd.Serial) || strings.HasPrefix(cmd.Serial, "-") ||
		!regexp.MustCompile(`^[0-9]{1,5}-[0-9]{8}$`).MatchString(cmd.Code) {
		return nil, nil, invalid
	}
	port, pin, _ := strings.Cut(cmd.Code, "-")
	n, err := strconv.ParseUint(port, 10, 16)
	if err != nil || n == 0 {
		return nil, nil, invalid
	}
	name, flag := "adb", "-s"
	if cmd.Harmony {
		name, flag = "hdc", "-t"
	}
	tool, err := exec.LookPath(name)
	if err != nil {
		return nil, nil, errors.New("请在 NAS 安装 " + name + " 并允许应用用户访问 USB 设备")
	}
	run := func(args ...string) (string, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		if cmd.Serial != "" {
			args = append([]string{flag, cmd.Serial}, args...)
		}
		b, err := exec.CommandContext(ctx, tool, args...).Output()
		return strings.TrimSpace(string(b)), err
	}
	remote := "tcp:" + port
	var local string
	fail := errors.New("USB 转发失败，请确认设备已授权 NAS，多台设备请指定序列号")
	if cmd.Harmony {
		ln, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return nil, nil, fail
		}
		local = strconv.Itoa(ln.Addr().(*net.TCPAddr).Port)
		ln.Close()
		msg, err := run("fport", "tcp:"+local, remote)
		if err != nil || !regexp.MustCompile(`(?i)Forwardport result:\s*OK|\bsuccess(fully)?\b`).MatchString(msg) {
			return nil, nil, fail
		}
	} else {
		local, err = run("forward", "tcp:0", remote)
		num, parseErr := strconv.ParseUint(local, 10, 16)
		if err != nil || parseErr != nil || num == 0 {
			return nil, nil, fail
		}
	}
	cleanup := func() {
		if cmd.Harmony {
			run("fport", "rm", "tcp:"+local, remote)
		} else {
			run("forward", "--remove", "tcp:"+local)
		}
	}
	base := "https://127.0.0.1:" + local
	ctx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "POST", base+"/usb", nil)
	req.Header.Set("X-FlowLens-Pin", pin)
	req.Header.Set("X-Procs-Pin", pin)
	// The one-use code is exchanged only on our loopback USB forward. All
	// subsequent requests pin the certificate supplied by the device.
	tr := &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS13, InsecureSkipVerify: true}, DisableKeepAlives: true}
	res, err := tr.RoundTrip(req)
	if err == nil {
		defer res.Body.Close()
		var reply struct{ Data map[string]string }
		if res.StatusCode == 200 && json.NewDecoder(io.LimitReader(res.Body, 4096)).Decode(&reply) == nil && reply.Data != nil {
			reply.Data["base"] = base
			if phone, err := newFnPhone(reply.Data, true); err == nil {
				return phone, cleanup, nil
			}
		}
	}
	cleanup()
	return nil, nil, errors.New("配对失败，请在手机上重新开启 USB 联动")
}
