//go:build darwin && cgo

package core

/*
#cgo LDFLAGS: -framework CoreFoundation -framework SystemConfiguration
#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <stdint.h>
#include <string.h>

static int pax_cf_int(CFDictionaryRef dict, CFStringRef key, int *out) {
	if (!dict || !key) return 0;
	CFTypeRef v = CFDictionaryGetValue(dict, key);
	if (!v || CFGetTypeID(v) != CFNumberGetTypeID()) return 0;
	int val = 0;
	if (!CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &val)) return 0;
	*out = val;
	return 1;
}

static int pax_cf_is_loopback(CFDictionaryRef dict, CFStringRef key) {
	if (!dict || !key) return 0;
	CFTypeRef v = CFDictionaryGetValue(dict, key);
	if (!v || CFGetTypeID(v) != CFStringGetTypeID()) return 0;
	return CFEqual((CFStringRef)v, CFSTR("127.0.0.1")) ? 1 : 0;
}

static int pax_dict_matches_port(CFDictionaryRef dict, int port, int *errOut) {
	if (!dict || CFGetTypeID(dict) != CFDictionaryGetTypeID()) return 0;
	CFStringRef enKeys[3] = { kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPSEnable, kSCPropNetProxiesSOCKSEnable };
	CFStringRef hostKeys[3] = { kSCPropNetProxiesHTTPProxy, kSCPropNetProxiesHTTPSProxy, kSCPropNetProxiesSOCKSProxy };
	CFStringRef portKeys[3] = { kSCPropNetProxiesHTTPPort, kSCPropNetProxiesHTTPSPort, kSCPropNetProxiesSOCKSPort };
	int matched = 0;
	for (int i = 0; i < 3; i++) {
		int en = 0;
		if (!pax_cf_int(dict, enKeys[i], &en) || en == 0) continue;
		if (en != 1) {
			if (errOut) *errOut = 1;
			return 0;
		}
		int p = 0;
		if (!pax_cf_int(dict, portKeys[i], &p) || p <= 0 || p > 65535) {
			if (errOut) *errOut = 1;
			return 0;
		}
		CFTypeRef hostVal = CFDictionaryGetValue(dict, hostKeys[i]);
		if (!hostVal || CFGetTypeID(hostVal) != CFStringGetTypeID() || CFStringGetLength((CFStringRef)hostVal) == 0) {
			if (errOut) *errOut = 1;
			return 0;
		}
		if (p == port && pax_cf_is_loopback(dict, hostKeys[i])) {
			matched = 1;
		}
	}
	return matched;
}

static int pax_scan_dynamic_dict(CFDictionaryRef dict, int port, int depth, int *errOut);

static void pax_scan_applier(const void *key, const void *value, void *context) {
	(void)key;
	typedef struct { int port; int depth; int found; int err; } scan_ctx_t;
	scan_ctx_t *ctx = (scan_ctx_t *)context;
	if (ctx->err || !value) return;
	if (CFGetTypeID(value) == CFDictionaryGetTypeID()) {
		if (pax_scan_dynamic_dict((CFDictionaryRef)value, ctx->port, ctx->depth + 1, &ctx->err)) {
			ctx->found = 1;
		}
	} else if (CFGetTypeID(value) == CFArrayGetTypeID()) {
		CFArrayRef arr = (CFArrayRef)value;
		CFIndex n = CFArrayGetCount(arr);
		for (CFIndex i = 0; i < n && !ctx->err; i++) {
			CFTypeRef elem = CFArrayGetValueAtIndex(arr, i);
			if (elem && CFGetTypeID(elem) == CFDictionaryGetTypeID()) {
				if (pax_scan_dynamic_dict((CFDictionaryRef)elem, ctx->port, ctx->depth + 1, &ctx->err)) {
					ctx->found = 1;
				}
			}
		}
	}
}

static int pax_scan_dynamic_dict(CFDictionaryRef dict, int port, int depth, int *errOut) {
	if (!dict || depth > 8) return 0;
	int found = pax_dict_matches_port(dict, port, errOut);
	if (*errOut) return 0;
	typedef struct { int port; int depth; int found; int err; } scan_ctx_t;
	scan_ctx_t ctx = { port, depth, found, 0 };
	CFDictionaryApplyFunction(dict, pax_scan_applier, &ctx);
	if (ctx.err) {
		*errOut = 1;
		return 0;
	}
	return ctx.found;
}

// Returns: 0 = not active, 1 = active, -1 = observation failed.
static int pax_dynamic_store_has_proxy(int port) {
	SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("Pax proxy observation"), NULL, NULL);
	if (!store) return -1;
	CFDictionaryRef proxies = SCDynamicStoreCopyProxies(store);
	CFRelease(store);
	if (!proxies) return 0;
	int err = 0;
	int found = pax_scan_dynamic_dict(proxies, port, 0, &err);
	CFRelease(proxies);
	if (err) return -1;
	return found ? 1 : 0;
}

static int pax_service_needs_clear(SCNetworkServiceRef service, int port) {
	SCNetworkProtocolRef proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies);
	if (!proto) return 0;
	CFDictionaryRef cfg = SCNetworkProtocolGetConfiguration(proto);
	int err = 0;
	int matched = cfg ? pax_dict_matches_port(cfg, port, &err) : 0;
	CFRelease(proto);
	return matched;
}

static int pax_clear_service_proxies(SCNetworkServiceRef service, int port) {
	SCNetworkProtocolRef proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies);
	if (!proto) return 0;
	CFDictionaryRef cfg = SCNetworkProtocolGetConfiguration(proto);
	if (!cfg) {
		CFRelease(proto);
		return 0;
	}
	CFMutableDictionaryRef next = CFDictionaryCreateMutableCopy(NULL, 0, cfg);
	if (!next) {
		CFRelease(proto);
		return -1;
	}
	CFStringRef enKeys[3] = { kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPSEnable, kSCPropNetProxiesSOCKSEnable };
	CFStringRef hostKeys[3] = { kSCPropNetProxiesHTTPProxy, kSCPropNetProxiesHTTPSProxy, kSCPropNetProxiesSOCKSProxy };
	CFStringRef portKeys[3] = { kSCPropNetProxiesHTTPPort, kSCPropNetProxiesHTTPSPort, kSCPropNetProxiesSOCKSPort };
	int zeroVal = 0;
	CFNumberRef cfZero = CFNumberCreate(NULL, kCFNumberIntType, &zeroVal);
	int changed = 0;
	for (int i = 0; i < 3; i++) {
		int en = 0, p = 0;
		if (pax_cf_int(cfg, enKeys[i], &en) && en == 1 &&
			pax_cf_int(cfg, portKeys[i], &p) && p == port &&
			pax_cf_is_loopback(cfg, hostKeys[i])) {
			CFDictionarySetValue(next, enKeys[i], cfZero);
			changed = 1;
		}
	}
	CFRelease(cfZero);
	int rc = 0;
	if (changed) {
		if (!SCNetworkProtocolSetConfiguration(proto, next)) {
			rc = -1;
		} else {
			rc = 1;
		}
	}
	CFRelease(next);
	CFRelease(proto);
	return rc;
}

// Returns: 0 = ok (no change or cleared), 1 = lock busy (retryable), -1 = list failed, -2 = clear/commit failed.
static int pax_cleanup_proxies_native(int port) {
	SCPreferencesRef prefs = SCPreferencesCreate(NULL, CFSTR("Pax proxy cleanup"), NULL);
	if (!prefs) return -1;
	CFArrayRef services = SCNetworkServiceCopyAll(prefs);
	if (!services) {
		CFRelease(prefs);
		return -1;
	}
	// Fast read-only pass: skip locking/commit completely when no service points to Pax.
	int anyMatch = 0;
	CFIndex n = CFArrayGetCount(services);
	for (CFIndex i = 0; i < n; i++) {
		SCNetworkServiceRef svc = (SCNetworkServiceRef)CFArrayGetValueAtIndex(services, i);
		if (svc && pax_service_needs_clear(svc, port)) {
			anyMatch = 1;
			break;
		}
	}
	CFRelease(services);
	if (!anyMatch) {
		CFRelease(prefs);
		return 0;
	}
	// Lock, re-read fresh services, mutate only matching Pax port entries, commit & apply.
	if (!SCPreferencesLock(prefs, false)) {
		CFRelease(prefs);
		return 1; // busy, caller retries briefly
	}
	SCPreferencesSynchronize(prefs);
	services = SCNetworkServiceCopyAll(prefs);
	if (!services) {
		SCPreferencesUnlock(prefs);
		CFRelease(prefs);
		return -1;
	}
	int changedAny = 0;
	int failed = 0;
	n = CFArrayGetCount(services);
	for (CFIndex i = 0; i < n; i++) {
		SCNetworkServiceRef svc = (SCNetworkServiceRef)CFArrayGetValueAtIndex(services, i);
		if (!svc) continue;
		int r = pax_clear_service_proxies(svc, port);
		if (r < 0) {
			failed = 1;
			break;
		}
		if (r > 0) changedAny = 1;
	}
	CFRelease(services);
	int rc = 0;
	if (failed) {
		rc = -2;
	} else if (changedAny) {
		if (!SCPreferencesCommitChanges(prefs) || !SCPreferencesApplyChanges(prefs)) {
			rc = -2;
		}
	}
	SCPreferencesUnlock(prefs);
	CFRelease(prefs);
	return rc;
}

typedef struct {
	int port;
	int converged;
	int err;
	CFRunLoopRef rl;
} pax_wait_ctx_t;

static void pax_store_changed_cb(SCDynamicStoreRef store, CFArrayRef changedKeys, void *info) {
	(void)store;
	(void)changedKeys;
	pax_wait_ctx_t *w = (pax_wait_ctx_t *)info;
	int st = pax_dynamic_store_has_proxy(w->port);
	if (st < 0) {
		w->err = 1;
		CFRunLoopStop(w->rl);
	} else if (st == 0) {
		w->converged = 1;
		CFRunLoopStop(w->rl);
	}
}

// Event-driven wait for DynamicStore proxy convergence (0 polling).
// Returns: 0 = converged, 1 = timeout, -1 = observation error.
static int pax_wait_proxy_release_event(int port, double timeoutSec) {
	int st = pax_dynamic_store_has_proxy(port);
	if (st < 0) return -1;
	if (st == 0) return 0;
	if (timeoutSec <= 0) return 1;

	pax_wait_ctx_t w = { port, 0, 0, CFRunLoopGetCurrent() };
	SCDynamicStoreContext sctx = { 0, &w, NULL, NULL, NULL };
	SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("Pax proxy wait"), pax_store_changed_cb, &sctx);
	if (!store) return -1;

	CFStringRef keys[1] = { CFSTR("State:/Network/Global/Proxies") };
	CFStringRef patterns[1] = { CFSTR("State:/Network/Service/[^/]+/Proxies") };
	CFArrayRef keyArr = CFArrayCreate(NULL, (const void **)keys, 1, &kCFTypeArrayCallBacks);
	CFArrayRef patArr = CFArrayCreate(NULL, (const void **)patterns, 1, &kCFTypeArrayCallBacks);
	int ok = SCDynamicStoreSetNotificationKeys(store, keyArr, patArr);
	CFRelease(keyArr);
	CFRelease(patArr);
	if (!ok) {
		CFRelease(store);
		return -1;
	}
	CFRunLoopSourceRef rls = SCDynamicStoreCreateRunLoopSource(NULL, store, 0);
	if (!rls) {
		CFRelease(store);
		return -1;
	}
	CFRunLoopAddSource(w.rl, rls, kCFRunLoopDefaultMode);
	// Re-check after subscribing to close race window.
	st = pax_dynamic_store_has_proxy(port);
	if (st == 0) {
		w.converged = 1;
	} else if (st < 0) {
		w.err = 1;
	} else {
		CFRunLoopRunInMode(kCFRunLoopDefaultMode, timeoutSec, false);
		if (!w.converged && !w.err) {
			st = pax_dynamic_store_has_proxy(port);
			if (st == 0) w.converged = 1;
			else if (st < 0) w.err = 1;
		}
	}
	CFRunLoopRemoveSource(w.rl, rls, kCFRunLoopDefaultMode);
	CFRelease(rls);
	CFRelease(store);
	if (w.err) return -1;
	return w.converged ? 0 : 1;
}
*/
import "C"

