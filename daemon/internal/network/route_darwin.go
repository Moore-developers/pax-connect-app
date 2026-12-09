//go:build darwin && cgo

package network

/*
#include <arpa/inet.h>
#include <errno.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <netinet/in.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#define PAX_SA_ROUNDUP(a) ((a) > 0 ? (1 + (((a) - 1) | (sizeof(uint32_t) - 1))) : sizeof(uint32_t))

// pax_route_get performs a native PF_ROUTE RTM_GET lookup matching macOS `/sbin/route -n get`.
// - family: AF_INET or AF_INET6
// - dstBytes: 4 bytes (IPv4) or 16 bytes (IPv6); all-zero selects default route (with RTA_NETMASK)
// - ifScope: 0 for global lookup, >0 for macOS -ifscope <iface>
// Returns: 0 on success, ESRCH if no route, or positive errno / -1 on error.
static int pax_route_get(int family, const uint8_t *dstBytes, int isDefault, unsigned int ifScope,
                         char *outIfName, size_t outIfCap, char *outGw, size_t outGwCap) {
	if (outIfCap > 0) outIfName[0] = '\0';
	if (outGwCap > 0) outGw[0] = '\0';

	int fd = socket(PF_ROUTE, SOCK_RAW, family);
	if (fd < 0) return errno ? errno : -1;

	struct timeval tv;
	tv.tv_sec = 2;
	tv.tv_usec = 0;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

	uint8_t reqBuf[512];
	memset(reqBuf, 0, sizeof(reqBuf));
	struct rt_msghdr *rtm = (struct rt_msghdr *)reqBuf;
	rtm->rtm_type = RTM_GET;
	rtm->rtm_version = RTM_VERSION;
	rtm->rtm_flags = RTF_UP | RTF_GATEWAY | RTF_STATIC;
	rtm->rtm_addrs = RTA_DST | RTA_IFP;
	if (isDefault) {
		rtm->rtm_addrs |= RTA_NETMASK;
	}
	if (ifScope > 0) {
		rtm->rtm_flags |= RTF_IFSCOPE;
		rtm->rtm_index = (unsigned short)ifScope;
	}
	static uint32_t seqCounter = 1;
	int seq = (int)__sync_fetch_and_add(&seqCounter, 1);
	pid_t pid = getpid();
	rtm->rtm_seq = seq;

	uint8_t *p = reqBuf + sizeof(struct rt_msghdr);

	// 1. RTA_DST
	if (family == AF_INET) {
		struct sockaddr_in *sin = (struct sockaddr_in *)p;
		sin->sin_len = sizeof(struct sockaddr_in);
		sin->sin_family = AF_INET;
		memcpy(&sin->sin_addr, dstBytes, 4);
		p += PAX_SA_ROUNDUP(sin->sin_len);
	} else if (family == AF_INET6) {
		struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)p;
		sin6->sin6_len = sizeof(struct sockaddr_in6);
		sin6->sin6_family = AF_INET6;
		memcpy(&sin6->sin6_addr, dstBytes, 16);
		p += PAX_SA_ROUNDUP(sin6->sin6_len);
	} else {
		close(fd);
		return EINVAL;
	}

	// 2. RTA_NETMASK (only for default route 0.0.0.0/0 or ::/0)
	if (isDefault) {
		if (family == AF_INET) {
			struct sockaddr_in *mask = (struct sockaddr_in *)p;
			mask->sin_len = sizeof(struct sockaddr_in);
			mask->sin_family = AF_INET;
			p += PAX_SA_ROUNDUP(mask->sin_len);
		} else {
			struct sockaddr_in6 *mask6 = (struct sockaddr_in6 *)p;
			mask6->sin6_len = sizeof(struct sockaddr_in6);
			mask6->sin6_family = AF_INET6;
			p += PAX_SA_ROUNDUP(mask6->sin6_len);
		}
	}

	// 3. RTA_IFP
	struct sockaddr_dl *sdl = (struct sockaddr_dl *)p;
	sdl->sdl_len = sizeof(struct sockaddr_dl);
	sdl->sdl_family = AF_LINK;
	p += PAX_SA_ROUNDUP(sdl->sdl_len);

	rtm->rtm_msglen = (unsigned short)(p - reqBuf);

	ssize_t wn = write(fd, reqBuf, rtm->rtm_msglen);
	if (wn < 0) {
		int e = errno;
		close(fd);
		return e ? e : -1;
	}

	uint8_t respBuf[2048];
	for (int tries = 0; tries < 64; tries++) {
		ssize_t rn = read(fd, respBuf, sizeof(respBuf));
		if (rn < 0) {
			int e = errno;
			close(fd);
			return e ? e : -1;
		}
		if ((size_t)rn < sizeof(struct rt_msghdr)) continue;
		struct rt_msghdr *rr = (struct rt_msghdr *)respBuf;
		if (rr->rtm_type != RTM_GET || rr->rtm_pid != pid || rr->rtm_seq != seq) {
			continue;
		}
		if (rr->rtm_errno != 0) {
			int e = rr->rtm_errno;
			close(fd);
			return e;
		}
		// Extract interface name from rtm_index first.
		if (rr->rtm_index > 0) {
			char nameBuf[IF_NAMESIZE];
			if (if_indextoname(rr->rtm_index, nameBuf) != NULL) {
				strncpy(outIfName, nameBuf, outIfCap - 1);
				outIfName[outIfCap - 1] = '\0';
			}
		}
		// Walk returned sockaddrs to extract RTA_GATEWAY (and RTA_IFP fallback).
		uint8_t *cur = respBuf + sizeof(struct rt_msghdr);
		uint8_t *end = respBuf + rn;
		for (int bit = 0; bit < RTAX_MAX && cur < end; bit++) {
			if (!(rr->rtm_addrs & (1 << bit))) continue;
			struct sockaddr *sa = (struct sockaddr *)cur;
			size_t step = PAX_SA_ROUNDUP(sa->sa_len);
			if (cur + step > end) break;
			if (bit == RTAX_GATEWAY && outGwCap > 0) {
				if (sa->sa_family == AF_INET) {
					struct sockaddr_in *gw = (struct sockaddr_in *)sa;
					inet_ntop(AF_INET, &gw->sin_addr, outGw, (socklen_t)outGwCap);
				} else if (sa->sa_family == AF_INET6) {
					struct sockaddr_in6 *gw6 = (struct sockaddr_in6 *)sa;
					inet_ntop(AF_INET6, &gw6->sin6_addr, outGw, (socklen_t)outGwCap);
				}
			} else if (bit == RTAX_IFP && outIfName[0] == '\0' && sa->sa_family == AF_LINK) {
				struct sockaddr_dl *ifp = (struct sockaddr_dl *)sa;
				if (ifp->sdl_nlen > 0 && (size_t)ifp->sdl_nlen < outIfCap) {
					memcpy(outIfName, ifp->sdl_data, ifp->sdl_nlen);
					outIfName[ifp->sdl_nlen] = '\0';
				}
			}
			cur += step;
		}
		close(fd);
		return 0;
	}
	close(fd);
	return ETIMEDOUT;
}
*/
import "C"

