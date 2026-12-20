//go:build darwin

package main

/*
#include <dispatch/dispatch.h>

extern void paxGoMemoryPressureCallback(void);

static void paxMemoryPressureHandler(void *ctx) {
	(void)ctx;
	paxGoMemoryPressureCallback();
}

static dispatch_source_t paxStartMemoryPressureSource(void) {
	dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
	dispatch_source_t src = dispatch_source_create(
		DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,
		0,
		DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
		q);
	if (src == NULL) {
		return NULL;
	}
	dispatch_source_set_event_handler_f(src, paxMemoryPressureHandler);
	dispatch_resume(src);
	return src;
}

static void paxStopMemoryPressureSource(dispatch_source_t src) {
	if (src != NULL) {
		dispatch_source_cancel(src);
		dispatch_release(src);
	}
}
*/
import "C"

import (
	"context"
	"sync"
)

var (
	memPressureMu sync.Mutex
	memPressureCh chan struct{}
)

//export paxGoMemoryPressureCallback
func paxGoMemoryPressureCallback() {
	memPressureMu.Lock()
	ch := memPressureCh
	memPressureMu.Unlock()
	if ch != nil {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

// watchMemoryPressure subscribes to Darwin DISPATCH_SOURCE_TYPE_MEMORYPRESSURE (WARN/CRITICAL)
// with zero polling goroutines and zero timers.
func watchMemoryPressure(ctx context.Context) (<-chan struct{}, func()) {
	ch := make(chan struct{}, 1)
	memPressureMu.Lock()
	memPressureCh = ch
	memPressureMu.Unlock()

	src := C.paxStartMemoryPressureSource()
	var once sync.Once
	stop := func() {
		once.Do(func() {
			C.paxStopMemoryPressureSource(src)
			memPressureMu.Lock()
			if memPressureCh == ch {
				memPressureCh = nil
			}
			memPressureMu.Unlock()
		})
	}
	go func() {
		<-ctx.Done()
		stop()
	}()
	return ch, stop
}
