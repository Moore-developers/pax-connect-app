#!/usr/bin/env python3
"""Generate and sign/verify Pax Connect auto-update feed (stable.json) with Ed25519.

Usage:
  scripts/sign-update-feed.py keygen --out ~/.pax/update-ed25519.pem
  scripts/sign-update-feed.py generate --manifest <manifest.json> --dmg <file.dmg> \
      --download-url <url> --release-url <url> --out <stable.json> [--notes <md>] [--key <pem>]
  scripts/sign-update-feed.py verify --feed <stable.json> --pubkey <base64>
"""
import argparse
import base64
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def canonical_payload(version: str, build: str, sha256: str, size: int) -> bytes:
    return f'pax-update-v1\n{version}\n{build}\n{sha256.lower()}\n{size}\n'.encode('utf-8')


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def extract_raw_ed25519_pubkey(pem_path: Path) -> str:
    der = subprocess.check_output(['openssl', 'pkey', '-in', str(pem_path), '-pubout', '-outform', 'DER'])
    # SubjectPublicKeyInfo for Ed25519 is 44 bytes: 12-byte ASN.1 header + 32-byte raw key.
    if len(der) < 32:
        raise SystemExit('unexpected Ed25519 public key DER length')
    return base64.b64encode(der[-32:]).decode('ascii')


def sign_bytes(payload: bytes, key_path: Path) -> str:
    with tempfile.NamedTemporaryFile(delete=False) as tf_in, tempfile.NamedTemporaryFile(delete=False) as tf_sig:
        in_path, sig_path = Path(tf_in.name), Path(tf_sig.name)
    try:
        in_path.write_bytes(payload)
        subprocess.run(
            ['openssl', 'pkeyutl', '-sign', '-inkey', str(key_path), '-rawin', '-in', str(in_path), '-out', str(sig_path)],
            check=True,
        )
        return base64.b64encode(sig_path.read_bytes()).decode('ascii')
    finally:
        in_path.unlink(missing_ok=True)
        sig_path.unlink(missing_ok=True)


def verify_bytes(payload: bytes, sig_b64: str, pubkey_b64: str) -> bool:
    raw_pub = base64.b64decode(pubkey_b64)
    if len(raw_pub) != 32:
        return False
    # ASN.1 SPKI header for Ed25519 (OID 1.3.101.112)
    spki_der = bytes.fromhex('302a300506032b6570032100') + raw_pub
    with (
        tempfile.NamedTemporaryFile(delete=False) as tf_in,
        tempfile.NamedTemporaryFile(delete=False) as tf_sig,
        tempfile.NamedTemporaryFile(delete=False) as tf_pub,
    ):
        in_path, sig_path, pub_path = Path(tf_in.name), Path(tf_sig.name), Path(tf_pub.name)
    try:
        in_path.write_bytes(payload)
        sig_path.write_bytes(base64.b64decode(sig_b64))
        pub_path.write_bytes(spki_der)
        res = subprocess.run(
            [
                'openssl', 'pkeyutl', '-verify', '-pubin', '-keyform', 'DER',
                '-inkey', str(pub_path), '-rawin', '-in', str(in_path), '-sigfile', str(sig_path),
            ],
            capture_output=True,
        )
        return res.returncode == 0
    finally:
        in_path.unlink(missing_ok=True)
        sig_path.unlink(missing_ok=True)
        pub_path.unlink(missing_ok=True)


def cmd_keygen(args: argparse.Namespace) -> int:
    out = Path(args.out).expanduser()
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists() and not args.force:
        raise SystemExit(f'key already exists: {out} (pass --force to overwrite)')
    subprocess.run(['openssl', 'genpkey', '-algorithm', 'ED25519', '-out', str(out)], check=True)
    os.chmod(out, 0o600)
    pub = extract_raw_ed25519_pubkey(out)
    print(f'Private key saved (0600): {out}')
    print(f'Public key (base64, embed in Info.plist PaxUpdatePublicKey): {pub}')
    return 0


