#!/usr/bin/env python3
"""Prepare a pinned local module replacement without editing the module cache."""
import fcntl
import os
import shutil
import stat
import hashlib
import json
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parent.parent
version = "v0.9.7-0.20261215065133-72d5a0b1f096"
output = root / '.tools' / 'tun-guard' / version
module_dir = output / 'sing-tun'
stamp_file = output / '.prepared-stamp'

def compute_stamp():
    h = hashlib.sha256(version.encode())
    for p in (
        Path(__file__).resolve(),
        root / 'patches/sing-tun/route_guard_darwin.go',
        root / 'patches/sing-tun/route_guard_darwin_test.go',
    ):
        h.update(p.read_bytes())
    return h.hexdigest()

expected_stamp = compute_stamp()
if (stamp_file.is_file() and stamp_file.read_text().strip() == expected_stamp
        and (module_dir / 'tun_darwin.go').is_file()
        and (module_dir / 'pax_route_guard_darwin.go').is_file()):
    print(module_dir)
    sys.exit(0)

module = json.loads(subprocess.check_output(
    ["go", "mod", "download", "-json", "github.com/sagernet/sing-tun@" + version],
    cwd=root / "daemon", env={k: v for k, v in os.environ.items() if k != "GOFLAGS"}))
if module["Version"] != version:
    sys.exit("sing-tun changed: review ownership patch before building")
source = Path(module["Dir"]) / "tun_darwin.go"

# The exact source checksum pins the patch assumptions, not merely a version string.
expected = '108315202e27aa076ced6fc83abdff0c27b3c4f15791086f52147efd39ab4d27'
if hashlib.sha256(source.read_bytes()).hexdigest() != expected:
    sys.exit('sing-tun source checksum mismatch')

text = source.read_text()

# Track owned routes for ownership-checked cleanup without clobbering foreign routes.
old_struct_field = '\troutes              []darwinRoute'
if old_struct_field not in text:
    sys.exit('sing-tun NativeTun struct changed')
text = text.replace(old_struct_field, '\troutes              []darwinRoute\n\trouteSet            bool\n\tpaxRoutes           []paxRoute', 1)

# The owning utun descriptor is the authoritative resource. Darwin removes its
# routes on close (also verified by S0 crash cleanup), avoiding a delete race
# with a route another application may replace between observation and syscall.
old_close = 'err := E.Errors(t.unsetRoutes(), t.tunFile.Close())'
if old_close not in text:
    sys.exit('sing-tun Close route cleanup changed')
text = text.replace(old_close, 'err := t.tunFile.Close()', 1)

# Replace setRoutes/unsetRoutes to enforce:
# 1. Always resolve real utun index via stubbable paxInterfaceByName (avoiding nil InterfaceFinder).
# 2. Refuse replacing existing routes (EEXIST returns error directly).
# 3. Route adds/deletes through stubbable paxWriteRoute and record owned routes via paxRecordRoute.
set_start = text.index('func (t *NativeTun) setRoutes() error {')
unset_end = text.index('\nfunc useSocket', set_start)
pax_routes_block = '''func (t *NativeTun) setRoutes() error {
	if t.options.FileDescriptor != 0 {
		return nil
	}
	routeRanges, err := t.options.BuildAutoRouteRanges(false)
	if err != nil {
		return err
	}
	if len(routeRanges) == 0 {
		return nil
	}
	iff, err := paxInterfaceByName(t.options.Name)
	if err != nil {
		return E.Cause(err, "find tun interface")
	}
	interfaceIndex := iff.Index
	gateway4, gateway6 := t.options.Inet4GatewayAddr(), t.options.Inet6GatewayAddr()
	for _, destination := range common.Uniq(routeRanges) {
		gateway := gateway6
		if destination.Addr().Is4() {
			gateway = gateway4
		}
		err = paxWriteRoute(unix.RTM_ADD, t.options.InterfaceScope, interfaceIndex, destination, gateway)
		if err != nil {
			return E.Cause(err, "add route: ", destination)
		}
		t.paxRecordRoute(destination, gateway, interfaceIndex)
	}
	flushDNSCache()
	return nil
}

func (t *NativeTun) unsetRoutes() error { return t.paxUnsetRoutes() }
'''
text = text[:set_start] + pax_routes_block + text[unset_end:]

