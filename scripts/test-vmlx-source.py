#!/usr/bin/env python3
"""Bounded source/receipt regression checks; no model or shared-runtime mutation."""
import copy
import importlib.util
import json
import os
import subprocess
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('vmlx_source_under_test', ROOT / 'scripts/vmlx-source.py')
V = importlib.util.module_from_spec(spec)
spec.loader.exec_module(V)
build_spec = importlib.util.spec_from_file_location('vmlx_build_under_test', ROOT / 'scripts/build-vmlx-helper.py')
BUILD = importlib.util.module_from_spec(build_spec)
build_spec.loader.exec_module(BUILD)
REVISION, MLX = 'a' * 40, 'b' * 40


class RuntimeSourceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.home = Path(self.temporary.name)
        self.runtime = self.home / 'vmlx-swift'
        self.runtime.mkdir()
        for path, text in [('Libraries/MLXVLM/Models/Idefics3.swift', 'let activation = SafeGELU()'),
                           ('Libraries/MLXLMCommon/SwitchLayers.swift', 'public class SafeGELU {}')]:
            file = self.runtime / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text)
        (self.home / 'stack').mkdir()
        for name in ('vmlx-swift', 'mlx'):
            (self.home / 'stack' / (name + '.tsv')).write_text(
                'applied\tmain\tlocal\tdate\tnote\nheld\tmain\tlocal\tdate\tnote\thold: WIP\n')
        self.identity = {'revision': REVISION, 'tree': 'c' * 40,
                         'submodules': [{'path': 'Source/Cmlx/mlx', 'revision': MLX}]}
        self.inventory = {'files': [{'path': 'source.swift', 'mode': '100644', 'sha256': 'e' * 64, 'size': 1}], 'gitmodules': []}

    def local(self):
        with patch.object(V, 'git_identity', return_value=self.identity), \
                patch.object(V, 'code_inventory', return_value=self.inventory), \
                patch.object(V, 'run', return_value='shared'), \
                patch.dict(os.environ, {'TRACTANDA_VMLX_LOCK_HELD': '1'}):
            return V.capture(self.runtime, 'local', home=self.home)

    def test_local_capture_keeps_applied_identity_and_excluded_holds(self):
        receipt = self.local()
        self.assertEqual(receipt['revision'], REVISION)
        self.assertEqual(receipt['submodules'][0]['revision'], MLX)
        self.assertEqual(receipt['stacks'][0]['held'][0][0], 'held')
        self.assertIs(V.validate_receipt(receipt), receipt)

    def test_local_requires_lock_and_canonical_path(self):
        with patch.object(V, 'git_identity', return_value=self.identity), patch.object(V, 'code_inventory', return_value=self.inventory), patch.dict(os.environ, {}, clear=True):
            with self.assertRaisesRegex(ValueError, 'shared-lock'):
                V.capture(self.runtime, 'local', home=self.home)
        with patch.object(V, 'git_identity', return_value=self.identity), patch.object(V, 'code_inventory', return_value=self.inventory), \
                patch.dict(os.environ, {'TRACTANDA_VMLX_LOCK_HELD': '1'}):
            with self.assertRaisesRegex(ValueError, 'canonical'):
                V.capture(self.home, 'local', home=self.home)

    def test_url_requires_exact_source_branch_and_resolved_revision(self):
        lock = self.home / 'Package.resolved'
        pin = {'identity': 'vmlx-swift', 'location': V.SOURCES['public'][0],
               'state': {'branch': 'shared', 'revision': REVISION}}
        lock.write_text(json.dumps({'pins': [pin]}))
        with patch.object(V, 'git_identity', return_value=self.identity), patch.object(V, 'code_inventory', return_value=self.inventory):
            receipt = V.capture(self.runtime, 'public', lock)
            self.assertEqual(receipt['mode'], 'public')
            with self.assertRaisesRegex(ValueError, 'Package.resolved'):
                V.capture(self.runtime, 'upstream', lock)
            pin['state']['revision'] = MLX
            lock.write_text(json.dumps({'pins': [pin]}))
            with self.assertRaises(ValueError):
                V.capture(self.runtime, 'public', lock)

    def test_receipt_tampering_and_missing_recursive_source_are_rejected(self):
        receipt = self.local()
        receipt['revision'] = MLX
        with self.assertRaises(ValueError):
            V.validate_receipt(receipt)
        receipt = self.local()
        receipt['submodules'] = []
        receipt.pop('receiptSHA256')
        import hashlib
        receipt['receiptSHA256'] = hashlib.sha256(V.canonical(receipt)).hexdigest()
        with self.assertRaisesRegex(ValueError, 'recursive'):
            V.validate_receipt(receipt)

    def test_stamps_exact_source_without_claiming_qualification(self):
        receipt = self.local()
        documents = V.stamp_bytes(Path('TractandaDocuments'), receipt).decode()
        embeddings = V.stamp_bytes(Path('TractandaEmbeddings'), receipt).decode()
        self.assertIn('import TractandaClient', documents)
        self.assertIn('func selectedDocumentIdentity(_ profile: DocumentModelProfile = .granite258M)', documents)
        self.assertIn(REVISION, documents)
        self.assertIn(MLX, embeddings)
        self.assertIn('qualified = false', documents)
        self.assertNotIn('61a4b20', documents)

    def test_execution_identity_excludes_source_mode_and_storage(self):
        receipt = self.local()
        alternate = copy.deepcopy(receipt)
        alternate.update(mode='public', repository=V.SOURCES['public'][0], branch='shared',
                         packageResolvedSHA256='d' * 64, revision='f' * 40, tree='e' * 40)
        alternate.pop('path')
        alternate.pop('stacks')
        alternate.pop('receiptSHA256')
        import hashlib
        alternate['receiptSHA256'] = hashlib.sha256(V.canonical(alternate)).hexdigest()
        self.assertEqual(V.execution_sha256(receipt), V.execution_sha256(alternate))
        self.assertNotEqual(receipt['receiptSHA256'], alternate['receiptSHA256'])

    def test_complete_inventory_excludes_only_gitmodules_and_preserves_modes_links(self):
        repository = self.home / 'inventory'
        repository.mkdir()
        subprocess.run(['git', 'init', '-q', str(repository)], check=True)
        (repository / 'Package.swift').write_text('compiler manifest')
        (repository / '.gitmodules').write_text('source URL A')
        (repository / 'source-link').symlink_to('Package.swift')
        script = repository / 'compiler.sh'
        script.write_text('#!/bin/sh\n')
        script.chmod(0o755)
        subprocess.run(['git', '-C', str(repository), 'add', '.'], check=True)
        identity = {'revision': REVISION, 'submodules': []}
        first = V.code_inventory(repository, identity)
        self.assertEqual({row['path'] for row in first['files']}, {'Package.swift', 'source-link', 'compiler.sh'})
        self.assertEqual(next(row['mode'] for row in first['files'] if row['path'] == 'compiler.sh'), '100755')
        self.assertEqual(next(row['symlink'] for row in first['files'] if row['path'] == 'source-link'), 'Package.swift')
        (repository / '.gitmodules').write_text('source URL B')
        second = V.code_inventory(repository, identity)
        self.assertEqual(first['files'], second['files'])
        self.assertNotEqual(first['gitmodules'], second['gitmodules'])
        (repository / 'Package.swift').write_text('changed compiler manifest')
        self.assertNotEqual(first['files'], V.code_inventory(repository, identity)['files'])

    def test_snapshot_verifies_exact_bytes_modes_and_rejects_escaping_links(self):
        snapshot = self.home / 'snapshot'
        runtime = snapshot / 'vmlx-swift'
        runtime.mkdir(parents=True)
        source = runtime / 'source.swift'
        source.write_text('actual source')
        value = {'schema': 'tractanda.vmlx-snapshot.v1', 'runtimeSource': self.local(),
                 'files': V.snapshot_files(runtime), 'codeInventory': {'files': [{'path': 'source.swift', 'mode': '100644', 'sha256': V.digest(source), 'size': source.stat().st_size}], 'gitmodules': []}}
        import hashlib
        value['filesSHA256'] = hashlib.sha256(V.canonical(value['files'])).hexdigest()
        value['runtimeSource']['runtimeCodeSHA256'] = hashlib.sha256(V.canonical(value['codeInventory']['files'])).hexdigest()
        value['runtimeSource'].pop('receiptSHA256')
        value['runtimeSource']['receiptSHA256'] = hashlib.sha256(V.canonical(value['runtimeSource'])).hexdigest()
        V.write(snapshot / 'snapshot.json', value)
        self.assertEqual(V.load_snapshot(snapshot), value)
        source.write_text('changed source')
        with self.assertRaisesRegex(ValueError, 'changed'):
            V.load_snapshot(snapshot)
        (runtime / 'foreign').symlink_to('/private/tmp')
        with self.assertRaisesRegex(ValueError, 'escaping'):
            V.snapshot_files(runtime)

    def test_manifest_allows_only_reviewed_selector_block(self):
        path = ROOT / 'Packages/TractandaDocuments/Package.swift'
        text = path.read_text()
        stripped = V.consumer_manifest(text)
        self.assertNotIn('TRACTANDA_VMLX_PATH', stripped)
        with self.assertRaises(ValueError):
            V.consumer_manifest(text.replace('branch: "shared"', 'branch: "foreign"'))

    def test_doclang_compilation_tracks_the_selected_model_and_processor(self):
        with tempfile.TemporaryDirectory() as work:
            checkout = Path(work)
            models = checkout / 'Libraries/MLXVLM/Models'
            models.mkdir(parents=True)
            env = {'TRACTANDA_DOCLING_V2': '1'}
            V.configure_document_features(env, 'documents', checkout)
            self.assertNotIn('TRACTANDA_DOCLING_V2', env)
            (models / 'GraniteDocling.swift').write_text('// model')
            V.configure_document_features(env, 'documents', checkout)
            self.assertNotIn('TRACTANDA_DOCLING_V2', env)
            (models / 'GraniteDoclingProcessor.swift').write_text('// processor')
            V.configure_document_features(env, 'documents', checkout)
            self.assertEqual(env['TRACTANDA_DOCLING_V2'], '1')
            V.configure_document_features(env, 'embeddings', checkout)
            self.assertNotIn('TRACTANDA_DOCLING_V2', env)

    def test_local_lock_omits_only_unused_runtime_url_pin(self):
        path = self.home / 'Package.resolved'
        dependency = {'identity': 'other', 'location': 'https://example.test/other', 'state': {'revision': MLX}}
        path.write_text(json.dumps({'version': 3, 'originHash': 'old',
                                   'pins': [{'identity': 'vmlx-swift'}, dependency]}))
        V.prepare_local_lock(self.home)
        self.assertEqual(json.loads(path.read_text()), {'version': 3, 'pins': [dependency]})

    def test_actual_dependency_graph_must_resolve_exact_selected_path(self):
        graph = {'identity': 'consumer', 'dependencies': [{'identity': 'vmlx-swift', 'path': str(self.runtime)}]}
        self.assertEqual(V.verify_dependency_graph(graph, self.runtime)['runtimePath'], str(self.runtime.resolve()))
        graph['dependencies'][0]['path'] = str(self.home)
        with self.assertRaisesRegex(ValueError, 'Actual SwiftPM runtime path'):
            V.verify_dependency_graph(graph, self.runtime)

    def test_dependency_capture_handles_output_larger_than_a_pipe_buffer(self):
        with patch.object(BUILD.V, 'storage'):
            output = BUILD.checked([sys.executable, '-c', 'print("x" * 200000)'], os.environ, self.home, capture=True)
        self.assertEqual(output, 'x' * 200000 + '\n')

    def test_failed_leader_retires_surviving_owned_descendant(self):
        marker = self.home / 'descendant.pid'
        code = ('import os,time,pathlib\n'
                'child=os.fork()\n'
                'if child == 0:\n'
                ' pathlib.Path(' + repr(str(marker)) + ').write_text(str(os.getpid()))\n'
                ' time.sleep(60)\n'
                'else:\n'
                ' while not pathlib.Path(' + repr(str(marker)) + ').exists(): time.sleep(.01)\n'
                ' os._exit(7)\n')
        with patch.object(BUILD.V, 'storage'):
            with self.assertRaises(subprocess.CalledProcessError):
                BUILD.checked([sys.executable, '-c', code], os.environ, self.home, capture=True)
        child = marker.read_text()
        try:
            state = subprocess.run(['ps', '-p', child, '-o', 'stat='], text=True, capture_output=True).stdout.strip()
        except OSError:
            with self.assertRaises(ProcessLookupError):
                os.kill(int(child), 0)
        else:
            self.assertTrue(not state or state.startswith('Z'), state)

    def test_git_identity_preserves_submodule_status_and_rejects_drift(self):
        def git(*command, cwd=None):
            if command[1] == 'status':
                return ''
            return 'c' * 40 if command[-1] == 'HEAD^{tree}' else (MLX if Path(cwd) != self.runtime else REVISION)
        with patch.object(V, 'run', side_effect=git), \
                patch.object(V.subprocess, 'check_output', return_value=f' {MLX} Source/Cmlx/mlx (shared)\n'):
            self.assertEqual(V.git_identity(self.runtime)['submodules'], self.identity['submodules'])
        with patch.object(V, 'run', side_effect=git), \
                patch.object(V.subprocess, 'check_output', return_value=f'+{MLX} Source/Cmlx/mlx (changed)\n'):
            with self.assertRaisesRegex(ValueError, 'submodule'):
                V.git_identity(self.runtime)


if __name__ == '__main__':
    unittest.main()