def cmd_generate(args: argparse.Namespace) -> int:
    manifest = json.loads(Path(args.manifest).read_text(encoding='utf-8'))
    dmg = Path(args.dmg).resolve()
    if not dmg.is_file():
        raise SystemExit(f'missing dmg: {dmg}')
    version = str(manifest['version'])
    build = str(manifest['build'])
    min_macos = str(manifest.get('minimumSystemVersion') or '15.0')
    singbox_ver = str(manifest.get('kernelVersion') or '')
    size = dmg.stat().st_size
    sha256 = file_sha256(dmg)

    notes_text = ''
    if args.notes and Path(args.notes).is_file():
        notes_text = Path(args.notes).read_text(encoding='utf-8').strip()[:4000]

    key_env = args.key or os.environ.get('PAX_UPDATE_SIGNING_KEY', '')
    sig = ''
    if key_env:
        key_path = Path(key_env).expanduser()
        if not key_path.is_file():
            raise SystemExit(f'signing key not found: {key_path}')
        sig = sign_bytes(canonical_payload(version, build, sha256, size), key_path)
    else:
        print('[update-feed] 提示：未提供 PAX_UPDATE_SIGNING_KEY，已生成未签名 stable.json（正式发布前请签名）。', file=sys.stderr)

    feed = {
        'schemaVersion': 1,
        'version': version,
        'build': build,
        'minMacOS': min_macos,
        'singboxVersion': singbox_ver,
        'downloadURL': args.download_url,
        'releaseNotesURL': args.release_url,
        'releaseNotes': notes_text,
        'sha256': sha256,
        'size': size,
        'publishedAt': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
        'ed25519Signature': sig,
    }
    engine_fp = manifest.get('engineFingerprint')
    if isinstance(engine_fp, str) and engine_fp.strip():
        feed['engineFingerprint'] = engine_fp.strip()
    engine_proto = manifest.get('engineProtocol')
    if isinstance(engine_proto, int) and not isinstance(engine_proto, bool) and engine_proto > 0:
        feed['engineProtocol'] = engine_proto
    if args.ledger and Path(args.ledger).is_file():
        ledger = json.loads(Path(args.ledger).read_text(encoding='utf-8'))
        releases = ledger.get('releases') or []
        if releases:
            current = next((r for r in releases if r.get('version') == version), releases[0])
            zh = current.get('zh') or {}
            en = current.get('en') or {}
            if zh.get('headline'):
                feed['headline'] = zh['headline']
            if en.get('headline'):
                feed['headlineEn'] = en['headline']
            if zh.get('highlights'):
                feed['highlights'] = zh['highlights']
            if en.get('highlights'):
                feed['highlightsEn'] = en['highlights']
            feed['history'] = releases[:10]
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(feed, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(f'[update-feed] wrote {out} (version={version}, build={build}, signed={bool(sig)})')
    return 0


def cmd_verify(args: argparse.Namespace) -> int:
    feed = json.loads(Path(args.feed).read_text(encoding='utf-8'))
    payload = canonical_payload(feed['version'], str(feed['build']), feed['sha256'], int(feed['size']))
    sig = str(feed.get('ed25519Signature') or '')
    if not sig:
        print('FAIL: missing ed25519Signature', file=sys.stderr)
        return 1
    if not verify_bytes(payload, sig, args.pubkey):
        print('FAIL: invalid Ed25519 signature', file=sys.stderr)
        return 1
    print(f'OK: verified {feed["version"]} ({feed["build"]})')
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description='Pax Connect Ed25519 update feed helper')
    sub = parser.add_subparsers(dest='cmd', required=True)

    p_key = sub.add_parser('keygen', help='Generate Ed25519 signing keypair')
    p_key.add_argument('--out', required=True)
    p_key.add_argument('--force', action='store_true')

    p_gen = sub.add_parser('generate', help='Generate stable.json from release artifacts')
    p_gen.add_argument('--manifest', required=True)
    p_gen.add_argument('--dmg', required=True)
    p_gen.add_argument('--download-url', required=True)
    p_gen.add_argument('--release-url', required=True)
    p_gen.add_argument('--notes', default='')
    p_gen.add_argument('--ledger', default='')
    p_gen.add_argument('--key', default='')
    p_gen.add_argument('--out', required=True)

    p_ver = sub.add_parser('verify', help='Verify stable.json Ed25519 signature')
    p_ver.add_argument('--feed', required=True)
    p_ver.add_argument('--pubkey', required=True)

    args = parser.parse_args()
    if args.cmd == 'keygen':
        return cmd_keygen(args)
    if args.cmd == 'generate':
        return cmd_generate(args)
    return cmd_verify(args)


if __name__ == '__main__':
    sys.exit(main())
