#!/usr/bin/env python3
"""Copy root licenses/NOTICE for all linked MCP dependencies into the signed App."""
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
output = Path(sys.argv[1]).resolve()


def cache_key():
    h = hashlib.sha256()
    for rel in ('scripts/mcp-notices.py', 'daemon/go.mod', 'daemon/go.sum'):
        p = root / rel
        if p.is_file():
            h.update(p.read_bytes())
    return h.hexdigest()[:16]


def copy_tree_fast(src: Path, dst: Path):
    if dst.exists():
        shutil.rmtree(dst)
    # Use APFS clone when possible for near-zero I/O.
    if subprocess.run(['cp', '-cR', str(src), str(dst)],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        shutil.copytree(src, dst)


cache_dir = root / '.tools' / 'mcp-notices-cache' / cache_key()
if (cache_dir / 'inventory.json').is_file():
    copy_tree_fast(cache_dir, output)
    sys.exit(0)

modules = subprocess.check_output(
    ['../scripts/go.sh', 'list', '-deps', '-f', '{{if .Module}}{{.Module.Path}}|{{.Module.Version}}|{{.Module.Dir}}{{end}}',
     './cmd/pax-mcp', './cmd/pax-mcp-launcher'], cwd=root / 'daemon', text=True)

tmp_cache = cache_dir.with_suffix('.tmp')
if tmp_cache.exists():
    shutil.rmtree(tmp_cache)
tmp_cache.mkdir(parents=True)

inventory = []
for line in sorted(set(modules.splitlines())):
    if not line:
        continue
    name, version, directory = line.split('|')
    if name == 'pax-connect/daemon':
        continue
    folder = Path(directory)
    notices = sorted(p for p in folder.iterdir() if p.is_file()
                     and p.name.upper().startswith(('LICENSE', 'LICENCE', 'COPYING', 'NOTICE')))
    if not notices:
        raise SystemExit(f'missing dependency root notice: {name}')
    destination = tmp_cache / name.replace('/', '_')
    destination.mkdir()
    for notice in notices:
        shutil.copyfile(notice, destination / notice.name)
    inventory.append({'module': name, 'version': version, 'notices': [p.name for p in notices]})
(tmp_cache / 'inventory.json').write_text(json.dumps(inventory, indent=2) + '\n')

if cache_dir.exists():
    shutil.rmtree(cache_dir)
tmp_cache.replace(cache_dir)
copy_tree_fast(cache_dir, output)
