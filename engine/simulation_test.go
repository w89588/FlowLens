package engine

import (
	"github.com/metacubex/mihomo/config"
	"strings"
	"testing"
)

func inspectSample(t *testing.T, text, host string) map[string]any {
	t.Helper()
	previous := config.GetProxyNameList()
	defer config.SetProxyNameList(previous)
	p := Profile{YAML: text}
	raw, err := rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := compileProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	e := Engine{profile: p}
	out, err := e.simulate(cfg, routeSample{Trace: true, Host: host, Process: "app.exe"}, raw, raw)
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func TestSimulationPassRuleAndPass(t *testing.T) {
	const profile = `mode: rule
proxy-groups:
  - {name: route, type: select, proxies: [WHAT]}
sub-rules:
  inspect:
    - MATCH,route
    - MATCH,REJECT
rules:
  - SUB-RULE,(DOMAIN,a.example.org),inspect
  - MATCH,DIRECT
`
	for target, want := range map[string]string{"PASS-RULE": "REJECT", "PASS": "DIRECT"} {
		result := inspectSample(t, strings.Replace(profile, "WHAT", target, 1), "a.example.org")
		if result["result"] != want || result["complete"] != true {
			t.Errorf("%s %v", target, result)
		}
	}
}

func TestSimulationMissingNestedMetadata(t *testing.T) {
	for _, rule := range []string{
		"AND,((DOMAIN,a.example.org),(IN-TYPE,HTTP)),REJECT",
		"NOT,((SRC-IP-CIDR,10.0.0.0/8)),REJECT",
		"OR,((DOMAIN,b.example.org),(PROCESS-PATH-WILDCARD,*)),REJECT",
		"AND,((NETWORK,TCP),(NOT,((IN-TYPE,SOCKS5)))),REJECT",
		"NOT,((IP-CIDR,10.0.0.0/8,no-resolve)),REJECT",
	} {
		out := inspectSample(t, "mode: rule\nrules:\n  - "+rule+"\n  - MATCH,DIRECT\n", "a.example.org")
		if out["complete"] != false || out["result"] != "DIRECT" {
			t.Errorf("%s %+v", rule, out)
		}
	}
	// The unknown IN-TYPE branch is not evaluated.
	out := inspectSample(t, "mode: rule\nrules:\n  - OR,((DOMAIN,a.example.org),(IN-TYPE,HTTP)),REJECT\n  - MATCH,DIRECT\n", "a.example.org")
	if out["complete"] != true || out["result"] != "REJECT" {
		t.Fatal(out)
	}
}

func TestSimulationMissingSubRuleState(t *testing.T) {
	const profile = `mode: rule
rule-providers:
  list:
    type: inline
    behavior: domain
    payload:
      - a.example.org
sub-rules:
  inspect:
    - WHEN,REJECT
    - MATCH,DIRECT
rules:
  - SUB-RULE,(DOMAIN,a.example.org),inspect
  - MATCH,DIRECT
`
	for _, rule := range []string{"IN-TYPE,HTTP", "RULE-SET,list"} {
		text := strings.Replace(profile, "WHEN", rule, 1)
		out := inspectSample(t, text, "a.example.org")
		if out["complete"] != false || out["result"] != "DIRECT" {
			t.Errorf("%s %v", rule, out)
		}
		out = inspectSample(t, text, "b.example.org")
		if out["complete"] != true || out["result"] != "DIRECT" {
			t.Errorf("%s %v", rule, out)
		}
	}
}
