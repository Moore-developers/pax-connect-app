//go:build !darwin

package cfoptimizer

import (
	"context"
	"errors"
	"time"
)

type KqueueOptions struct {
	InterfaceIndex int
	Port           int
	Concurrency    int
	MaxSYNPerSec   int
	InitialTimeout time.Duration
	AdaptiveCutoff bool
	MinCutoff      time.Duration
	MaxCutoff      time.Duration
}

func ProbeTCPKqueue(_ context.Context, _ []string, _ KqueueOptions, _ func(ip string, rtt time.Duration, err error)) error {
	return errors.New("kqueue_unsupported")
}
