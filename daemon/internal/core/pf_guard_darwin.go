//go:build darwin

package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	pfAnchorName    = "com.pax-connect"
	pfTokenFilename = "pf.token"
	pfMainConfPath  = "/etc/pf.conf"
)

var (
	pfTUNPattern   = regexp.MustCompile(`^utun[0-9]+$`)
	pfIfacePattern = regexp.MustCompile(`^[a-zA-Z0-9]+$`)
	pfTokenPattern = regexp.MustCompile(`(?m)^Token\s*:\s*([0-9]+)\s*$`)
	pfAnchorLine   = regexp.MustCompile(`(?m)^\s*anchor\s+"([^"]+)"`)
)

type pfGuard interface {
	Arm(tunIface string, physIfaces []string) error
	Disarm() error
	CleanupStale() error
	Close() error
}

type pfRunner func(ctx context.Context, stdin string, args ...string) (stdout, stderr string, err error)

func defaultPFRunner(ctx context.Context, stdin string, args ...string) (string, string, error) {
	cmd := exec.CommandContext(ctx, "/sbin/pfctl", args...)
	if stdin != "" {
		cmd.Stdin = strings.NewReader(stdin)
	}
	var out, errBuf bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errBuf
	err := cmd.Run()
	return out.String(), errBuf.String(), err
}

func buildPFAnchorRules(tunIface string, physIfaces []string) (string, error) {
	if !pfTUNPattern.MatchString(tunIface) {
		return "", fmt.Errorf("pf_tun_interface_invalid")
	}
	seen := map[string]bool{}
	var cleaned []string
	for _, name := range physIfaces {
		name = strings.TrimSpace(name)
		if name == "" || seen[name] {
			continue
		}
		if !pfIfacePattern.MatchString(name) {
			return "", fmt.Errorf("pf_phys_interface_invalid")
		}
		seen[name] = true
		cleaned = append(cleaned, name)
	}
	if len(cleaned) == 0 {
		return "", fmt.Errorf("pf_phys_interface_empty")
	}
	sort.Strings(cleaned)
	phys := cleaned[0]
	if len(cleaned) > 1 {
		phys = "{ " + strings.Join(cleaned, ", ") + " }"
	}
	var b strings.Builder
	// 1. Allow loopback and Pax's own TUN interface.
	fmt.Fprintf(&b, "pass quick on lo0 all\n")
	fmt.Fprintf(&b, "pass quick on %s all\n", tunIface)
	// 2. Allow pax-engine (UID 0) TCP/UDP traffic on physical interfaces.
	//    Note: macOS pf restricts `user` matching to TCP/UDP; never attach to icmp/icmp6.
	fmt.Fprintf(&b, "pass out quick on %s proto { tcp, udp } user root\n", phys)
	// 3. Block non-root physical DNS (port 53) and DoT/DoQ (port 853) before LAN allow.
	fmt.Fprintf(&b, "block return out quick on %s proto { tcp, udp } to any port { 53, 853 }\n", phys)
	// 4. Allow DHCP, DHCPv6, ICMPv6 NDP/RA, mDNS, LAN, link-local, and multicast.
	//    FakeIP ranges (198.18.0.0/15, fc00::/18) are intentionally excluded.
	fmt.Fprintf(&b, "pass out quick on %s proto udp from any port 68 to any port 67\n", phys)
	fmt.Fprintf(&b, "pass out quick on %s proto udp from any port 546 to any port 547\n", phys)
	fmt.Fprintf(&b, "pass out quick on %s inet6 proto icmp6 icmp6-type { routersol, routeradv, neighbrsol, neighbradv }\n", phys)
	fmt.Fprintf(&b, "pass out quick on %s inet proto udp to 224.0.0.251 port 5353\n", phys)
	fmt.Fprintf(&b, "pass out quick on %s inet6 proto udp to ff02::fb port 5353\n", phys)
	fmt.Fprintf(&b, "pass out quick on %s inet to { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 }\n", phys)
	fmt.Fprintf(&b, "pass out quick on %s inet6 to { fe80::/10, ff00::/8 }\n", phys)
	// 5. Fast-fail all remaining non-root public IPv4 and IPv6 egress on physical interfaces.
	fmt.Fprintf(&b, "block return out quick on %s inet all\n", phys)
	fmt.Fprintf(&b, "block return out quick on %s inet6 all\n", phys)
	return b.String(), nil
}

