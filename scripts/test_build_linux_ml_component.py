#!/usr/bin/env python3
"""Tiny build-scratch policy checks; these do not relax immutable payload rules."""
import importlib.util
import contextlib
import io
import json
import os
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('component', Path(__file__).with_name('build-linux-ml-component.py'))
C = importlib.util.module_from_spec(spec)
spec.loader.exec_module(C)


class BuildStorageTests(unittest.TestCase):
    def test_contained_lock_and_allocation(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(C.B, 'capacity'):
            root = Path(folder); (root/'modules').mkdir(); data = root/'modules/file'; data.write_bytes(b'fixture')
            (root/'modules/file.lock').symlink_to(root/'modules/missing-sibling')
            used = C.build_storage(root, 1024**2)
            self.assertGreaterEqual(used, data.stat().st_blocks*512)
            with self.assertRaises(ValueError): C.build_storage(root, 1)

    def test_external_and_cross_subtree_links_rejected(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(C.B, 'capacity'):
            root = Path(folder); (root/'modules').mkdir(); (root/'scratch').mkdir()
            link = root/'modules/lock'
            for target in (Path('/etc/passwd'), root/'scratch/other'):
                link.symlink_to(target)
                with self.assertRaises(ValueError): C.build_storage(root, 1024**2)
                link.unlink()

    def test_source_links_and_special_entries_rejected(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(C.B, 'capacity'):
            root = Path(folder); (root/'source').mkdir(); link=root/'source/link';link.symlink_to(root/'source/file')
            with self.assertRaises(ValueError): C.build_storage(root, 1024**2)
            link.unlink(); os.mkfifo(root/'fifo')
            with self.assertRaises(ValueError): C.build_storage(root, 1024**2)

    def test_foreign_owner_rejected(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(C.B, 'capacity'):
            with patch.object(C.os, 'geteuid', return_value=os.getuid()+1):
                with self.assertRaises(ValueError): C.build_storage(Path(folder), 1024**2)

    def test_explicit_guard_preserves_strict_payload_on_failure(self):
        original = C.B.owned_storage
        with patch.object(C.P, 'child', side_effect=ValueError('controlled')) as child:
            with self.assertRaises(ValueError): C.compile_child([])
            self.assertIs(child.call_args.kwargs['storage_guard'], C.P.build_storage)
            self.assertIs(C.build_storage, C.P.build_storage)
        self.assertIs(C.B.owned_storage, original)


class BinaryDirectoryTests(unittest.TestCase):
    def test_actual_confined_elf(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder).resolve(); output=root/'scratch/out/Products/native';output.mkdir(parents=True)
            binary=output/'converter';binary.write_bytes(b'\x7fELF\x02\x01\x01'+bytes(9)+(3).to_bytes(2,'little')+(62).to_bytes(2,'little'));binary.chmod(0o755)
            self.assertEqual(C.compiled_artifact(str(output)+'\n',root,'converter','amd64'),binary)
            with self.assertRaises(ValueError): C.compiled_artifact(str(output),root,'converter','arm64')

    def test_escaping_or_linked_artifact_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder).resolve();(root/'scratch').mkdir();(root/'elsewhere').mkdir()
            for value in (str(root/'elsewhere'), 'relative', str(root/'scratch')+'\nextra'):
                with self.assertRaises(ValueError): C.compiled_artifact(value,root,'converter','amd64')
            (root/'scratch/converter').symlink_to(root/'elsewhere/converter')
            with self.assertRaises(ValueError): C.compiled_artifact(str(root/'scratch'),root,'converter','amd64')


class PreservedCompilerCacheTests(unittest.TestCase):
    def test_receipt_must_match_and_original_artifact_survives_cache_reuse(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(C.B, 'capacity'):
            root = Path(folder).resolve()
            work, retained = root / 'compile', root / 'previous'
            output = work / 'scratch/release'
            output.mkdir(parents=True)
            for name in ('cache', 'config', 'modules', 'security', 'source'):
                (work / name).mkdir()
            binary = output / C.ROLES['documents'][1]
            binary.write_bytes(b'\x7fELF\x02\x01\x01' + bytes(9) + b'\x03\x00\x3e\x00')
            binary.chmod(0o755)
            assets = output / 'fixture.resources/Assets.json'
            assets.parent.mkdir()
            assets.write_text('{}')
            receipt = work / 'source-inputs.json'
            receipt.write_text('{}')
            source_sha = C.B.digest(receipt)
            baseline = {'buildOS': 'kali-rolling'}
            toolchain = {'version': 'fixture'}
            flags = ['swift', 'build']
            (work / 'result.json').write_text(json.dumps({
                'status': 'NATIVE_HELPER_COMPILED_NOT_RUNTIME_ADMITTED_NOT_MODEL_EXECUTED',
                'sourceInputsSHA256': source_sha,
                'component': 'documents', 'arch': 'amd64', 'baseline': baseline,
                'toolchain': toolchain, 'buildFlags': flags, 'runtimeSource': {'mode': 'public'},
                'artifact': {'path': str(binary), 'size': binary.stat().st_size, 'sha256': C.B.digest(binary),
                             'resources': C.P.rows(output, roots=['fixture.resources'])},
            }))
            with self.assertRaisesRegex(ValueError, 'does not match'):
                C.retain_compiler_cache(work, retained, 'documents', 'arm64', baseline, toolchain, flags, 1024**2)
            self.assertFalse(retained.exists())
            self.assertEqual(
                C.retain_compiler_cache(work, retained, 'documents', 'amd64', baseline, toolchain, flags, 1024**2),
                source_sha,
            )
            previous_binary = retained / 'retained-compiler-output' / binary.name
            previous_sha = C.B.digest(previous_binary)
            self.assertEqual(C.B.digest(binary), previous_sha)
            binary.write_bytes(b'rebuilt')
            self.assertEqual(C.B.digest(previous_binary), previous_sha)
            self.assertEqual(C.B.digest(retained / 'source-inputs.json'), source_sha)
            self.assertEqual((retained / 'retained-compiler-output' / 'fixture.resources/Assets.json').read_text(), '{}')
            self.assertTrue((retained / 'source').is_dir())
            self.assertFalse((work / 'source').exists())


class BuildArgumentTests(unittest.TestCase):
    def test_public_parser_help_enters_without_removed_producer_map(self):
        output = io.StringIO()
        with patch.object(sys, 'argv', ['build-linux-ml-component.py', '--help']), contextlib.redirect_stdout(output):
            with self.assertRaises(SystemExit) as stopped:
                C.main()
        self.assertEqual(stopped.exception.code, 0)
        self.assertIn('--arch {amd64,arm64}', output.getvalue())
        self.assertIn('--build-os {kali-rolling,debian13}', output.getvalue())
        self.assertIn('--build-timeout-seconds', output.getvalue())

    def test_native_release_thread_and_isa_arguments(self):
        for arch in ('amd64', 'arm64'):
            with self.subTest(arch=arch):
                common = ['--scratch-path', Path('/owned/scratch')]
                command = C.build_arguments(Path('/usr/bin/swift'), common, arch, 'helper')
                self.assertEqual(command[command.index('--build-system') + 1], 'native')
                self.assertEqual(command[command.index('-c') + 1], 'release')
                self.assertEqual(command[command.index('-j') + 1], '1')
                forwarded = [command[i+1] for i, value in enumerate(command[:-1]) if value == '-Xswiftc']
                self.assertEqual(forwarded, ['-target-cpu', 'generic', '-num-threads', '4'])
                self.assertEqual(command.count('-march=' + C.B.ARCH[arch][2]), 2)
                discovery = [*command, '--show-bin-path']
                self.assertEqual(discovery[:-1], command)
                self.assertNotIn('--show-bin-path', command)

    def test_unknown_architecture_fails_closed(self):
        with self.assertRaises(KeyError):
            C.build_arguments(Path('/usr/bin/swift'), [], 'unknown', 'helper')


class SelectedConsumerPinTests(unittest.TestCase):
    def pin(self, identity, location):
        return {'identity': identity, 'kind': 'remoteSourceControl', 'location': location,
                'state': {'revision': 'a' * 40, 'version': '1.8.1'}}

    def lock(self, pins):
        return C.P.runtime_lock_bytes(json.dumps({'pins': pins, 'version': 3}).encode())

    def test_direct_github_https_alias_preserves_source_commitment(self):
        for owner, identity in (('apple', 'swift-system'), ('example-org', 'other.repo_1')):
            with self.subTest(identity=identity):
                base = f'https://github.com/{owner}/{identity}'
                original = [self.pin(identity, base + '.git'), {'identity': 'vmlx-swift'}]
                resolved = [self.pin(identity, base)]
                self.assertEqual(C.P.selected_consumer_pins(original), C.P.selected_consumer_pins(resolved))
                self.assertEqual(self.lock(original), self.lock(resolved))
                self.assertEqual(original[0]['location'], base + '.git')

    def test_unsupported_url_spellings_do_not_normalize(self):
        variants = (
            'ssh://git@github.com/owner/repo', 'git@github.com:owner/repo',
            'http://github.com/owner/repo', 'https://git.example.com/owner/repo',
            'https://github.com.other-host.test/owner/repo',
            'https://user@github.com/owner/repo', 'https://github.com:443/owner/repo',
            'https://github.com/owner/nested/repo', 'https://github.com/owner//repo',
            'https://github.com/owner/../repo', 'https://github.com/owner/%72epo',
            'https://github.com/owner/.', 'https://github.com/owner/..',
        )
        pairs = [(url, url + '.git') for url in variants]
        base = 'https://github.com/owner/repo'
        pairs += [(base + suffix, base + '.git' + suffix) for suffix in ('?trace=true', '#branch', '/')]
        pairs.append((base + '.git', base + '.git.git'))
        for original, modified in pairs:
            with self.subTest(url=modified):
                first = [self.pin('repo', original)]
                second = [self.pin('repo', modified)]
                self.assertNotEqual(C.P.selected_consumer_pins(first), C.P.selected_consumer_pins(second))
                self.assertNotEqual(self.lock(first), self.lock(second))

    def test_other_dependency_changes_do_not_normalize(self):
        original = [self.pin('swift-system', 'https://github.com/apple/swift-system.git')]
        resolved = self.pin('swift-system', 'https://github.com/apple/swift-system')
        for change in ({'location': 'https://github.com/different-owner/swift-system.git'},
                       {'location': 'https://github.com/apple/different-repo.git'},
                       {'identity': 'different-identity'},
                       {'kind': 'localSourceControl'},
                       {'state': {**resolved['state'], 'revision': 'b' * 40}},
                       {'state': {**resolved['state'], 'version': '1.8.2'}}):
            with self.subTest(change=change):
                changed = [{**resolved, **change}]
                self.assertNotEqual(C.P.selected_consumer_pins(original), C.P.selected_consumer_pins(changed))
                self.assertNotEqual(self.lock(original), self.lock(changed))

    def test_url_modes_normalize_transitive_locations_and_preserve_exact_runtime_pin(self):
        system_url = 'https://github.com/apple/swift-system'
        expected_system = self.pin('swift-system', system_url + '.git')
        actual_system = self.pin('swift-system', system_url)
        for mode, owner, branch in (('public', 'cubiculum-ai', 'shared'), ('upstream', 'osaurus-ai', 'main')):
            with self.subTest(mode=mode):
                runtime = self.pin('vmlx-swift', f'https://github.com/{owner}/vmlx-swift.git')
                runtime['state'] = {'revision': 'c' * 40, 'branch': branch}
                expected = [expected_system, runtime]
                self.assertTrue(C.resolved_pins_match([actual_system, runtime], expected, mode))
                self.assertFalse(C.resolved_pins_match([actual_system], expected, mode))
                self.assertFalse(C.resolved_pins_match([actual_system, runtime, runtime], expected, mode))
                self.assertFalse(C.resolved_pins_match([actual_system], [expected_system], mode))
                self.assertTrue(C.resolved_pins_match([actual_system], expected, 'local'))
                for change in ({'location': 'https://github.com/another-owner/vmlx-swift.git'},
                               {'location': runtime['location'].removesuffix('.git')},
                               {'state': {**runtime['state'], 'revision': 'd' * 40}},
                               {'state': {**runtime['state'], 'branch': 'other'}}):
                    with self.subTest(change=change):
                        self.assertFalse(C.resolved_pins_match([actual_system, {**runtime, **change}], expected, mode))
                system_other_version = {**actual_system, 'state': {**actual_system['state'], 'version': '1.8.2'}}
                self.assertFalse(C.resolved_pins_match([system_other_version, runtime], expected, mode))


if __name__ == '__main__': unittest.main()
