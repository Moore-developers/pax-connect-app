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
	coreHash    string
}

// computeBinaryIdentity computes both the core executable SHA-256 and the daemon service
// fingerprint (sha256(pax-connectd || plist)) in a single streaming pass whenever pax-core
// resolves to the same underlying binary as pax-connectd (the standard bundle symlink).
// Streaming with a fixed 256 KiB buffer avoids a 48 MiB startup heap spike and cuts disk I/O in half.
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
	exeDigest := hex.EncodeToString(h.Sum(nil))

	plistPath := filepath.Join(filepath.Dir(filepath.Dir(executable)), "Library", "LaunchDaemons", "dev.moore.pax-connect.daemon.plist")
	plistData, err := os.ReadFile(plistPath)
	if err != nil {
		return binaryIdentity{}, err
	}
	_, _ = h.Write(plistData)
	fp := hex.EncodeToString(h.Sum(nil))

	corePath := filepath.Join(filepath.Dir(executable), "pax-core")
	exeInfo, exeStatErr := os.Stat(executable)
	coreInfo, coreStatErr := os.Stat(corePath)
	if exeStatErr == nil && coreStatErr == nil && os.SameFile(exeInfo, coreInfo) {
		return binaryIdentity{fingerprint: fp, coreHash: exeDigest}, nil
	}
	coreHash, err := streamFileSHA256(corePath, buf)
	if err != nil {
		return binaryIdentity{}, err
	}
	return binaryIdentity{fingerprint: fp, coreHash: coreHash}, nil
}

func streamFileSHA256(path string, buf []byte) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer func() { _ = f.Close() }()
	h := sha256.New()
	if _, err = io.CopyBuffer(h, f, buf); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
