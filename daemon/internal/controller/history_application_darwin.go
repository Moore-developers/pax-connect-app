//go:build darwin && cgo

package controller

/*
#cgo LDFLAGS: -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>

static void pax_cf_copy_str(CFDictionaryRef dict, CFStringRef key, char *out, size_t cap) {
	if (!out || cap == 0) return;
	out[0] = '\0';
	if (!dict || !key) return;
	CFTypeRef v = CFDictionaryGetValue(dict, key);
	if (!v || CFGetTypeID(v) != CFStringGetTypeID()) return;
	CFStringGetCString((CFStringRef)v, out, (CFIndex)cap, kCFStringEncodingUTF8);
}

// pax_parse_info_plist decodes binary or XML Info.plist in-process (~15 us, 0 subprocesses).
static int pax_parse_info_plist(const void *bytes, size_t len,
                                char *outID, size_t idCap,
                                char *outDisplay, size_t displayCap,
                                char *outName, size_t nameCap) {
	if (!bytes || len == 0) return 0;
	CFDataRef data = CFDataCreateWithBytesNoCopy(kCFAllocatorDefault, (const UInt8 *)bytes, (CFIndex)len, kCFAllocatorNull);
	if (!data) return 0;
	CFPropertyListRef plist = CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL);
	CFRelease(data);
	if (!plist) return 0;
	if (CFGetTypeID(plist) != CFDictionaryGetTypeID()) {
		CFRelease(plist);
		return 0;
	}
	CFDictionaryRef dict = (CFDictionaryRef)plist;
	pax_cf_copy_str(dict, CFSTR("CFBundleIdentifier"), outID, idCap);
	pax_cf_copy_str(dict, CFSTR("CFBundleDisplayName"), outDisplay, displayCap);
	pax_cf_copy_str(dict, CFSTR("CFBundleName"), outName, nameCap);
	CFRelease(plist);
	return outID[0] != '\0' ? 1 : 0;
}
*/
import "C"

import "unsafe"

func parseInfoPlistNative(data []byte) (bundleID, displayName, bundleName string, ok bool) {
	if len(data) == 0 {
		return "", "", "", false
	}
	var idBuf [256]C.char
	var dispBuf [256]C.char
	var nameBuf [256]C.char
	rc := C.pax_parse_info_plist(
		unsafe.Pointer(&data[0]),
		C.size_t(len(data)),
		&idBuf[0], C.size_t(len(idBuf)),
		&dispBuf[0], C.size_t(len(dispBuf)),
		&nameBuf[0], C.size_t(len(nameBuf)),
	)
	if rc == 0 {
		return "", "", "", false
	}
	return C.GoString(&idBuf[0]), C.GoString(&dispBuf[0]), C.GoString(&nameBuf[0]), true
}
