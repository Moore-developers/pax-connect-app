#!/usr/bin/env python3
"""Per-step release timing, resource usage, artifact size delta, and waterfall reporting.

Uses only the Python standard library (zero external dependencies).
"""
from __future__ import annotations

from contextlib import contextmanager
import json
from pathlib import Path
import resource
import threading
import time
from typing import Any, Iterator


def _rusage_snapshot() -> tuple[float, float, float]:
    """Return (child_user_ms, child_sys_ms, child_peak_rss_mb)."""
    ru = resource.getrusage(resource.RUSAGE_CHILDREN)
    return (
        ru.ru_utime * 1000.0,
        ru.ru_stime * 1000.0,
        ru.ru_maxrss / (1024.0 * 1024.0),  # macOS ru_maxrss is in bytes
    )


class StepRecorder:
    """Thread-safe recorder for atomic release pipeline steps."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._started = time.monotonic()
        self._steps: list[dict[str, Any]] = []

    @contextmanager
    def step(
        self,
        name: str,
        stage: str,
        *,
        cache_hit: bool | None = None,
        artifact_bytes: int | None = None,
        note: str = '',
    ) -> Iterator[dict[str, Any]]:
        t0 = time.monotonic()
        u0, s0, _ = _rusage_snapshot()
        meta: dict[str, Any] = {}
        status = 'ok'
        try:
            yield meta
        except BaseException:
            status = 'failed'
            raise
        finally:
            wall_ms = (time.monotonic() - t0) * 1000.0
            u1, s1, rss_mb = _rusage_snapshot()
            entry: dict[str, Any] = {
                'step': name,
                'stage': stage,
                'status': meta.get('status', status),
                'wallMs': round(wall_ms, 1),
                'cpuUserMs': round(max(0.0, u1 - u0), 1),
                'cpuSysMs': round(max(0.0, s1 - s0), 1),
                'peakRssMb': round(rss_mb, 1),
            }
            eff_cache = meta.get('cacheHit', cache_hit)
            if eff_cache is not None:
                entry['cacheHit'] = bool(eff_cache)
            eff_bytes = meta.get('bytes', artifact_bytes)
            if eff_bytes is not None:
                entry['bytes'] = int(eff_bytes)
            eff_note = meta.get('note', note)
            if eff_note:
                entry['note'] = str(eff_note)
            with self._lock:
                self._steps.append(entry)

    def add_external_step(
        self,
        name: str,
        stage: str,
        *,
        wall_ms: float,
        cache_hit: bool | None = None,
        artifact_bytes: int | None = None,
        status: str = 'ok',
        note: str = '',
    ) -> None:
        entry: dict[str, Any] = {
            'step': name,
            'stage': stage,
            'status': status,
            'wallMs': round(max(0.0, wall_ms), 1),
        }
        if cache_hit is not None:
            entry['cacheHit'] = bool(cache_hit)
        if artifact_bytes is not None:
            entry['bytes'] = int(artifact_bytes)
        if note:
            entry['note'] = note
        with self._lock:
            self._steps.append(entry)

    def steps(self) -> list[dict[str, Any]]:
        with self._lock:
            return list(self._steps)

    def elapsed_ms(self) -> float:
        return (time.monotonic() - self._started) * 1000.0


def parse_build_daemon_metrics(output: str) -> list[dict[str, Any]]:
    """Parse `build-metric: name=... wall_ms=... cache=... bytes=...` lines from build-daemon.sh."""
    items: list[dict[str, Any]] = []
    for raw in output.splitlines():
        line = raw.strip()
        if not line.startswith('build-metric:'):
            continue
        fields: dict[str, str] = {}
        for token in line[len('build-metric:'):].split():
            if '=' in token:
                k, v = token.split('=', 1)
                fields[k] = v
        if 'name' not in fields or 'wall_ms' not in fields:
            continue
        item: dict[str, Any] = {
            'name': fields['name'],
            'wallMs': float(fields['wall_ms']),
            'cacheHit': fields.get('cache') == 'hit',
        }
        if 'bytes' in fields and fields['bytes'].isdigit():
            item['bytes'] = int(fields['bytes'])
        items.append(item)
    return items


def load_previous_metrics(releases_dir: Path, exclude_version: str = '') -> dict[str, Any] | None:
    """Find the most recent prior release metrics (falling back to manifest/dmg size)."""
    if not releases_dir.is_dir():
        return None
    candidates = sorted(
        (p for p in releases_dir.iterdir() if p.is_dir() and p.name.startswith('PaxConnect-')),
        key=lambda p: p.stat().st_mtime,
        reverse=True,
    )
    for folder in candidates:
        if exclude_version and f'PaxConnect-{exclude_version}-' in folder.name:
            continue
        metrics_file = folder / 'release-metrics.json'
        if metrics_file.is_file():
            try:
                data = json.loads(metrics_file.read_text(encoding='utf-8'))
                if isinstance(data, dict) and data.get('artifacts'):
                    return data
            except (OSError, json.JSONDecodeError):
                pass
        dmgs = list(folder.glob('*.dmg'))
        if dmgs:
            return {
                'version': folder.name,
                'artifacts': {'dmg': dmgs[0].stat().st_size},
            }
    return None


def compute_artifact_deltas(
    current: dict[str, int],
    previous: dict[str, int] | None,
) -> dict[str, dict[str, Any]]:
    """Compute byte and percentage deltas for each artifact relative to previous release."""
    deltas: dict[str, dict[str, Any]] = {}
    prev_map = previous or {}
    for name, cur_bytes in current.items():
        entry: dict[str, Any] = {'bytes': int(cur_bytes)}
        prev_bytes = prev_map.get(name)
        if isinstance(prev_bytes, int) and prev_bytes > 0:
            diff = int(cur_bytes) - prev_bytes
            entry['prevBytes'] = prev_bytes
            entry['deltaBytes'] = diff
            entry['deltaPct'] = round(diff / prev_bytes * 100.0, 2)
        deltas[name] = entry
    return deltas


def build_metrics_report(
    *,
    version: str,
    build: int,
    recorder: StepRecorder,
    artifacts: dict[str, int],
    previous: dict[str, Any] | None = None,
    stage_timings_s: dict[str, float] | None = None,
    cleanup_summary: str = '',
) -> dict[str, Any]:
    steps = recorder.steps()
    critical_ms = round(recorder.elapsed_ms(), 1)
    # Exclude external sub-step breakdowns that already live inside build.daemon
    serial_ms = round(sum(s['wallMs'] for s in steps if not s['step'].startswith('build.go.')), 1)
    prev_artifacts = previous.get('artifacts') if isinstance(previous, dict) else None
    return {
        'schemaVersion': 1,
        'version': version,
        'build': build,
        'previousVersion': previous.get('version') if isinstance(previous, dict) else None,
        'criticalPathMs': critical_ms,
        'serialSumMs': serial_ms,
        'parallelSavingsMs': round(max(0.0, serial_ms - critical_ms), 1),
        'stageSeconds': {k: round(v, 2) for k, v in (stage_timings_s or {}).items()},
        'steps': steps,
        'artifacts': artifacts,
        'artifactDeltas': compute_artifact_deltas(artifacts, prev_artifacts),
        'cleanup': cleanup_summary,
    }


def _fmt_bytes(n: int) -> str:
    if n >= 1024 * 1024:
        return f'{n / (1024 * 1024):.2f} MB'
    if n >= 1024:
        return f'{n / 1024:.1f} KB'
    return f'{n} B'


def format_metrics_table(report: dict[str, Any]) -> str:
    """Render a compact human-readable waterfall summary for terminal output."""
    crit = max(1.0, float(report.get('criticalPathMs') or 1.0))
    lines = [
        f'=== Release Metrics v{report["version"]} (build {report["build"]}) ===',
        f'Total wall: {crit / 1000:.2f}s | Serial sum: {report["serialSumMs"] / 1000:.2f}s | '
        f'Parallel saved: {report["parallelSavingsMs"] / 1000:.2f}s',
        '',
        f'{"STAGE":<10} {"STEP":<30} {"WALL(s)":>8} {"SHARE":>7} {"CACHE":>6} {"SIZE":>10}',
        '-' * 76,
    ]
    for s in sorted(report.get('steps') or [], key=lambda x: x.get('wallMs', 0.0), reverse=True):
        wall_ms = float(s.get('wallMs') or 0.0)
        share = f'{wall_ms / crit * 100:.1f}%'
        cache = 'hit' if s.get('cacheHit') is True else ('miss' if s.get('cacheHit') is False else '-')
        size = _fmt_bytes(int(s['bytes'])) if 'bytes' in s else '-'
        lines.append(
            f'{s["stage"]:<10} {s["step"]:<30} {wall_ms / 1000:>8.2f} {share:>7} {cache:>6} {size:>10}'
        )
    deltas = report.get('artifactDeltas') or {}
    if deltas:
        prev_label = report.get('previousVersion') or 'none'
        lines.extend(['', f'Artifacts (vs {prev_label}):'])
        for name, d in deltas.items():
            base = f'  {name:<18} {_fmt_bytes(d["bytes"]):>10}'
            if 'deltaBytes' in d:
                sign = '+' if d['deltaBytes'] >= 0 else ''
                base += f'  ({sign}{d["deltaBytes"] / (1024 * 1024):.2f} MB / {sign}{d["deltaPct"]:.2f}%)'
            lines.append(base)
    return '\n'.join(lines)


def run_daemon_with_metrics(
    recorder: StepRecorder,
    run_fn: Any,
    version: str,
    *,
    stage: str = 'stage1',
) -> None:
    """Run build-daemon.sh and record aggregate + per-binary Go build metrics."""
    import sys

    with recorder.step('build.daemon', stage) as meta:
        out = run_fn(['./scripts/build-daemon.sh'], env={'VERSION': version}, capture=True)
        print(out, file=sys.stderr)
        parsed = parse_build_daemon_metrics(out)
        for item in parsed:
            recorder.add_external_step(
                f'build.go.{item["name"]}', stage,
                wall_ms=item['wallMs'],
                cache_hit=item['cacheHit'],
                artifact_bytes=item.get('bytes'),
            )
        if parsed and all(item['cacheHit'] for item in parsed):
            meta['cacheHit'] = True


def finalize_release_metrics(
    *,
    version: str,
    build: int,
    out_dir: Path,
    dmg_bytes: int,
    manifest_data: dict[str, Any],
    recorder: StepRecorder,
    previous: dict[str, Any] | None,
    timings: dict[str, float],
    cleanup_summary: str,
) -> tuple[Path, dict[str, Any]]:
    """Persist release-metrics.json, print waterfall table to stderr, and return (path, report)."""
    import sys

    artifacts = dict(manifest_data.get('artifactSizesBytes') or {})
    artifacts['dmg'] = dmg_bytes
    report = build_metrics_report(
        version=version,
        build=build,
        recorder=recorder,
        artifacts=artifacts,
        previous=previous,
        stage_timings_s=timings,
        cleanup_summary=cleanup_summary.strip(),
    )
    metrics_path = out_dir / 'release-metrics.json'
    metrics_path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(format_metrics_table(report), file=sys.stderr)
    return metrics_path, report
