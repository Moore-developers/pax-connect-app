package mcpinstall

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"pax-connect/daemon/internal/ipc"
)

// Bundle is a verified, complete App build. Paths are canonical absolute paths.
type Bundle struct {
	Path        string `json:"bundle_path"`
	CodeHash    string `json:"code_hash"`
	Fingerprint string `json:"daemon_fingerprint"`
	Build       string `json:"build"`
}

// Verify checks the sealed bundle and hashes of the signed paired executables.
// Ad-hoc development signatures are supported without inventing a TeamID.
func Verify(ctx context.Context, path string) (Bundle, error) {
	if !filepath.IsAbs(path) {
		return Bundle{}, errors.New("app_unavailable")
	}
	path, err := filepath.EvalSymlinks(path)
	if err != nil {
		return Bundle{}, errors.New("app_unavailable")
	}
	if err = exec.CommandContext(ctx, "/usr/bin/codesign", "--verify", "--deep", "--strict", path).Run(); err != nil {
		return Bundle{}, errors.New("app_unavailable")
	}
	contents := filepath.Join(path, "Contents")
	plistMap := readInfoPlist(filepath.Join(contents, "Info.plist"))
	if plistMap["CFBundleIdentifier"] != "dev.moore.PaxConnect" {
		return Bundle{}, errors.New("app_mismatch")
	}
	details, err := exec.CommandContext(ctx, "/usr/bin/codesign", "-d", "--verbose=4", path).CombinedOutput()
	if err != nil {
		return Bundle{}, errors.New("app_unavailable")
	}
	codeHash := ""
	for _, line := range strings.Split(string(details), "\n") {
		if strings.HasPrefix(line, "CDHash=") {
			codeHash = strings.TrimPrefix(line, "CDHash=")
		}
	}
	if codeHash == "" {
		return Bundle{}, errors.New("app_mismatch")
	}
	hash := sha256.New()
	if err = hashFileInto(hash, filepath.Join(contents, "MacOS/pax-engine")); err != nil {
		return Bundle{}, errors.New("app_unavailable")
	}
	if err = hashFileInto(hash, filepath.Join(contents, "Library/LaunchDaemons/dev.moore.pax-connect.daemon.plist")); err != nil {
		return Bundle{}, errors.New("app_unavailable")
	}
	fingerprint := hex.EncodeToString(hash.Sum(nil))
	expected, err := os.ReadFile(filepath.Join(contents, "Resources/daemon-fingerprint.txt"))
	if err != nil || strings.TrimSpace(string(expected)) != fingerprint {
		return Bundle{}, errors.New("app_mismatch")
	}
	manifest, err := os.ReadFile(filepath.Join(contents, "Resources/mcp-fingerprints.json"))
	var hashes map[string]string
	if err != nil || json.Unmarshal(manifest, &hashes) != nil {
		return Bundle{}, errors.New("app_mismatch")
	}
	hashedByRealPath := map[string]string{}
	for _, name := range []string{"pax-mcp", "pax-mcp-launcher", "pax-ai-helper"} {
		binPath := filepath.Join(contents, "MacOS", name)
		realPath, rErr := filepath.EvalSymlinks(binPath)
		if rErr != nil {
			return Bundle{}, errors.New("app_mismatch")
		}
		actual, ok := hashedByRealPath[realPath]
		if !ok {
			var e error
			actual, e = fileHash(realPath)
			if e != nil {
				return Bundle{}, errors.New("app_mismatch")
			}
			hashedByRealPath[realPath] = actual
		}
		if hashes[name] != actual {
			return Bundle{}, errors.New("app_mismatch")
		}
	}
	return Bundle{Path: path, CodeHash: codeHash, Fingerprint: fingerprint, Build: plistMap["CFBundleVersion"]}, nil
}

// readInfoPlist parses standard Apple XML Info.plist in-process without spawning PlistBuddy.
func readInfoPlist(path string) map[string]string {
	out := map[string]string{}
	data, err := os.ReadFile(path)
	if err != nil {
		return out
	}
	dec := xml.NewDecoder(bytes.NewReader(data))
	var currentKey string
	inDict := 0
	for {
		tok, err := dec.Token()
		if err != nil {
			break
		}
		switch t := tok.(type) {
		case xml.StartElement:
			switch t.Name.Local {
			case "dict":
				inDict++
			case "key":
				if inDict == 1 {
					var k string
					if dec.DecodeElement(&k, &t) == nil {
						currentKey = k
					}
				}
			case "string":
				if inDict == 1 && currentKey != "" {
					var v string
					if dec.DecodeElement(&v, &t) == nil {
						out[currentKey] = strings.TrimSpace(v)
					}
					currentKey = ""
				}
			default:
				if inDict == 1 && currentKey != "" {
					currentKey = ""
				}
			}
		case xml.EndElement:
			if t.Name.Local == "dict" && inDict > 0 {
				inDict--
			}
		}
	}
	return out
}

func hashFileInto(w io.Writer, path string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer func() { _ = f.Close() }()
	_, err = io.Copy(w, f)
	return err
}

func fileHash(path string) (string, error) {
	h := sha256.New()
	if err := hashFileInto(h, path); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// EngineSockets returns candidate pax-engine UDS paths in priority order matching
// Swift EngineDaemonInstaller: system root LaunchDaemon socket (when using default
// data dir), isolated root engine.sock, and unprivileged cold-start engine-unpriv.sock.
func (b Bundle) EngineSockets(_ context.Context) ([]string, error) {
	dir, err := userDataDirectory()
	if err != nil {
		return nil, errors.New("app_unavailable")
	}
	var candidates []string
	if os.Getenv("PAX_DATA_DIR") == "" {
		candidates = append(candidates, ipc.DefaultEngineSocket)
	}
	for _, name := range []string{"engine.sock", "engine-unpriv.sock"} {
		p := filepath.Join(dir, "run", name)
		if filepath.IsAbs(p) && len(p) < 104 {
			candidates = append(candidates, p)
		}
	}
	if len(candidates) == 0 {
		return nil, errors.New("app_unavailable")
	}
	return candidates, nil
}

func userDataDirectory() (string, error) {
	if custom := os.Getenv("PAX_DATA_DIR"); custom != "" {
		if !filepath.IsAbs(custom) {
			return "", errors.New("invalid_user_home")
		}
		return filepath.Clean(custom), nil
	}
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return "", errors.New("invalid_user_home")
	}
	return filepath.Join(home, "Library", "Application Support", "Pax Connect"), nil
}
