//go:build darwin && cgo

package core

/*
#cgo LDFLAGS: -framework CoreFoundation -framework SystemConfiguration
#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

extern void paxNetWatchCallback(uintptr_t handle, int dnsOnly);

typedef struct {
	SCDynamicStoreRef store;
	CFRunLoopSourceRef rls;
	CFRunLoopRef rl;
	uintptr_t handle;
} pax_netwatch_ctx_t;

static int pax_is_ignored_link_key(const char *key) {
	const char *prefix = "State:/Network/Interface/";
	const size_t prefixLen = 25;
	if (strncmp(key, prefix, prefixLen) != 0) {
		return 0;
	}
	const char *iface = key + prefixLen;
	const char *slash = strchr(iface, '/');
	if (!slash || strcmp(slash, "/Link") != 0) {
		return 0;
	}
	size_t len = (size_t)(slash - iface);
	if (len == 0) return 1;
	static const char *ignoredPrefixes[] = {
		"utun", "lo", "awdl", "llw", "anpi", "gif", "stf", "XHC", "bridge", "ap"
	};
	for (size_t i = 0; i < sizeof(ignoredPrefixes) / sizeof(ignoredPrefixes[0]); i++) {
		size_t plen = strlen(ignoredPrefixes[i]);
		if (len >= plen && strncmp(iface, ignoredPrefixes[i], plen) == 0) {
			return 1;
		}
	}
	return 0;
}

static void pax_sc_net_cb(SCDynamicStoreRef store, CFArrayRef changedKeys, void *info) {
	(void)store;
	pax_netwatch_ctx_t *w = (pax_netwatch_ctx_t *)info;
	if (!w) return;
	if (changedKeys != NULL) {
		CFIndex count = CFArrayGetCount(changedKeys);
		if (count > 0) {
			int hasRelevant = 0;
			int hasDNS = 0;
			int dnsOnly = 1;
			char buf[256];
			for (CFIndex i = 0; i < count; i++) {
				CFTypeRef item = CFArrayGetValueAtIndex(changedKeys, i);
				if (!item || CFGetTypeID(item) != CFStringGetTypeID()) {
					hasRelevant = 1;
					dnsOnly = 0;
					break;
				}
				if (!CFStringGetCString((CFStringRef)item, buf, sizeof(buf), kCFStringEncodingUTF8)) {
					hasRelevant = 1;
					dnsOnly = 0;
					break;
				}
				if (pax_is_ignored_link_key(buf)) {
					continue;
				}
				if (strcmp(buf, "State:/Network/Global/DNS") == 0 ||
					strcmp(buf, "State:/Network/Service/dev.moore.pax-connect.dns/DNS") == 0) {
					hasDNS = 1;
					hasRelevant = 1;
					continue;
				}
				hasRelevant = 1;
				dnsOnly = 0;
			}
			if (!hasRelevant) {
				return;
			}
			paxNetWatchCallback(w->handle, (hasDNS && dnsOnly) ? 1 : 0);
			return;
		}
	}
	paxNetWatchCallback(w->handle, 0);
}

static pax_netwatch_ctx_t* pax_netwatch_start(uintptr_t handle) {
	pax_netwatch_ctx_t *w = (pax_netwatch_ctx_t *)calloc(1, sizeof(pax_netwatch_ctx_t));
	if (!w) return NULL;
	w->handle = handle;
	w->rl = CFRunLoopGetCurrent();
	CFRetain(w->rl);

	SCDynamicStoreContext sctx = { 0, w, NULL, NULL, NULL };
	w->store = SCDynamicStoreCreate(NULL, CFSTR("Pax core netwatch"), pax_sc_net_cb, &sctx);
	if (!w->store) {
		CFRelease(w->rl);
		free(w);
		return NULL;
	}

	CFStringRef keys[3] = {
		CFSTR("State:/Network/Global/IPv4"),
		CFSTR("State:/Network/Global/IPv6"),
		CFSTR("State:/Network/Global/DNS")
	};
	CFStringRef patterns[1] = {
		CFSTR("State:/Network/Interface/[^/]+/Link")
	};
	CFArrayRef keyArr = CFArrayCreate(NULL, (const void **)keys, 3, &kCFTypeArrayCallBacks);
	CFArrayRef patArr = CFArrayCreate(NULL, (const void **)patterns, 1, &kCFTypeArrayCallBacks);
	Boolean ok = SCDynamicStoreSetNotificationKeys(w->store, keyArr, patArr);
	CFRelease(keyArr);
	CFRelease(patArr);
	if (!ok) {
		CFRelease(w->store);
		CFRelease(w->rl);
		free(w);
		return NULL;
	}

	w->rls = SCDynamicStoreCreateRunLoopSource(NULL, w->store, 0);
	if (!w->rls) {
		CFRelease(w->store);
		CFRelease(w->rl);
		free(w);
		return NULL;
	}
	CFRunLoopAddSource(w->rl, w->rls, kCFRunLoopDefaultMode);
	return w;
}

static void pax_netwatch_run(void) {
	CFRunLoopRun();
}

static void pax_netwatch_stop_runloop(pax_netwatch_ctx_t *w) {
	if (w && w->rl) {
		CFRunLoopStop(w->rl);
	}
}

static void pax_netwatch_cleanup(pax_netwatch_ctx_t *w) {
	if (!w) return;
	if (w->rls) {
		CFRunLoopRemoveSource(w->rl, w->rls, kCFRunLoopDefaultMode);
		CFRelease(w->rls);
	}
	if (w->store) {
		CFRelease(w->store);
	}
	if (w->rl) {
		CFRelease(w->rl);
	}
	free(w);
}
*/
import "C"