import (
	"context"
	"net"
	"net/netip"
	"syscall"
	"unsafe"
)

type routeLookupResult struct {
	Interface string
	Gateway   string
}

// lookupRouteNative queries the macOS kernel routing table directly via PF_ROUTE
// RTM_GET without spawning /sbin/route subprocesses.
func lookupRouteNative(ctx context.Context, target string, ifScopeName string) (routeLookupResult, error) {
	if ctx != nil && ctx.Err() != nil {
		return routeLookupResult{}, ctx.Err()
	}
	var family C.int
	var dst [16]byte
	isDefault := C.int(0)
	if target == "default" {
		family = C.AF_INET
		isDefault = 1
	} else {
		addr, err := netip.ParseAddr(target)
		if err != nil {
			return routeLookupResult{}, errObservationUnavailable
		}
		addr = addr.Unmap()
		if addr.Is4() {
			family = C.AF_INET
			b4 := addr.As4()
			copy(dst[:4], b4[:])
		} else {
			family = C.AF_INET6
			b16 := addr.As16()
			copy(dst[:], b16[:])
		}
	}

	var scopeIdx C.uint
	if ifScopeName != "" {
		iface, err := net.InterfaceByName(ifScopeName)
		if err != nil || iface.Index <= 0 {
			return routeLookupResult{}, errObservationUnavailable
		}
		scopeIdx = C.uint(iface.Index)
	}

	var ifName [64]C.char
	var gw [64]C.char
	rc := C.pax_route_get(
		family,
		(*C.uint8_t)(unsafe.Pointer(&dst[0])),
		isDefault,
		scopeIdx,
		&ifName[0],
		C.size_t(len(ifName)),
		&gw[0],
		C.size_t(len(gw)),
	)
	if rc != 0 {
		if syscall.Errno(rc) == syscall.ESRCH {
			return routeLookupResult{}, ErrNoRoute
		}
		return routeLookupResult{}, errObservationUnavailable
	}
	res := routeLookupResult{
		Interface: C.GoString(&ifName[0]),
		Gateway:   C.GoString(&gw[0]),
	}
	if res.Interface == "" {
		return routeLookupResult{}, errObservationUnavailable
	}
	return res, nil
}
