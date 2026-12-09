package entrypoints

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"pax-connect/daemon/internal/core"
	"pax-connect/daemon/internal/singbox"
)

// RunCore runs the root-only pax-core process.
func RunCore(version string) {
	var o core.Options
	fs := flag.NewFlagSet("pax-core", flag.ExitOnError)
	showKernel := fs.Bool("kernel-version", false, "print embedded sing-box version")
	fs.IntVar(&o.OwnerPID, "owner-pid", 0, "owner process PID")
	fs.IntVar(&o.OwnerUID, "owner-uid", 0, "owner user UID")
	fs.StringVar(&o.Socket, "socket", "/private/var/run/pax-core/core.sock", "private core Unix socket")
	fs.StringVar(&o.Resources, "resources", "", "bundle rule-set directory")
	fs.StringVar(&o.State, "state", "/private/var/run/pax-core/state", "root-owned private state directory")
	fs.IntVar(&o.MixedPort, "mixed-port", 0, "Pax loopback mixed port")
	fs.BoolVar(&o.Replace, "replace", false, "replace only this App's identity-recorded core")
	_ = fs.Parse(os.Args[1:])
	if *showKernel {
		fmt.Println(singbox.PinnedModuleVersion)
		return
	}
	o.Version = version
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer cancel()
	configureCoreMemory(ctx)
	// Runtime context outlives cancellation so cleanup can finish.
	r := singbox.NewCoreRuntime(context.Background())
	if err := core.Run(ctx, o, r, singbox.ValidateCoreOptions); err != nil {
		fmt.Fprintln(os.Stderr, "pax-core:", err)
		os.Exit(1)
	}
}