# Replace darwinRoute.exec with execRoute that carries owning PID + utun Index
# and reads kernel RIB acknowledgement so EEXIST / permission errors never slip through.
exec_start = text.index('func (r darwinRoute) exec(rtmType int) error {')
exec_end = text.index('\nfunc flushDNSCache', exec_start)
pax_exec_block = '''func execRoute(rtmType int, interfaceScope bool, interfaceIndex int, destination netip.Prefix, gateway netip.Addr) error {
	routeMessage := route.RouteMessage{
		Type:    rtmType,
		Version: unix.RTM_VERSION,
		Flags:   unix.RTF_STATIC | unix.RTF_GATEWAY,
		Seq:     1,
		ID:      uintptr(os.Getpid()),
		Index:   interfaceIndex,
	}
	if rtmType == unix.RTM_ADD {
		routeMessage.Flags |= unix.RTF_UP
	}
	if interfaceScope {
		routeMessage.Flags |= unix.RTF_IFSCOPE
	}
	if gateway.Is4() {
		routeMessage.Addrs = []route.Addr{
			syscall.RTAX_DST:     &route.Inet4Addr{IP: destination.Addr().As4()},
			syscall.RTAX_NETMASK: &route.Inet4Addr{IP: netip.MustParseAddr(net.IP(net.CIDRMask(destination.Bits(), 32)).String()).As4()},
			syscall.RTAX_GATEWAY: &route.Inet4Addr{IP: gateway.As4()},
		}
	} else {
		routeMessage.Addrs = []route.Addr{
			syscall.RTAX_DST:     &route.Inet6Addr{IP: destination.Addr().As16()},
			syscall.RTAX_NETMASK: &route.Inet6Addr{IP: netip.MustParseAddr(net.IP(net.CIDRMask(destination.Bits(), 128)).String()).As16()},
			syscall.RTAX_GATEWAY: &route.Inet6Addr{IP: gateway.As16()},
		}
	}
	request, err := routeMessage.Marshal()
	if err != nil {
		return err
	}
	return useSocket(unix.AF_ROUTE, unix.SOCK_RAW, 0, func(socketFd int) error {
		if err := unix.SetsockoptTimeval(socketFd, unix.SOL_SOCKET, unix.SO_RCVTIMEO, &unix.Timeval{Sec: 1}); err != nil {
			return err
		}
		if _, err := unix.Write(socketFd, request); err != nil {
			return err
		}
		buffer := make([]byte, 65536)
		for reads := 0; reads < 64; reads++ {
			n, err := unix.Read(socketFd, buffer)
			if err != nil {
				return err
			}
			messages, err := route.ParseRIB(route.RIBTypeRoute, buffer[:n])
			if err != nil {
				return err
			}
			for _, message := range messages {
				response, ok := message.(*route.RouteMessage)
				if ok && response.ID == uintptr(os.Getpid()) && response.Seq == 1 && response.Type == rtmType {
					return response.Err
				}
			}
		}
		return fmt.Errorf("route acknowledgement unavailable")
	})
}
'''
text = text[:exec_start] + pax_exec_block + text[exec_end:]
text = text.replace('\t"errors"\n', '')

output = root / '.tools' / 'tun-guard' / module['Version']
output.mkdir(parents=True, exist_ok=True)
lock = (output / 'prepare.lock').open('w')
fcntl.flock(lock, fcntl.LOCK_EX)
module_dir = output / 'sing-tun'
if not module_dir.exists():
    temporary = output / 'sing-tun.tmp'
    if temporary.exists():
        shutil.rmtree(temporary)
    shutil.copytree(module['Dir'], temporary)
    for entry in temporary.rglob('*'):
        entry.chmod(entry.stat().st_mode | stat.S_IWUSR | (stat.S_IXUSR if entry.is_dir() else 0))
    temporary.chmod(0o755)
    temporary.replace(module_dir)
for directory in module_dir.rglob('*'):
    if directory.is_dir():
        directory.chmod(directory.stat().st_mode | stat.S_IWUSR)
module_dir.chmod(0o755)

def save(path, content):
    if not path.exists() or path.read_text() != content:
        temporary = path.with_suffix('.tmp')
        temporary.write_text(content)
        temporary.replace(path)

text = subprocess.check_output(['gofmt'], input=text, text=True)
save(module_dir / 'tun_darwin.go', text)
save(module_dir / 'pax_route_guard_darwin.go', (root / 'patches/sing-tun/route_guard_darwin.go').read_text())
save(module_dir / 'pax_route_guard_darwin_test.go', (root / 'patches/sing-tun/route_guard_darwin_test.go').read_text())
staged_stamp = stamp_file.with_suffix('.tmp')
staged_stamp.write_text(expected_stamp + '\n')
staged_stamp.replace(stamp_file)
print(module_dir)
