//go:build !darwin

package core

type pfGuard interface {
	Arm(tunIface string, physIfaces []string) error
	Disarm() error
	CleanupStale() error
	Close() error
}

type noopPFGuard struct{}

func newNativePFGuard(string) pfGuard         { return noopPFGuard{} }
func (noopPFGuard) Arm(string, []string) error { return nil }
func (noopPFGuard) Disarm() error              { return nil }
func (noopPFGuard) CleanupStale() error        { return nil }
func (noopPFGuard) Close() error               { return nil }

func activePhysicalInterfaces() []string { return nil }
