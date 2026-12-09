package mcpclientconfig

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Client contains presentation facts only; no configuration or credentials.
type Client struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	State       string `json:"state"`
	EntryName   string `json:"entryName"`
	Permissions string `json:"permissions"`
}

// Manager edits external MCP fields. Roots are resolved by the composition layer.
type Manager struct{ Home, Launcher, CodexRoot, ClaudeRoot, DSHRoot, AntigravityRoot string }
type target struct {
	id, name, format string
	paths            []string
	inherited        string
	available        bool
	omitType         bool
}

// New uses the caller's effective environment, matching client configuration roots.
func New(home, launcher string) *Manager {
	root := func(env, fallback string) string {
		if v := os.Getenv(env); filepath.IsAbs(v) {
			return v
		}
		return filepath.Join(home, fallback)
	}
	claude := filepath.Join(home, ".claude.json")
	if v := os.Getenv("CLAUDE_CONFIG_DIR"); filepath.IsAbs(v) {
		claude = filepath.Join(v, ".claude.json")
	}
	return &Manager{
		Home:            home,
		Launcher:        launcher,
		CodexRoot:       root("CODEX_HOME", ".codex"),
		ClaudeRoot:      claude,
		DSHRoot:         root("DSH_HOME", ".dsh"),
		AntigravityRoot: root("ANTIGRAVITY_CONFIG_DIR", ".gemini/config"),
	}
}

func exists(path string) bool { _, err := os.Stat(path); return err == nil }
func (m *Manager) dshProfilePaths() []string {
	paths := []string{}
	if exists(filepath.Join(m.DSHRoot, "profiles/desktop")) {
		paths = append(paths, filepath.Join(m.DSHRoot, "profiles/desktop/cordis.patch.yml"))
	}
	profiles, _ := os.ReadDir(filepath.Join(m.DSHRoot, "profiles"))
	cliPaths := []string{}
	for _, p := range profiles {
		if !p.IsDir() || p.Name() == "desktop" || p.Name() == "web" {
			continue
		}
		profile := filepath.Join(m.DSHRoot, "profiles", p.Name())
		if !exists(filepath.Join(profile, "cordis.yml")) && !exists(filepath.Join(profile, "cordis.patch.yml")) {
			continue
		}
		cliPaths = append(cliPaths, filepath.Join(profile, "cordis.patch.yml"))
	}
	sort.Strings(cliPaths)
	return append(paths, cliPaths...)
}
func (m *Manager) targets() []target {
	dshPaths := m.dshProfilePaths()
	antigravityRoot := m.AntigravityRoot
	if antigravityRoot == "" {
		antigravityRoot = filepath.Join(m.Home, ".gemini/config")
	}
	return []target{
		{id: "codex", name: "Codex", paths: []string{filepath.Join(m.CodexRoot, "config.toml")}, format: "toml", available: exists(m.CodexRoot)},
		{id: "claude-code", name: "Claude Code", paths: []string{m.ClaudeRoot}, format: "json", available: exists(m.ClaudeRoot) || exists(filepath.Join(m.Home, ".claude"))},
		{id: "dsh", name: "DSH", paths: dshPaths, format: "yaml", inherited: filepath.Join(m.DSHRoot, "cordis.patch.yml"), available: len(dshPaths) > 0},
		{id: "antigravity", name: "Antigravity", paths: []string{filepath.Join(antigravityRoot, "mcp_config.json")}, format: "json", available: exists(antigravityRoot) || exists(filepath.Join(m.Home, ".gemini/antigravity")), omitType: true},
	}
}

// Inspect performs read-only inspection; absence and errInvalid files are distinct.
func (m *Manager) Inspect() []Client {
	out := []Client{}
	for _, t := range m.targets() {
		out = append(out, m.inspect(t))
	}
	return out
}
func (m *Manager) inspect(t target) Client {
	files := make([]observation, len(t.paths))
	errs := make([]error, len(t.paths))
	for i, path := range t.paths {
		files[i], errs[i] = readFile(path)
	}
	return m.inspectTarget(t, files, errs)
}

func (m *Manager) inspectTarget(t target, files []observation, readErrors []error) Client {
	if !t.available || len(t.paths) == 0 {
		return Client{ID: t.id, Name: t.name, State: "not_found"}
	}
	if t.inherited != "" {
		f, e := readFile(t.inherited)
		if e != nil {
			return Client{ID: t.id, Name: t.name, State: "unreadable"}
		}
		i, e := parse(f.data, "yaml")
		if e != nil {
			return Client{ID: t.id, Name: t.name, State: "invalid"}
		}
		parents, e := i.entries()
		if e != nil {
			return Client{ID: t.id, Name: t.name, State: "conflict"}
		}
		if len(parents) > 0 {
			return Client{ID: t.id, Name: t.name, State: "inherited"}
		}
	}
	if len(t.paths) == 1 {
		return m.inspectFile(t, files[0], readErrors[0])
	}
	sub := make([]Client, len(t.paths))
	for i := range t.paths {
		sub[i] = m.inspectFile(t, files[i], readErrors[i])
	}
	return aggregateClients(t, sub)
}

func aggregateClients(t target, sub []Client) Client {
	out := Client{ID: t.id, Name: t.name, State: "missing"}
	for _, s := range []string{"unreadable", "invalid", "conflict"} {
		for _, c := range sub {
			if c.State == s {
				out.State = s
				return out
			}
		}
	}
	var perms, entryName string
	configured, missing, outdated, disabled := 0, 0, 0, 0
	for _, c := range sub {
		if c.Permissions != "" {
			if perms == "" {
				perms = c.Permissions
				entryName = c.EntryName
			} else if perms != c.Permissions {
				out.State = "conflict"
				return out
			}
		}
		switch c.State {
		case "configured":
			configured++
		case "missing":
			missing++
		case "outdated":
			outdated++
		case "disabled":
			disabled++
		default:
			out.State = "conflict"
			return out
		}
	}
	out.EntryName = entryName
	out.Permissions = perms
	switch {
	case configured == len(sub):
		out.State = "configured"
	case missing == len(sub):
		out.State = "missing"
	case outdated > 0 || (configured > 0 && missing > 0):
		out.State = "outdated"
	case disabled > 0:
		out.State = "disabled"
	default:
		out.State = "conflict"
	}
	return out
}

