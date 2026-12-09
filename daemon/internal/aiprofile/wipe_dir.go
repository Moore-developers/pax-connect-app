package aiprofile

import (
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"time"
)

// backupAndWipeDirectory optionally archives the full local CLI directory (~/.claude + ~/.claude.json,
// or ~/.codex) into <paxDir>/cli-backups/<cli>-<timestamp>/ before deleting it and clearing credentials.
// If backup fails, nothing is deleted.
func (m *Manager) backupAndWipeDirectory(cli CLI, backup bool, plannedBackupPath string) (string, error) {
	if cli != Claude && cli != Codex {
		return "", Unsupported
	}
	targetDir := m.targetDir(cli)
	claudeJSON := ""
	if cli == Claude {
		claudeJSON = filepath.Join(m.home, ".claude.json")
		if m.directories[Claude] != "" {
			claudeJSON = filepath.Join(targetDir, ".claude.json")
		}
	}

	// Refuse wiping symlinked target directories.
	if info, err := os.Lstat(targetDir); err == nil {
		if info.Mode()&os.ModeSymlink != 0 {
			return "", Unsafe
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", Unsafe
	}

	var backupPath string
	if backup {
		backupRoot := filepath.Join(m.home, ".pax")
		if err := os.MkdirAll(backupRoot, 0o700); err != nil {
			return "", StoreInvalid
		}
		if plannedBackupPath != "" && filepath.Dir(plannedBackupPath) == backupRoot {
			backupPath = plannedBackupPath
		} else {
			stamp := time.Now().Format("20060102-150405")
			backupPath = filepath.Join(backupRoot, string(cli)+"-"+stamp)
		}
		if _, err := os.Stat(backupPath); err == nil {
			backupPath += "-" + newID()[:6]
		}
		if err := os.MkdirAll(backupPath, 0o700); err != nil {
			return "", StoreInvalid
		}
		if _, err := os.Lstat(targetDir); err == nil {
			dstDir := filepath.Join(backupPath, filepath.Base(targetDir))
			if err := copyDirectorySafe(targetDir, dstDir); err != nil {
				_ = os.RemoveAll(backupPath)
				return "", StoreInvalid
			}
		}
		if claudeJSON != "" {
			if info, err := os.Lstat(claudeJSON); err == nil && info.Mode().IsRegular() {
				if err := copyFileSafe(claudeJSON, filepath.Join(backupPath, ".claude.json")); err != nil {
					_ = os.RemoveAll(backupPath)
					return "", StoreInvalid
				}
			}
		}
	}

	// Clear Claude Keychain credentials first so no stale OAuth survives directory removal.
	if cli == Claude {
		if err := m.clearClaudeLocalCredentials(); err != nil {
			return backupPath, err
		}
		if claudeJSON != "" {
			if err := os.Remove(claudeJSON); err != nil && !errors.Is(err, os.ErrNotExist) {
				return backupPath, Unsafe
			}
		}
	}
	if err := os.RemoveAll(targetDir); err != nil && !errors.Is(err, os.ErrNotExist) {
		return backupPath, Unsafe
	}
	return backupPath, nil
}

func copyDirectorySafe(src, dst string) error {
	return filepath.WalkDir(src, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		info, err := os.Lstat(path)
		if err != nil {
			return err
		}
		// Skip symlinks, sockets, FIFOs, and device nodes during backup.
		if info.Mode()&os.ModeSymlink != 0 {
			return nil
		}
		if info.IsDir() {
			return os.MkdirAll(target, 0o700)
		}
		if !info.Mode().IsRegular() {
			return nil
		}
		return copyFileSafe(path, target)
	})
}

func copyFileSafe(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer func() { _ = in.Close() }()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	_, copyErr := io.Copy(out, in)
	closeErr := out.Close()
	if copyErr != nil {
		return copyErr
	}
	return closeErr
}
