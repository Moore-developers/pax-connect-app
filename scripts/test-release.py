#!/usr/bin/env python3
"""Unit tests for scripts/release.py pure logic and fail-closed invariants."""
from __future__ import annotations

import hashlib
import http.server
import importlib.util
import io
from pathlib import Path
import tarfile
import threading
import unittest

SCRIPT = Path(__file__).resolve().parent / 'release_lib.py'
SPEC = importlib.util.spec_from_file_location('pax_release', SCRIPT)
assert SPEC and SPEC.loader
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


def make_tar(entries: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w') as tf:
        for name, data in entries.items():
            info = tarfile.TarInfo(name=name)
            info.size = len(data)
            tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


class ReleaseTests(unittest.TestCase):
    def test_tar_tree_hash_matches_identical_content_independent_of_order(self):
        t1 = make_tar({'a.txt': b'hello', 'dir/b.txt': b'world'})
        t2 = make_tar({'./dir/b.txt': b'world', './a.txt': b'hello'})
        m1 = mod.tar_tree_manifest(t1)
        m2 = mod.tar_tree_manifest(t2)
        self.assertEqual(m1, m2)
        self.assertEqual(mod.combined_tree_hash(m1), mod.combined_tree_hash(m2))

    def test_tar_tree_hash_detects_single_byte_drift(self):
        t1 = make_tar({'a.txt': b'hello'})
        t2 = make_tar({'a.txt': b'hell0'})
        self.assertNotEqual(
            mod.combined_tree_hash(mod.tar_tree_manifest(t1)),
            mod.combined_tree_hash(mod.tar_tree_manifest(t2)),
        )

    def test_render_release_ts_preserves_structure_and_formats_bytes(self):
        sample = (
            "export const publishedRelease = {\n"
            "  version: '1.6.2',\n"
            "  build: 1651,\n"
            "  bytes: 21_891_011,\n"
            "  sha256: 'bab3ba1af860a2bb6a7eb3b4ab8a434cb6586db842d3ee1c9b8db764b4707199',\n"
            "  repository: 'https://github.com/Moore-developers/pax-connect-app',\n"
            "  channel: 'Beta',\n"
            "} as const;\n"
        )
        new_sha = 'a' * 64
        out = mod.render_release_ts(sample, version='1.6.3', build=1652, size_bytes=22_100_005, sha256=new_sha)
        self.assertIn("version: '1.6.3',", out)
        self.assertIn('build: 1652,', out)
        self.assertIn('bytes: 22_100_005,', out)
        self.assertIn(f"sha256: '{new_sha}',", out)
        self.assertIn("channel: 'Beta',", out)

    def test_render_homebrew_cask_only_updates_version_and_sha256(self):
        sample = (
            'cask "pax-connect" do\n'
            '  version "1.6.2"\n'
            '  sha256 "bab3ba1af860a2bb6a7eb3b4ab8a434cb6586db842d3ee1c9b8db764b4707199"\n'
            '  depends_on arch: :arm64\n'
            'end\n'
        )
        new_sha = 'b' * 64
        out = mod.render_homebrew_cask(sample, version='1.6.3', sha256=new_sha)
        self.assertIn('version "1.6.3"', out)
        self.assertIn(f'sha256 "{new_sha}"', out)
        self.assertIn('depends_on arch: :arm64', out)

    def test_compute_next_version_semver_rules(self):
        patch = mod.compute_next_version('1.6.2', [
            ('aaa1111', 'fix(update): clean staged cache', ''),
            ('bbb2222', 'perf(ui): avoid redundant layout', ''),
        ])
        self.assertEqual((patch['nextVersion'], patch['bump'], patch['requiresConfirmation']), ('1.6.3', 'patch', False))

        minor = mod.compute_next_version('1.6.2', [
            ('aaa1111', 'fix(ui): scroll fix', ''),
            ('bbb2222', 'feat(macos): add 120fps import sheet', ''),
        ])
        self.assertEqual((minor['nextVersion'], minor['bump'], minor['requiresConfirmation']), ('1.7.0', 'minor', False))

        major_bang = mod.compute_next_version('1.6.2', [
            ('ccc3333', 'feat(api)!: drop legacy v0 RPC', ''),
        ])
        self.assertEqual((major_bang['nextVersion'], major_bang['bump'], major_bang['requiresConfirmation']),
                         ('2.0.0', 'major', True))

        major_body = mod.compute_next_version('1.6.2', [
            ('ddd4444', 'refactor(store): new schema', 'BREAKING CHANGE: old db cannot downgrade'),
        ])
        self.assertEqual((major_body['nextVersion'], major_body['bump'], major_body['requiresConfirmation']),
                         ('2.0.0', 'major', True))

    def test_bilingual_github_notes_and_web_history_render(self):
        releases = mod.load_release_ledger()
        self.assertGreaterEqual(len(releases), 2)
        md = mod.render_bilingual_github_notes(releases[0], public_repo='Moore-developers/pax-connect-app')
        self.assertIn("## What's New in Pax Connect v", md)
        self.assertIn('## 本次更新（简体中文）', md)
        self.assertIn(releases[0]['zh']['headline'], md)
        self.assertIn(releases[0]['en']['headline'], md)
        ts = mod.render_web_release_history_ts(releases)
        self.assertIn('export const releaseHistory', ts)
        self.assertIn(releases[0]['version'], ts)

    def test_stream_verify_url_passes_on_exact_match_and_fails_on_corruption(self):
        payload = b'pax-connect-dmg-payload-' * 1024
        digest = hashlib.sha256(payload).hexdigest()

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header('Content-Length', str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, fmt, *args):
                pass

        server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            url = f'http://127.0.0.1:{server.server_port}/test.dmg'
            size, got_sha = mod.stream_verify_url(url, len(payload), digest, retries=1)
            self.assertEqual((size, got_sha), (len(payload), digest))
            with self.assertRaises(mod.ReleaseError):
                mod.stream_verify_url(url, len(payload), '0' * 64, retries=1)
        finally:
            server.shutdown()
            server.server_close()


METRICS_SCRIPT = Path(__file__).resolve().parent / 'release_metrics.py'
METRICS_SPEC = importlib.util.spec_from_file_location('pax_release_metrics', METRICS_SCRIPT)
assert METRICS_SPEC and METRICS_SPEC.loader
metrics_mod = importlib.util.module_from_spec(METRICS_SPEC)
METRICS_SPEC.loader.exec_module(metrics_mod)


class ReleaseMetricsTests(unittest.TestCase):
    def test_step_recorder_and_report_table(self):
        rec = metrics_mod.StepRecorder()
        with rec.step('build.daemon', 'stage1') as meta:
            meta['cacheHit'] = False
        rec.add_external_step(
            'build.go.pax-ai-helper', 'stage1',
            wall_ms=420.5, cache_hit=False, artifact_bytes=10 * 1024 * 1024,
        )
        parsed = metrics_mod.parse_build_daemon_metrics(
            'noise\nbuild-metric: name=pax-engine wall_ms=1250 cache=miss bytes=50331648\n'
            'build-metric: name=pax-mcp wall_ms=0 cache=hit bytes=11534336\n'
        )
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0]['name'], 'pax-engine')
        self.assertFalse(parsed[0]['cacheHit'])
        self.assertTrue(parsed[1]['cacheHit'])

        report = metrics_mod.build_metrics_report(
            version='2.0.0', build=2000, recorder=rec,
            artifacts={'dmg': 22_000_000, 'pax-ai-helper': 10_000_000},
            previous={'version': '1.14.0', 'artifacts': {'dmg': 20_000_000}},
        )
        self.assertEqual(report['artifactDeltas']['dmg']['deltaBytes'], 2_000_000)
        self.assertEqual(report['artifactDeltas']['dmg']['deltaPct'], 10.0)
        table = metrics_mod.format_metrics_table(report)
        self.assertIn('Release Metrics v2.0.0', table)
        self.assertIn('build.go.pax-ai-helper', table)
        self.assertIn('+1.91 MB', table)


