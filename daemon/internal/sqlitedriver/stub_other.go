//go:build !darwin

package sqlitedriver

// BackendName identifies the active SQLite driver implementation.
func BackendName() string { return "unsupported" }

func registerScalarBackend(_ string, _ int, _ bool, _ ScalarFunc) {}