import (
	"context"
	"runtime"
	"runtime/cgo"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"
)

const (
	netWatchTrailingCoalesce = 120 * time.Millisecond
	selfDNSMutationWindow    = 500 * time.Millisecond
)

var lastSelfDNSMutationUnixNano atomic.Int64

func markSelfDNSMutation() {
	lastSelfDNSMutationUnixNano.Store(time.Now().UnixNano())
}

func isSelfDNSWindow() bool {
	ts := lastSelfDNSMutationUnixNano.Load()
	if ts == 0 {
		return false
	}
	return time.Since(time.Unix(0, ts)) <= selfDNSMutationWindow
}

func isRelevantNetWatchKey(key string) bool {
	cstr := C.CString(key)
	defer C.free(unsafe.Pointer(cstr))
	return C.pax_is_ignored_link_key(cstr) == 0
}

func shouldSuppressNetWatchKeys(keys []string, withinSelfDNSWindow bool) bool {
	if len(keys) == 0 {
		return false
	}
	hasRelevant := false
	hasDNS := false
	dnsOnly := true
	for _, key := range keys {
		if !isRelevantNetWatchKey(key) {
			continue
		}
		if key == "State:/Network/Global/DNS" || key == paxDNSServiceKey {
			hasDNS = true
			hasRelevant = true
			continue
		}
		hasRelevant = true
		dnsOnly = false
	}
	if !hasRelevant {
		return true
	}
	return hasDNS && dnsOnly && withinSelfDNSWindow
}

//export paxNetWatchCallback
func paxNetWatchCallback(handle C.uintptr_t, dnsOnly C.int) {
	if dnsOnly == 1 && isSelfDNSWindow() {
		return
	}
	h := cgo.Handle(handle)
	ch, ok := h.Value().(chan struct{})
	if !ok {
		return
	}
	select {
	case ch <- struct{}{}:
	default:
	}
}

// startNativeNetWatch subscribes to macOS SCDynamicStore IPv4/IPv6/DNS/Link
// notifications with leading-edge immediate emit + 120ms trailing coalescing.
func startNativeNetWatch(ctx context.Context) (<-chan struct{}, func()) {
	raw := make(chan struct{}, 1)
	out := make(chan struct{}, 1)
	handle := cgo.NewHandle(raw)

	var (
		mu      sync.Mutex
		wctx    *C.pax_netwatch_ctx_t
		stopped bool
	)
	ready := make(chan struct{})
	rlDone := make(chan struct{})
	coalesceDone := make(chan struct{})

	// Leading-edge + trailing coalescer goroutine: first event fires at T=0ms,
	// subsequent bursts within 120ms coalesce into at most one trailing event.
	go func() {
		defer close(coalesceDone)
		var (
			lastEmit    time.Time
			trailing    bool
			timer       = time.NewTimer(time.Hour)
			timerActive bool
		)
		timer.Stop()
		defer timer.Stop()

		emit := func() {
			lastEmit = time.Now()
			select {
			case out <- struct{}{}:
			default:
			}
		}

		for {
			select {
			case <-ctx.Done():
				return
			case <-raw:
				if time.Since(lastEmit) >= netWatchTrailingCoalesce {
					trailing = false
					if timerActive {
						timer.Stop()
						timerActive = false
					}
					emit()
				} else {
					trailing = true
					if !timerActive {
						timer.Reset(netWatchTrailingCoalesce)
						timerActive = true
					}
				}
			case <-timer.C:
				timerActive = false
				if trailing {
					trailing = false
					emit()
				}
			}
		}
	}()

	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		defer close(rlDone)
		defer handle.Delete()

		w := C.pax_netwatch_start(C.uintptr_t(handle))
		mu.Lock()
		wctx = w
		alreadyStopped := stopped
		mu.Unlock()
		close(ready)
		if w == nil {
			return
		}
		if !alreadyStopped {
			C.pax_netwatch_run()
		}
		C.pax_netwatch_cleanup(w)
	}()

	var stopOnce sync.Once
	stop := func() {
		stopOnce.Do(func() {
			<-ready
			mu.Lock()
			stopped = true
			w := wctx
			mu.Unlock()
			if w != nil {
				C.pax_netwatch_stop_runloop(w)
			}
			<-rlDone
		})
	}

	go func() {
		<-ctx.Done()
		stop()
		<-coalesceDone
	}()

	return out, stop
}
