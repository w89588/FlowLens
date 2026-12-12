package engine

import (
	"errors"
	"io"
	"time"

	"github.com/metacubex/mihomo/config"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

type activeProfileConfig = config.Config

var errTrialActive = errors.New("配置正在试运行，请先保留或回退")

type profileTrial struct {
	prior    Profile
	fallback *config.Config
	rules    ruleCounters
	names    []string
	until    time.Time
	timer    *time.Timer
}

func (e *Engine) trialUntil() int64 {
	if e.trial == nil {
		return 0
	}
	return e.trial.until.UnixMilli()
}

func hasManagedProviders(cfg *config.Config) bool {
	for _, p := range cfg.Providers {
		if p.VehicleType() == P.HTTP || p.VehicleType() == P.File {
			return true
		}
	}
	for _, p := range cfg.RuleProviders {
		if p.VehicleType() == P.HTTP || p.VehicleType() == P.File {
			return true
		}
	}
	return false
}

// Each compilation owns its providers. Close retired timers explicitly even
// when long-lived connections are still holding old proxy references.
func closeProviders(cfg *config.Config) {
	if cfg == nil {
		return
	}
	for _, p := range cfg.Providers {
		if c, ok := p.(io.Closer); ok {
			_ = c.Close()
		}
	}
	for _, p := range cfg.RuleProviders {
		if c, ok := p.(io.Closer); ok {
			_ = c.Close()
		}
	}
}

func (e *Engine) restoreProfile(cfg *config.Config, rules ruleCounters, prior Profile, names []string) error {
	defer closeProviders(e.liveConfig)
	defer config.SetProxyNameList(names)
	// The restored wrappers retain their counters, including their time origin.
	e.ruleStats = rules
	if cfg == nil {
		e.liveConfig = nil
		tunnel.OnSuspend()
		e.warning = "配置依赖不可用，网络入口保持关闭"
		return errors.New(e.warning)
	}
	if err := e.activateProfile(cfg, prior, true); err != nil {
		e.warning = "已回退配置，但原提供器不可用，网络入口保持关闭"
		return errors.New(e.warning)
	}
	return nil
}

// A trial never writes the candidate. Process death, an unconfirmed close and
// a failed commit all leave routing.json pointing to the last committed state.
func (e *Engine) beginTrial(p Profile, seconds int) error {
	if e.trial != nil {
		return errTrialActive
	}
	if seconds < 30 || seconds > 300 {
		return errors.New("试运行时长应为 30 至 300 秒")
	}
	if sameRouting(p, e.profile) {
		return errors.New("请先修改配置再试运行")
	}
	tr := &profileTrial{prior: e.profile, fallback: e.liveConfig, rules: e.ruleStats, names: config.GetProxyNameList()}
	if tr.fallback == nil || tunnel.Status() != tunnel.Running {
		return errors.New("当前配置无法重新加载，暂不能试运行")
	}
	cfg, err := compileScopedProfile(p, e.library.Active)
	if err != nil {
		config.SetProxyNameList(tr.names)
		return err
	}
	if err = e.activateProfile(cfg, p, false); err != nil {
		_ = e.restoreProfile(tr.fallback, tr.rules, tr.prior, tr.names)
		return err
	}
	e.profile = p
	e.reconcileAppScope()
	tr.until = time.Now().Add(time.Duration(seconds) * time.Second)
	e.trial = tr
	tr.timer = time.AfterFunc(time.Until(tr.until), func() {
		e.mu.Lock()
		defer e.mu.Unlock()
		if e.trial == tr {
			_ = e.finishTrial(false)
		}
	})
	return nil
}

// Called with Engine.mu held. The timer and the UI resolve the same trial
// under this lock. A late confirmation cannot keep an expired candidate.
func (e *Engine) finishTrial(keep bool) error {
	tr := e.trial
	if tr == nil {
		return errors.New("试运行已结束，请重新载入")
	}
	tr.timer.Stop()
	candidate := e.profile
	e.profile, e.trial = tr.prior, nil
	var err error
	if keep {
		if !time.Now().Before(tr.until) {
			err = errors.New("试运行已到期，已恢复原配置")
		} else {
			err = e.save(candidate)
		}
		if err == nil {
			e.profile = candidate
			closeProviders(tr.fallback)
			return nil
		}
	}
	restoreErr := e.restoreProfile(tr.fallback, tr.rules, tr.prior, tr.names)
	e.reconcileAppScope()
	if restoreErr != nil {
		return restoreErr
	}
	return err
}

func (e *Engine) stopTrial() {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.trial != nil {
		e.trial.timer.Stop()
		closeProviders(e.trial.fallback)
		e.profile = e.trial.prior
		e.trial = nil
	}
}
