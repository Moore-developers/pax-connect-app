package subfetch

import "testing"

func TestParseSubscriptionUserInfo(t *testing.T) {
	t.Parallel()
	info, ok := ParseSubscriptionUserInfo("upload=1073741824; download=2147483648; total=107374182400; expire=1798761600")
	if !ok {
		t.Fatal("expected valid userinfo")
	}
	if info.UploadBytes != 1073741824 || info.DownloadBytes != 2147483648 || info.TotalBytes != 107374182400 || info.ExpireUnix != 1798761600 {
		t.Fatalf("unexpected parsed userinfo: %+v", info)
	}

	// Case-insensitive, float values, missing expire, unknown keys ignored.
	info2, ok := ParseSubscriptionUserInfo("Upload=1.5e6; DOWNLOAD=500; Total=10000000; foo=bar; expire=0")
	if !ok || info2.UploadBytes != 1500000 || info2.DownloadBytes != 500 || info2.TotalBytes != 10000000 || info2.ExpireUnix != 0 {
		t.Fatalf("unexpected flexible userinfo: ok=%v %+v", ok, info2)
	}

	if _, ok := ParseSubscriptionUserInfo("garbage"); ok {
		t.Fatal("expected garbage header to return ok=false")
	}
}

func TestParseProfileUpdateIntervalHours(t *testing.T) {
	t.Parallel()
	if got := ParseProfileUpdateIntervalHours("24"); got != 24 {
		t.Fatalf("want 24, got %d", got)
	}
	if got := ParseProfileUpdateIntervalHours("9999"); got != 720 {
		t.Fatalf("want clamped 720, got %d", got)
	}
	if got := ParseProfileUpdateIntervalHours("0"); got != 0 {
		t.Fatalf("want 0, got %d", got)
	}
	if got := ParseProfileUpdateIntervalHours("invalid"); got != 0 {
		t.Fatalf("want 0 on invalid, got %d", got)
	}
}
