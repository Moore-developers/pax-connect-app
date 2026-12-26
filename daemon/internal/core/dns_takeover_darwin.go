//go:build darwin && cgo

package core

/*
#cgo LDFLAGS: -framework CoreFoundation -framework SystemConfiguration
#include <CoreFoundation/CoreFoundation.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <stdlib.h>

static const CFStringRef kPaxDNSServiceKey = CFSTR("State:/Network/Service/dev.moore.pax-connect.dns/DNS");

static SCDynamicStoreRef pax_dns_store_create(void) {
	const void *optKeys[1] = { kSCDynamicStoreUseSessionKeys };
	const void *optVals[1] = { kCFBooleanTrue };
	CFDictionaryRef opts = CFDictionaryCreate(
		NULL, optKeys, optVals, 1,
		&kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks
	);
	if (!opts) return NULL;
	SCDynamicStoreRef store = SCDynamicStoreCreateWithOptions(
		NULL, CFSTR("Pax core dns takeover"), opts, NULL, NULL
	);
	CFRelease(opts);
	return store;
}

static int pax_dns_store_arm(SCDynamicStoreRef store, int withIPv6) {
	if (!store) return -1;
	CFStringRef v4 = CFSTR("172.29.231.2");
	CFStringRef v6 = CFSTR("fdfe:dcba:9876::2");
	const void *addrs[2] = { v4, v6 };
	CFIndex addrCount = withIPv6 ? 2 : 1;
	CFArrayRef addrArr = CFArrayCreate(NULL, addrs, addrCount, &kCFTypeArrayCallBacks);
	if (!addrArr) return -2;

	CFStringRef empty = CFSTR("");
	const void *domains[1] = { empty };
	CFArrayRef domainArr = CFArrayCreate(NULL, domains, 1, &kCFTypeArrayCallBacks);
	if (!domainArr) {
		CFRelease(addrArr);
		return -2;
	}

	int orderVal = 1;
	CFNumberRef orderNum = CFNumberCreate(NULL, kCFNumberIntType, &orderVal);
	if (!orderNum) {
		CFRelease(domainArr);
		CFRelease(addrArr);
		return -2;
	}
	const void *orders[1] = { orderNum };
	CFArrayRef orderArr = CFArrayCreate(NULL, orders, 1, &kCFTypeArrayCallBacks);
	CFRelease(orderNum);
	if (!orderArr) {
		CFRelease(domainArr);
		CFRelease(addrArr);
		return -2;
	}

	const void *dictKeys[3] = {
		kSCPropNetDNSServerAddresses,
		kSCPropNetDNSSupplementalMatchDomains,
		kSCPropNetDNSSupplementalMatchOrders
	};
	const void *dictVals[3] = { addrArr, domainArr, orderArr };
	CFDictionaryRef dict = CFDictionaryCreate(
		NULL, dictKeys, dictVals, 3,
		&kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks
	);
	CFRelease(addrArr);
	CFRelease(domainArr);
	CFRelease(orderArr);
	if (!dict) return -2;

	Boolean ok = SCDynamicStoreSetValue(store, kPaxDNSServiceKey, dict);
	CFRelease(dict);
	return ok ? 0 : SCError();
}

static int pax_dns_store_disarm(SCDynamicStoreRef store) {
	if (!store) return 0;
	Boolean ok = SCDynamicStoreRemoveValue(store, kPaxDNSServiceKey);
	if (ok) return 0;
	int code = SCError();
	if (code == kSCStatusNoKey) return 0;
	return code;
}

static void pax_dns_store_release(SCDynamicStoreRef store) {
	if (store) CFRelease(store);
}
*/
import "C"

import (
	"fmt"
	"sync"
)

const paxDNSServiceKey = "State:/Network/Service/dev.moore.pax-connect.dns/DNS"

type dnsTakeover interface {
	Arm(ipv6 bool) error
	Disarm() error
	Close() error
}

type nativeDNSTakeover struct {
	mu     sync.Mutex
	store  C.SCDynamicStoreRef
	armed  bool
	ipv6   bool
	closed bool
}

func newNativeDNSTakeover() dnsTakeover {
	return &nativeDNSTakeover{}
}

func (d *nativeDNSTakeover) Arm(ipv6 bool) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return nil
	}
	if d.armed && d.ipv6 == ipv6 {
		return nil
	}
	if d.store == 0 {
		d.store = C.pax_dns_store_create()
		if d.store == 0 {
			return fmt.Errorf("sc_dynamic_store_create_failed")
		}
	}
	markSelfDNSMutation()
	withV6 := C.int(0)
	if ipv6 {
		withV6 = 1
	}
	if rc := C.pax_dns_store_arm(d.store, withV6); rc != 0 {
		return fmt.Errorf("sc_dns_arm_failed:%d", int(rc))
	}
	d.armed = true
	d.ipv6 = ipv6
	return nil
}

func (d *nativeDNSTakeover) Disarm() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.armed && d.store == 0 {
		return nil
	}
	if d.store == 0 {
		d.armed = false
		d.ipv6 = false
		return nil
	}
	markSelfDNSMutation()
	rc := C.pax_dns_store_disarm(d.store)
	d.armed = false
	d.ipv6 = false
	if rc != 0 {
		return fmt.Errorf("sc_dns_disarm_failed:%d", int(rc))
	}
	return nil
}

func (d *nativeDNSTakeover) Close() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return nil
	}
	d.closed = true
	var err error
	if d.store != 0 {
		if d.armed {
			markSelfDNSMutation()
			if rc := C.pax_dns_store_disarm(d.store); rc != 0 {
				err = fmt.Errorf("sc_dns_disarm_failed:%d", int(rc))
			}
		}
		C.pax_dns_store_release(d.store)
		d.store = 0
	}
	d.armed = false
	d.ipv6 = false
	return err
}
