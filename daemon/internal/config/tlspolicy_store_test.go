package config

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPolicyStorePersistsWithoutSecretsAndRejectsUnsafeFile(t *testing.T) {
	directory := t.TempDir()
	if err := os.Chmod(directory, 0700); err != nil {
		t.Fatal(err)
	}
	var store *TLSPolicyStore
	p := tlsProfile()
	p.TLSSkipSuggested = true
	// macOS temporary parent may contain symlink; use an explicitly resolved private parent.
	resolved, err := filepath.EvalSymlinks(directory)
	if err != nil {
		t.Fatal(err)
	}
	store = NewTLSPolicyStore(filepath.Join(resolved, "tls.json"), uint32(os.Getuid()))
	view, err := store.Resolve(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Update(context.Background(), p, view.IdentityToken, view.Revision, TLSSkip, true); err != nil {
		t.Fatal(err)
	}
	reopened := NewTLSPolicyStore(store.path, uint32(os.Getuid()))
	v, err := reopened.Resolve(context.Background(), p)
	if err != nil || v.NeedsConfirmation {
		t.Fatal("saved consent lost")
	}
	if err := os.Chmod(store.path, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := reopened.Resolve(context.Background(), p); err != ErrTLSStore {
		t.Fatal("unsafe mode accepted")
	}
}

func TestCancelledPolicyWriteCannotCommitLater(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	store := NewTLSPolicyStore(filepath.Join(dir, "tls.json"), uint32(os.Getuid()))
	p := tlsProfile()
	view, err := store.Resolve(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	store.beforeCommit = func(ctx context.Context) { <-ctx.Done() }
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Millisecond)
	defer cancel()
	if err := store.Update(ctx, p, view.IdentityToken, view.Revision, TLSSkip, true); err != ErrTLSSave {
		t.Fatalf("timeout=%v", err)
	}
	// Wait for the same single I/O owner to release; no cancelled write can pass rename.
	store.gate <- struct{}{}
	<-store.gate
	store.beforeCommit = nil
	unchanged, err := store.Resolve(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	if unchanged.Mode != TLSStrict || unchanged.UserOverride {
		t.Fatal("late cancelled write committed")
	}
}

func TestDiagnosticLookupCannotInvalidateSavedConsent(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	store := NewTLSPolicyStore(filepath.Join(dir, "tls.json"), uint32(os.Getuid()))
	p := tlsProfile()
	view, err := store.Resolve(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Update(context.Background(), p, view.IdentityToken, view.Revision, TLSSkip, true); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(store.path)
	if err != nil {
		t.Fatal(err)
	}
	foreign := p
	foreign.Server = "other.example"
	if _, err := store.Lookup(foreign); err != ErrTLSStale {
		t.Fatal("diagnostic foreign identity accepted")
	}
	after, err := os.ReadFile(store.path)
	if err != nil {
		t.Fatal(err)
	}
	if string(before) != string(after) {
		t.Fatal("diagnostic changed product consent")
	}
}

func TestPrivateStoresChownToNonRootOwnerUnderRoot(t *testing.T) {
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(dir, 0700); err != nil {
		t.Fatal(err)
	}
	owner := uint32(os.Getuid())
	if owner == 0 {
		t.Skip("requires non-root uid to verify non-root chown branch")
	}
	type chownCall struct{ uid, gid int }
	var calls []chownCall
	origEUID, origChown := storeEffectiveUID, storeFileChown
	t.Cleanup(func() {
		storeEffectiveUID = origEUID
		storeFileChown = origChown
	})
	storeEffectiveUID = func() int { return 0 }
	storeFileChown = func(_ *os.File, uid, gid int) error {
		calls = append(calls, chownCall{uid: uid, gid: gid})
		return nil
	}

	catStore := NewCatalogStore(filepath.Join(dir, "routes.json"), owner)
	if err := catStore.Save(context.Background(), NewCatalog()); err != nil {
		t.Fatalf("CatalogStore.Save failed: %v", err)
	}
	if len(calls) != 1 || calls[0] != (chownCall{uid: int(owner), gid: -1}) {
		t.Fatalf("CatalogStore.Save chown calls=%v, want [{%d -1}]", calls, owner)
	}

	tlsStore := NewTLSPolicyStore(filepath.Join(dir, "tls.json"), owner)
	p := tlsProfile()
	view, err := tlsStore.Resolve(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	calls = nil
	if err := tlsStore.Update(context.Background(), p, view.IdentityToken, view.Revision, TLSSkip, true); err != nil {
		t.Fatalf("TLSPolicyStore.Update failed: %v", err)
	}
	if len(calls) != 1 || calls[0] != (chownCall{uid: int(owner), gid: -1}) {
		t.Fatalf("TLSPolicyStore.Update chown calls=%v, want [{%d -1}]", calls, owner)
	}

	calls = nil
	tmp, err := os.CreateTemp(dir, ".owner-zero-")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	defer func() { _ = tmp.Close() }()
	if err := ensureOwnedPrivateFile(tmp, 0); err != nil {
		t.Fatalf("ensureOwnedPrivateFile(0) failed: %v", err)
	}
	if len(calls) != 1 || calls[0] != (chownCall{uid: 0, gid: 0}) {
		t.Fatalf("ensureOwnedPrivateFile(0) chown calls=%v, want [{0 0}]", calls)
	}

	calls = nil
	storeEffectiveUID = func() int { return int(owner) }
	info, err := tmp.Stat()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := healRootOwnedPrivateFile(tmp, info, owner); err != nil {
		t.Fatal(err)
	}
	if len(calls) != 0 {
		t.Fatalf("non-root healRootOwnedPrivateFile must not chown, got %v", calls)
	}
}
