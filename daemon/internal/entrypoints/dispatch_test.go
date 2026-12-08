package entrypoints

import "testing"

func TestHasMCPAdapterFlag(t *testing.T) {
	t.Parallel()
	cases := []struct {
		args []string
		want bool
	}{
		{[]string{"--client-id", "claude", "--allow", "read"}, false},
		{[]string{"--install", "--app-bundle", "/Applications/PaxConnect.app"}, false},
		{[]string{"--clients", "inspect", "--app-bundle", "/Applications/PaxConnect.app"}, false},
		{[]string{"--app-bundle", "/Applications/PaxConnect.app", "--expected-bundle-code-hash", "abc"}, true},
		{[]string{"--expected-bundle-code-hash=abc"}, true},
		{[]string{"--socket", "/tmp/paxd.sock"}, true},
		{[]string{"--socket=/tmp/paxd.sock"}, true},
	}
	for _, tc := range cases {
		if got := hasMCPAdapterFlag(tc.args); got != tc.want {
			t.Errorf("hasMCPAdapterFlag(%v) = %v, want %v", tc.args, got, tc.want)
		}
	}
}

func TestDispatchByArgv0IgnoresDefaultDaemon(t *testing.T) {
	t.Parallel()
	if DispatchByArgv0(nil, "1.0.0") {
		t.Fatal("empty args should not dispatch")
	}
	if DispatchByArgv0([]string{"/Applications/PaxConnect.app/Contents/MacOS/pax-connectd"}, "1.0.0") {
		t.Fatal("pax-connectd should fall through to default daemon main")
	}
}
