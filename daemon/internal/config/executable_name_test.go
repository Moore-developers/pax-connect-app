package config

import "testing"

func TestExecutableDisplayName(t *testing.T) {
	for path, want := range map[string]string{
		"/Users/x/.local/share/claude/versions/2.1.301": "claude",
		"/opt/homebrew/Cellar/gh/2.40.0/bin/gh":         "gh",
		"/usr/bin/curl":                                 "curl",
		"/opt/tool/1.2.3/bin/1.2.3":                     "tool",
		"/usr/local/bin/node":                           "node",
		"/opt/x/v1.2.3-beta.1":                          "x",
		"/home/.local/1.2.3":                            "1.2.3",
		"/1.2.3":                                        "1.2.3",
		"relative/1.2.3":                                "1.2.3",
	} {
		if got := ExecutableDisplayName(path); got != want {
			t.Errorf("%s = %q, want %q", path, got, want)
		}
	}
}

func TestClassifyVersionNamedExecutable(t *testing.T) {
	path := "/Users/x/.local/share/claude/versions/2.1.301"
	for _, f := range []FlowFact{
		{Process: path, ApplicationID: "process:" + path, Application: "2.1.301"},
		{ApplicationID: "process:" + path, Application: "2.1.301"},
	} {
		s := ClassifyTrafficSource(f)
		if s.Kind != "app" || s.Name != "Claude Code" || s.ID != "tool:claude" {
			t.Fatalf("%+v", s)
		}
		if got := FlowApplicationName(f); got != "Claude Code" {
			t.Fatalf("name %q", got)
		}
	}

	// Verify Codex app-server-daemon versions merge to one stable ID.
	c1 := ClassifyTrafficSource(FlowFact{Process: "/Users/x/.codex/packages/app-server-daemon/releases/0.159.3-aarch64-apple-darwin/bin/codex"})
	c2 := ClassifyTrafficSource(FlowFact{Process: "/Users/x/.codex/packages/app-server-daemon/releases/0.178.0-aarch64-apple-darwin/bin/codex"})
	if c1.Kind != "app" || c1.ID != "tool:codex" || c1.Name != "Codex CLI" || c1.ID != c2.ID {
		t.Fatalf("codex mismatch: %+v vs %+v", c1, c2)
	}

	// Verify versioned CLI tools strip version/platform suffixes.
	g := ClassifyTrafficSource(FlowFact{Process: "/opt/homebrew/Cellar/go/1.27.3/libexec/bin/go"})
	if g.Kind != "tool" || g.ID != "tool:go" || g.Name != "go" {
		t.Fatalf("go mismatch: %+v", g)
	}
	gk := ClassifyTrafficSource(FlowFact{Process: "/Users/x/Library/Application Support/GitKrakenCLI/versions/gk_3_1_80/gk_3_1_80"})
	if gk.Kind != "tool" || gk.ID != "tool:gk" || gk.Name != "gk" {
		t.Fatalf("gk mismatch: %+v", gk)
	}

	// Verify VS Code extension binary rolls up to host desktop app.
	vscode := ClassifyTrafficSource(FlowFact{Process: "/Users/x/Library/Application Support/Code/User/globalStorage/eamodio.gitlens/gk"})
	if vscode.Kind != "app" || vscode.ID != "com.microsoft.VSCode" || vscode.Name != "Visual Studio Code" {
		t.Fatalf("vscode plugin mismatch: %+v", vscode)
	}
}
