package main

import "testing"

func TestElasticEngineMemoryBudgetBurstAndRestore(t *testing.T) {
	var lastGC int
	var lastLimit int64
	var freeCalls int

	b := &EngineMemoryBudget{
		steadyLimit: engineSteadyMemoryLimit,
		burstLimit:  engineBurstMemoryLimit,
		steadyGC:    engineSteadyGCPercent,
		burstGC:     engineBurstGCPercent,
		setGC: func(v int) int {
			prev := lastGC
			lastGC = v
			return prev
		},
		setLimit: func(v int64) int64 {
			prev := lastLimit
			lastLimit = v
			return prev
		},
		freeOS: func() { freeCalls++ },
	}
	b.applyLocked(false)
	if lastGC != engineSteadyGCPercent || lastLimit != engineSteadyMemoryLimit {
		t.Fatalf("unexpected steady config: gc=%d limit=%d", lastGC, lastLimit)
	}

	// Overlapping bursts are reference-counted.
	b.EnterBurst()
	b.EnterBurst()
	if lastGC != engineBurstGCPercent || lastLimit != engineBurstMemoryLimit {
		t.Fatalf("expected burst config: gc=%d limit=%d", lastGC, lastLimit)
	}
	if freeCalls != 0 {
		t.Fatalf("must not scavenge during burst, freeCalls=%d", freeCalls)
	}

	// First LeaveBurst keeps burst active.
	b.LeaveBurst()
	if lastLimit != engineBurstMemoryLimit || freeCalls != 0 {
		t.Fatalf("premature restore while refcount=1: limit=%d freeCalls=%d", lastLimit, freeCalls)
	}

	// Final LeaveBurst restores 128 MiB steady ceiling and triggers FreeOSMemory.
	b.LeaveBurst()
	if lastGC != engineSteadyGCPercent || lastLimit != engineSteadyMemoryLimit || freeCalls != 1 {
		t.Fatalf("expected steady restore + FreeOSMemory: gc=%d limit=%d freeCalls=%d", lastGC, lastLimit, freeCalls)
	}
}

func TestEngineSteadyMemoryLimitAvoidsGCThrashing(t *testing.T) {
	const minSafeSteadyLimit = 96 << 20
	if engineSteadyMemoryLimit < minSafeSteadyLimit {
		t.Fatalf("engineSteadyMemoryLimit=%d is below safe steady floor %d (risk of GC thrashing)", engineSteadyMemoryLimit, minSafeSteadyLimit)
	}
	if engineBurstMemoryLimit <= engineSteadyMemoryLimit {
		t.Fatalf("engineBurstMemoryLimit=%d must exceed engineSteadyMemoryLimit=%d", engineBurstMemoryLimit, engineSteadyMemoryLimit)
	}
}