func (m *Manager) inspectFile(t target, file observation, readError error) Client {
	c := Client{ID: t.id, Name: t.name, State: "missing"}
	if !t.available {
		c.State = "not_found"
		return c
	}
	err := readError
	if err != nil {
		c.State = "unreadable"
		return c
	}
	d, err := parse(file.data, t.format)
	if err != nil {
		c.State = "invalid"
		return c
	}
	entries, err := d.entries()
	if err != nil {
		c.State = "conflict"
		return c
	}
	if len(entries) > 1 {
		c.State = "conflict"
		return c
	}
	if len(entries) == 0 {
		return c
	}
	e := entries[0]
	c.EntryName = e.name
	args, ok := arguments(e.config["args"])
	if !ok {
		c.State = "conflict"
		return c
	}
	permissions, valid := parseArgs(args)
	if !valid || !paxCommand(e.config["command"], m.Launcher) {
		c.State = "conflict"
		return c
	}
	c.Permissions = permissions
	c.State = "configured"
	if e.config["command"] != m.Launcher {
		c.State = "outdated"
	}
	if e.config["enabled"] == false || e.disabled {
		c.State = "disabled"
	}
	if value, ok := e.config["enabled"]; ok {
		if _, valid := value.(bool); !valid {
			c.State = "conflict"
		}
	}
	if transport, ok := e.config["type"]; ok && transport != "stdio" {
		c.State = "conflict"
	}
	if transport, ok := e.config["transport"]; ok && transport != "stdio" {
		c.State = "conflict"
	}
	for _, key := range []string{"url", "env", "env_vars", "cwd"} {
		if _, ok := e.config[key]; ok {
			c.State = "conflict"
		}
	}
	return c
}

func paxCommand(value any, launcher string) bool {
	s, ok := value.(string)
	return ok && (s == launcher || filepath.Base(s) == "pax-mcp" && (strings.Contains(s, "Pax Connect/") || strings.Contains(s, "PaxConnect.app/Contents/MacOS/")))
}
func arguments(v any) ([]string, bool) {
	if v == nil {
		return nil, true
	}
	a, ok := v.([]any)
	if !ok {
		return nil, false
	}
	out := []string{}
	for _, v := range a {
		s, ok := v.(string)
		if !ok {
			return nil, false
		}
		out = append(out, s)
	}
	return out, true
}
func parseArgs(args []string) (string, bool) {
	allow := "read"
	seen := map[string]bool{}
	for i := 0; i < len(args); i++ {
		key := args[i]
		if key != "--allow" && key != "--client-id" || seen[key] || i+1 == len(args) {
			return "", false
		}
		seen[key] = true
		i++
		if key == "--allow" {
			allow = args[i]
		} else if len(args[i]) == 0 || len(args[i]) > 128 || strings.ContainsAny(args[i], "/\\\x00\r\n") {
			return "", false
		}
	}
	valid := map[string]bool{"read": true, "control": true, "manage": true, "network": true, "diagnose": true, "profiles": true, "settings": true, "delete": true}
	set := map[string]bool{}
	for _, p := range strings.Split(allow, ",") {
		if !valid[p] {
			return "", false
		}
		set[p] = true
	}
	out := []string{}
	for p := range set {
		out = append(out, p)
	}
	sort.Strings(out)
	return strings.Join(out, ","), true
}

// Connect observes again at action time. Correct registrations are never rewritten.
// expectedState prevents an install click silently becoming an update after a race.
func (m *Manager) Connect(ctx context.Context, id, allow, expectedState string) error {
	if allow != "read" && allow != "read,control" && allow != "read,diagnose" {
		return errors.New("invalid_permission")
	}
	for _, t := range m.targets() {
		if t.id != id {
			continue
		}
		files := make([]observation, len(t.paths))
		errs := make([]error, len(t.paths))
		for i, path := range t.paths {
			files[i], errs[i] = readFile(path)
		}
		c := m.inspectTarget(t, files, errs)
		if c.State == "configured" {
			return nil
		}
		if c.State != expectedState {
			return errors.New("configuration_changed")
		}
		if c.State != "missing" && c.State != "outdated" && c.State != "disabled" {
			return errors.New("configuration_conflict")
		}
		if c.Permissions != "" {
			allow = c.Permissions
		}
		type pendingWrite struct {
			before observation
			data   []byte
		}
		writes := []pendingWrite{}
		for i := range t.paths {
			if errs[i] != nil {
				return errs[i]
			}
			sub := m.inspectFile(t, files[i], errs[i])
			if sub.State == "configured" {
				continue
			}
			d, err := parse(files[i].data, t.format)
			if err != nil {
				return err
			}
			if err = d.merge(m.Launcher, id, allow, t.omitType); err != nil {
				return err
			}
			data, err := d.encode()
			if err != nil {
				return err
			}
			writes = append(writes, pendingWrite{before: files[i], data: data})
		}
		for _, w := range writes {
			if err := replaceFile(ctx, m.Home, w.before, w.data); err != nil {
				return err
			}
		}
		if after := m.inspect(t); after.State != "configured" {
			return errors.New("configuration_verify_failed")
		}
		return nil
	}
	return errors.New("client_not_found")
}