func activePhysicalInterfaces() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var out []string
	ignored := []string{"lo", "utun", "awdl", "llw", "anpi", "gif", "stf", "bridge", "ap", "XHC", "ipsec", "ppp", "vboxnet", "vmnet"}
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		skip := false
		for _, p := range ignored {
			if strings.HasPrefix(iface.Name, p) {
				skip = true
				break
			}
		}
		if skip || !pfIfacePattern.MatchString(iface.Name) {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		hasAddr := false
		for _, addr := range addrs {
			ip, _, err := net.ParseCIDR(addr.String())
			if err == nil && ip != nil && !ip.IsLoopback() {
				hasAddr = true
				break
			}
		}
		if hasAddr {
			out = append(out, iface.Name)
		}
	}
	sort.Strings(out)
	return slices.Compact(out)
}

func parsePFToken(output string) string {
	m := pfTokenPattern.FindStringSubmatch(output)
	if len(m) != 2 {
		return ""
	}
	return m[1]
}

func assembleMainPFRuleset(srStdout, snStdout string) (combined string, alreadyPresent bool) {
	for _, m := range pfAnchorLine.FindAllStringSubmatch(srStdout, -1) {
		if m[1] == pfAnchorName {
			return "", true
		}
	}
	var scrubLines, snLines, dummynetLines, filterLines []string
	for _, raw := range strings.Split(srStdout, "\n") {
		line := strings.TrimSpace(raw)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		switch {
		case strings.HasPrefix(line, "scrub ") || strings.HasPrefix(line, "scrub-anchor "):
			scrubLines = append(scrubLines, line)
		case strings.HasPrefix(line, "dummynet ") || strings.HasPrefix(line, "dummynet-anchor "):
			dummynetLines = append(dummynetLines, line)
		default:
			filterLines = append(filterLines, line)
		}
	}
	for _, raw := range strings.Split(snStdout, "\n") {
		line := strings.TrimSpace(raw)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		snLines = append(snLines, line)
	}
	if len(scrubLines) == 0 && len(snLines) == 0 && len(dummynetLines) == 0 && len(filterLines) == 0 {
		return "", false
	}
	var all []string
	all = append(all, scrubLines...)
	all = append(all, snLines...)
	all = append(all, dummynetLines...)
	all = append(all, filterLines...)
	all = append(all, fmt.Sprintf("anchor %q", pfAnchorName))
	return strings.Join(all, "\n") + "\n", false
}

type nativePFGuard struct {
	stateDir string
	mu       sync.Mutex
	armed    bool
	token    string
	lastKey  string
	runner   pfRunner
	readConf func() ([]byte, error)
}

func newNativePFGuard(stateDir string) pfGuard {
	return &nativePFGuard{
		stateDir: stateDir,
		runner:   defaultPFRunner,
		readConf: func() ([]byte, error) { return os.ReadFile(pfMainConfPath) },
	}
}

func (g *nativePFGuard) tokenPath() string {
	if g.stateDir == "" {
		return ""
	}
	return filepath.Join(g.stateDir, pfTokenFilename)
}

func (g *nativePFGuard) ensureMainAnchor(ctx context.Context) error {
	srOut, _, err := g.runner(ctx, "", "-sr")
	if err != nil {
		return fmt.Errorf("pf_read_rules_failed: %w", err)
	}
	snOut, _, _ := g.runner(ctx, "", "-sn")
	combined, alreadyPresent := assembleMainPFRuleset(srOut, snOut)
	if alreadyPresent {
		return nil
	}
	if combined == "" {
		base, readErr := g.readConf()
		if readErr != nil {
			return fmt.Errorf("pf_read_conf_failed: %w", readErr)
		}
		combined = string(base)
		if !strings.HasSuffix(combined, "\n") {
			combined += "\n"
		}
		combined += fmt.Sprintf("anchor %q\n", pfAnchorName)
	}
	if _, _, err := g.runner(ctx, combined, "-n", "-f", "-"); err != nil {
		return fmt.Errorf("pf_main_ruleset_syntax_error: %w", err)
	}
	if _, _, err := g.runner(ctx, combined, "-f", "-"); err != nil {
		return fmt.Errorf("pf_load_main_anchor_failed: %w", err)
	}
	return nil
}

