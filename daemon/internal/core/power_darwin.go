//go:build darwin && cgo

package core

/*
#cgo LDFLAGS: -framework IOKit -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <stdint.h>

extern void paxPowerEventCallback(uintptr_t handle, int sleeping);

typedef struct {
	io_connect_t rootPort;
	IONotificationPortRef notifyPort;
	io_object_t notifier;
	CFRunLoopRef rl;
	uintptr_t handle;
} pax_power_ctx_t;

static void pax_io_power_cb(void *refcon, io_service_t service, natural_t msgType, void *msgArg) {
	(void)service;
	pax_power_ctx_t *p = (pax_power_ctx_t *)refcon;
	switch (msgType) {
	case kIOMessageCanSystemSleep:
		IOAllowPowerChange(p->rootPort, (long)msgArg);
		break;
	case kIOMessageSystemWillSleep:
		paxPowerEventCallback(p->handle, 1);
		IOAllowPowerChange(p->rootPort, (long)msgArg);
		break;
	case kIOMessageSystemHasPoweredOn:
		paxPowerEventCallback(p->handle, 0);
		break;
	default:
		break;
	}
}

static pax_power_ctx_t* pax_power_start(uintptr_t handle) {
	pax_power_ctx_t *p = (pax_power_ctx_t *)calloc(1, sizeof(pax_power_ctx_t));
	if (!p) return NULL;
	p->handle = handle;
	p->rl = CFRunLoopGetCurrent();
	CFRetain(p->rl);
	p->rootPort = IORegisterForSystemPower(p, &p->notifyPort, pax_io_power_cb, &p->notifier);
	if (p->rootPort == 0) {
		CFRelease(p->rl);
		free(p);
		return NULL;
	}
	CFRunLoopAddSource(p->rl, IONotificationPortGetRunLoopSource(p->notifyPort), kCFRunLoopDefaultMode);
	return p;
}

static void pax_power_run(void) {
	CFRunLoopRun();
}

static void pax_power_stop_runloop(pax_power_ctx_t *p) {
	if (p && p->rl) {
		CFRunLoopStop(p->rl);
	}
}

static void pax_power_cleanup(pax_power_ctx_t *p) {
	if (!p) return;
	if (p->notifyPort) {
		CFRunLoopRemoveSource(p->rl, IONotificationPortGetRunLoopSource(p->notifyPort), kCFRunLoopDefaultMode);
		IODeregisterForSystemPower(&p->notifier);
		IOServiceClose(p->rootPort);
		IONotificationPortDestroy(p->notifyPort);
	}
	if (p->rl) {
		CFRelease(p->rl);
	}
	free(p);
}
*/
import "C"

import (
	"context"
	"runtime"
	"runtime/cgo"
	"sync"
)

//export paxPowerEventCallback
func paxPowerEventCallback(handle C.uintptr_t, sleeping C.int) {
	h := cgo.Handle(handle)
	ch, ok := h.Value().(chan bool)
	if !ok {
		return
	}
	val := sleeping != 0
	// Non-blocking send: coalesce to latest power state so we never stall IOKit.
	select {
	case ch <- val:
	default:
		select {
		case <-ch:
		default:
		}
		select {
		case ch <- val:
		default:
		}
	}
}

// startNativePowerWatch registers with macOS IOKit for kernel-level sleep/wake
// events so pax-core reacts within milliseconds without waiting for App Nap or gRPC.
func startNativePowerWatch(ctx context.Context) (<-chan bool, func()) {
	events := make(chan bool, 1)
	handle := cgo.NewHandle(events)

	var (
		mu      sync.Mutex
		pctx    *C.pax_power_ctx_t
		stopped bool
	)
	ready := make(chan struct{})
	done := make(chan struct{})

	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		defer close(done)
		defer handle.Delete()

		p := C.pax_power_start(C.uintptr_t(handle))
		mu.Lock()
		pctx = p
		alreadyStopped := stopped
		mu.Unlock()
		close(ready)
		if p == nil {
			return
		}
		if !alreadyStopped {
			C.pax_power_run()
		}
		C.pax_power_cleanup(p)
	}()

	stop := func() {
		<-ready
		mu.Lock()
		stopped = true
		p := pctx
		mu.Unlock()
		if p != nil {
			C.pax_power_stop_runloop(p)
		}
		<-done
	}

	go func() {
		<-ctx.Done()
		stop()
	}()

	return events, stop
}
