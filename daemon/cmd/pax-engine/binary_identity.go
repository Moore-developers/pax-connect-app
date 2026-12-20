package main

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
)

type binaryIdentity struct {
	fingerprint string
}

// computeBinaryIdentity computes the daemon service fingerprint
// (sha256(pax-engine || plist)) using a fixed 256 KiB streaming buffer to avoid
// a 48 MiB startup heap spike.
func computeBinaryIdentity() (binaryIdentity, error) {
	executable, err := os.Executable()
	if err != nil {
		return binaryIdentity{}, err
	}
	f, err := os.Open(executable)
	if err != nil {
		return binaryIdentity{}, err
	}
	defer func() { _ = f.Close() }()

	h := sha256.New()
	buf := make([]byte, 256*1024)
	if _, err = io.CopyBuffer(h, f, buf); err != nil {
		return binaryIdentity{}, err
	}

	plistPath := filepath.Join(filepath.Dir(filepath.Dir(executable)), "Library", "LaunchDaemons", "dev.moore.pax-connect.daemon.plist")
	plistData, err := os.ReadFile(plistPath)
	if err != nil {
		return binaryIdentity{}, err
	}
	_, _ = h.Write(plistData)
	fp := hex.EncodeToString(h.Sum(nil))
	return binaryIdentity{fingerprint: fp}, nil
}