func (g *nativePFGuard) Arm(tunIface string, physIfaces []string) error {
	rules, err := buildPFAnchorRules(tunIface, physIfaces)
	if err != nil {
		return err
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.armed && g.lastKey == rules {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := g.ensureMainAnchor(ctx); err != nil {
		return err
	}
	if _, _, err := g.runner(ctx, rules, "-a", pfAnchorName, "-f", "-"); err != nil {
		return fmt.Errorf("pf_load_anchor_failed: %w", err)
	}
	if g.token == "" {
		out, errOut, err := g.runner(ctx, "", "-E")
		token := parsePFToken(out + "\n" + errOut)
		if err != nil || token == "" {
			_, _, _ = g.runner(ctx, "", "-a", pfAnchorName, "-F", "all")
			if err != nil {
				return fmt.Errorf("pf_enable_failed: %w", err)
			}
			return errors.New("pf_enable_token_missing")
		}
		g.token = token
		if p := g.tokenPath(); p != "" {
			_ = os.WriteFile(p, []byte(token+"\n"), 0600)
		}
	}
	g.armed = true
	g.lastKey = rules
	return nil
}

func (g *nativePFGuard) Disarm() error {
	g.mu.Lock()
	defer g.mu.Unlock()
	if !g.armed && g.token == "" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_, flushErrOut, flushErr := g.runner(ctx, "", "-a", pfAnchorName, "-F", "all")
	var disableErr error
	if g.token != "" {
		_, disableErrOut, err := g.runner(ctx, "", "-X", g.token)
		if err == nil || isPFTokenAbsent(disableErrOut+" "+err.Error()) {
			g.token = ""
			if p := g.tokenPath(); p != "" {
				_ = os.Remove(p)
			}
		} else {
			disableErr = err
		}
	}
	g.armed = false
	g.lastKey = ""
	if flushErr != nil && !isPFAnchorAbsent(flushErrOut+" "+flushErr.Error()) {
		return fmt.Errorf("pf_flush_failed: %w", flushErr)
	}
	if disableErr != nil {
		return fmt.Errorf("pf_disable_failed: %w", disableErr)
	}
	return nil
}

func (g *nativePFGuard) CleanupStale() error {
	g.mu.Lock()
	defer g.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_, _, _ = g.runner(ctx, "", "-a", pfAnchorName, "-F", "all")

	p := g.tokenPath()
	seen := map[string]bool{}
	var tokens []string
	if g.token != "" {
		seen[g.token] = true
		tokens = append(tokens, g.token)
	}
	if p != "" {
		if raw, err := os.ReadFile(p); err == nil {
			tok := strings.TrimSpace(string(raw))
			if tok != "" && regexp.MustCompile(`^[0-9]+$`).MatchString(tok) && !seen[tok] {
				seen[tok] = true
				tokens = append(tokens, tok)
			}
		}
	}

	var retained string
	for _, tok := range tokens {
		_, errOut, err := g.runner(ctx, "", "-X", tok)
		if err != nil && !isPFTokenAbsent(errOut+" "+err.Error()) {
			retained = tok
		}
	}
	g.token = retained
	if p != "" && retained == "" {
		_ = os.Remove(p)
	}
	g.armed = false
	g.lastKey = ""
	return nil
}

func (g *nativePFGuard) Close() error {
	return g.Disarm()
}

func isPFAnchorAbsent(msg string) bool {
	lower := strings.ToLower(msg)
	return strings.Contains(lower, "no such file") || strings.Contains(lower, "does not exist")
}

func isPFTokenAbsent(msg string) bool {
	lower := strings.ToLower(msg)
	return strings.Contains(lower, "no such") ||
		strings.Contains(lower, "not found") ||
		strings.Contains(lower, "invalid token") ||
		strings.Contains(lower, "does not exist")
}