import (
	"context"
	"errors"
	"runtime"
	"time"
)

// cleanupProxyNative clears any system proxy entry pointing to 127.0.0.1:<port>
// across all network services (including inactive/disabled ones) using native
// SCPreferences without spawning networksetup subprocesses.
func cleanupProxyNative(ctx context.Context, port int) error {
	const maxLockRetries = 6
	backoff := 20 * time.Millisecond
	for attempt := 0; attempt < maxLockRetries; attempt++ {
		if ctx.Err() != nil {
			return errors.New("core_proxy_clear_failed")
		}
		switch C.pax_cleanup_proxies_native(C.int(port)) {
		case 0:
			return nil
		case 1:
			// N10: SCPreferences lock busy; short bounded backoff.
			timer := time.NewTimer(backoff)
			select {
			case <-ctx.Done():
				timer.Stop()
				return errors.New("core_proxy_clear_failed")
			case <-timer.C:
			}
			backoff += 20 * time.Millisecond
		case -1:
			return errors.New("core_proxy_list_failed")
		default:
			return errors.New("core_proxy_clear_failed")
		}
	}
	return errors.New("core_proxy_clear_failed")
}

// releaseProxyNative clears Pax proxy entries and waits via SCDynamicStore
// change notifications (zero scutil subprocesses, zero 50ms polling).
func releaseProxyNative(ctx context.Context, port int) error {
	if err := cleanupProxyNative(ctx, port); err != nil {
		return err
	}
	// Fast check before locking an OS thread for CFRunLoop.
	switch C.pax_dynamic_store_has_proxy(C.int(port)) {
	case 0:
		return nil
	case -1:
		return errors.New("core_proxy_observation_failed")
	}

	// Event-driven wait in bounded slices so ctx cancellation is respected promptly.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	for {
		if ctx.Err() != nil {
			return errors.New("core_proxy_release_unconfirmed")
		}
		slice := 250 * time.Millisecond
		if dl, ok := ctx.Deadline(); ok {
			rem := time.Until(dl)
			if rem <= 0 {
				return errors.New("core_proxy_release_unconfirmed")
			}
			if rem < slice {
				slice = rem
			}
		}
		switch C.pax_wait_proxy_release_event(C.int(port), C.double(slice.Seconds())) {
		case 0:
			return nil
		case -1:
			return errors.New("core_proxy_observation_failed")
		}
	}
}
