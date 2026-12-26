//go:build !darwin || !cgo

package core

const paxDNSServiceKey = "State:/Network/Service/dev.moore.pax-connect.dns/DNS"

type dnsTakeover interface {
	Arm(ipv6 bool) error
	Disarm() error
	Close() error
}

type noopDNSTakeover struct{}

func newNativeDNSTakeover() dnsTakeover { return noopDNSTakeover{} }
func (noopDNSTakeover) Arm(bool) error  { return nil }
func (noopDNSTakeover) Disarm() error   { return nil }
func (noopDNSTakeover) Close() error    { return nil }

func markSelfDNSMutation() {}
func isSelfDNSWindow() bool {
	return false
}
