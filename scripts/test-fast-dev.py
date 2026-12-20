#!/usr/bin/env python3
"""Unit tests for scripts/fast-dev.py cold-baseline and stale-artifact checks."""
import importlib.util
import os
import tempfile
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parent / 'fast-dev.py'
SPEC = importlib.util.spec_from_file_location('fast_dev', SCRIPT_PATH)
fast_dev = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(fast_dev)


def touch_at(path: Path, mtime_sec: float, content: str = 'x'):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content)
    os.utime(path, (mtime_sec, mtime_sec))


class FastDevColdBaselineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.products = self.root / 'build/DerivedData/Build/Products/Debug'
        self.debug_dylib = self.products / 'PaxConnect.app/Contents/MacOS/PaxConnect.debug.dylib'
        self.link_list = self.root / 'build/DerivedData/Build/Intermediates.noindex/PaxConnect.LinkFileList'
        self.fast_root = self.root / '.tools/fast-dev'
        self.state_file = self.fast_root / 'state.json'
        self.layout_stamp = self.fast_root / 'layout.stamp'
        self.feat_src = self.root / 'macos/Packages/Features/Sources/Features/A.swift'
        self.app_src = self.root / 'macos/PaxConnect/App/App.swift'
        self.feat_obj = self.products / 'Features.o'
        self.pbxproj = self.root / 'macos/PaxConnect.xcodeproj/project.pbxproj'
        self.res_file = self.root / 'macos/Packages/Features/Sources/Features/Resources/item.json'

        self.orig = {
            name: getattr(fast_dev, name)
            for name in ('ROOT', 'PRODUCTS', 'DEBUG_DYLIB', 'LINK_FILE_LIST', 'FAST_ROOT', 'STATE_FILE', 'LAYOUT_STAMP', 'MODULES')
        }
        fast_dev.ROOT = self.root
        fast_dev.PRODUCTS = self.products
        fast_dev.DEBUG_DYLIB = self.debug_dylib
        fast_dev.LINK_FILE_LIST = self.link_list
        fast_dev.FAST_ROOT = self.fast_root
        fast_dev.STATE_FILE = self.state_file
        fast_dev.LAYOUT_STAMP = self.layout_stamp
        fast_dev.MODULES = [
            {'name': 'Features', 'sources': [self.feat_src.parent], 'extra_files': [], 'deps': [], 'is_app': False},
            {'name': 'PaxConnect', 'sources': [self.app_src.parent], 'extra_files': [], 'deps': ['Features'], 'is_app': True},
        ]

        touch_at(self.debug_dylib, 2000)
        touch_at(self.link_list, 2000)
        touch_at(self.feat_obj, 2000)
        touch_at(self.feat_src, 1000)
        touch_at(self.app_src, 1000)
        touch_at(self.pbxproj, 1000)
        touch_at(self.res_file, 1000)

    def tearDown(self):
        for name, value in self.orig.items():
            setattr(fast_dev, name, value)
        self.tmp.cleanup()

    def test_cold_baseline_marks_module_with_newer_swift_source(self):
        touch_at(self.feat_src, 3000)
        module_files = {'Features': [self.feat_src], 'PaxConnect': [self.app_src]}
        self.assertEqual(fast_dev.detect_changed_modules({}, module_files, cold_baseline=True), {'Features'})

    def test_cold_baseline_clean_when_sources_older_than_artifacts(self):
        module_files = {'Features': [self.feat_src], 'PaxConnect': [self.app_src]}
        self.assertEqual(fast_dev.detect_changed_modules({}, module_files, cold_baseline=True), set())

    def test_cold_baseline_marks_non_app_module_when_object_missing(self):
        self.feat_obj.unlink()
        module_files = {'Features': [self.feat_src], 'PaxConnect': [self.app_src]}
        self.assertEqual(fast_dev.detect_changed_modules({}, module_files, cold_baseline=True), {'Features'})

    def test_missing_layout_stamp_checks_layout_and_resource_mtimes(self):
        stamp = fast_dev.compute_layout_stamp()
        self.assertIsNone(fast_dev.needs_full_bootstrap(stamp))
        touch_at(self.res_file, 3000)
        self.assertIsNotNone(fast_dev.needs_full_bootstrap(fast_dev.compute_layout_stamp()))

    def test_clear_stale_obj_flags_resets_after_out_of_band_dylib_rebuild(self):
        state = {
            'dylib_mtime_ns': self.debug_dylib.stat().st_mtime_ns,
            'modules': {
                'Features': {'files': {}, 'obj_dir_active': True},
                'PaxConnect': {'files': {}, 'obj_dir_active': True},
            },
        }
        fast_dev.clear_stale_obj_flags(state)
        self.assertTrue(state['modules']['PaxConnect']['obj_dir_active'])
        touch_at(self.debug_dylib, 4000)
        fast_dev.clear_stale_obj_flags(state)
        self.assertFalse(state['modules']['Features']['obj_dir_active'])
        self.assertFalse(state['modules']['PaxConnect']['obj_dir_active'])


if __name__ == '__main__':
    unittest.main()