SYNC_README_SCRIPT = Path(__file__).resolve().parent / 'sync-readme-meta.py'
SYNC_README_SPEC = importlib.util.spec_from_file_location('pax_sync_readme', SYNC_README_SCRIPT)
assert SYNC_README_SPEC and SYNC_README_SPEC.loader
sync_readme_mod = importlib.util.module_from_spec(SYNC_README_SPEC)
SYNC_README_SPEC.loader.exec_module(sync_readme_mod)


class SyncReadmeMetaTests(unittest.TestCase):
    def test_render_readme_updates_all_three_anchors(self):
        sample_en = (
            '<!-- pax:release-download:start -->old<!-- pax:release-download:end -->\n'
            '<!-- pax:release-size-cell:start -->old<!-- pax:release-size-cell:end -->\n'
            '<!-- pax:release-dmg-heading:start -->old<!-- pax:release-dmg-heading:end -->\n'
        )
        out_en = sync_readme_mod.render_readme(
            sample_en, lang='en', version='2.3.0', dmg_bytes=23_183_024, app_bytes=79_544_751,
        )
        self.assertIn('Download DMG (v2.3.0 · 23.2 MB)', out_en)
        self.assertIn('PaxConnect-2.3.0-arm64.dmg', out_en)
        self.assertIn('**23.2 MB DMG · 79.5 MB `.app`**', out_en)
        self.assertIn('*(23.2 MB)*', out_en)

        out_zh = sync_readme_mod.render_readme(
            sample_en, lang='zh', version='2.3.0', dmg_bytes=23_183_024, app_bytes=79_544_751,
        )
        self.assertIn('直接下载 DMG（v2.3.0 · 23.2 MB）', out_zh)
        self.assertIn('*（23.2 MB）*', out_zh)


if __name__ == '__main__':
    unittest.main()
