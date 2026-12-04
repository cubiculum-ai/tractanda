#!/usr/bin/env python3
"""Bound source candidates without invoking a compiler, model or system packager."""
import copy
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / filename)
    value = importlib.util.module_from_spec(spec); spec.loader.exec_module(value); return value
M = load('source_package', 'package-macos.py')
P = load('source_producer', 'produce-linux-payload.py')
V = load('source_selection', 'vmlx-source.py')


def receipt(mode='local'):
    value = dict(schema=V.SCHEMA, mode=mode, revision='a' * 40, tree='b' * 40, runtimeCodeSHA256='9' * 64,
                 submodules=[{'path': 'Source/Cmlx/mlx', 'revision': 'c' * 40}],
                 behaviorSources=[{'path': name, 'sha256': 'd' * 64} for name in
                                  ('Libraries/MLXVLM/Models/Idefics3.swift', 'Libraries/MLXLMCommon/SwitchLayers.swift')])
    if mode == 'local':
        value.update(repository='local-shared', path='/canonical/shared/vmlx-swift', stacks=[])
    else:
        repository, branch = V.SOURCES[mode]
        value.update(repository=repository, branch=branch, packageResolvedSHA256='e' * 64)
    value['receiptSHA256'] = hashlib.sha256(V.canonical(value)).hexdigest()
    return value


class SourcePackagingTests(unittest.TestCase):
    def test_unqualified_source_cannot_admit_itself(self):
        source = receipt()
        with self.assertRaisesRegex(ValueError, 'qualification'):
            M.runtime_source_payload(source, 'documents', 'macos', 'arm64')
        candidate = M.runtime_source_payload(source, 'documents', 'macos', 'arm64', admitted=False)
        self.assertEqual(candidate['qualificationSHA256'], '0' * 64)
        self.assertNotIn('runtimePatchPath', candidate)

    def test_stable_admission_can_be_used_from_local_and_public_source(self):
        local, public = receipt(), receipt('public')
        self.assertNotEqual(local['receiptSHA256'], public['receiptSHA256'])
        self.assertEqual(V.execution_sha256(local), V.execution_sha256(public))
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / 'Sources/TractandaSetup/Resources/runtime-source-admissions.json'
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps({'schema': 'tractanda.runtime-source-admissions.v1', 'entries': [{
                'component': 'documents', 'platform': 'macos', 'arch': 'arm64',
                'runtimeCodeSHA256': local['runtimeCodeSHA256'],
                'executionSHA256': V.execution_sha256(local), 'qualificationSHA256': 'f' * 64}]}))
            (root / 'scripts').mkdir()
            (root / 'scripts/vmlx-source.py').write_bytes((ROOT / 'scripts/vmlx-source.py').read_bytes())
            with patch.object(M, 'ROOT', root):
                for selected in (local, public):
                    payload = M.runtime_source_payload(selected, 'documents', 'macos', 'arm64')
                    M.copy_runtime_source(root, payload, selected)
                    self.assertEqual(M.digest(root / payload['sourceManifestPath']), payload['sourceManifestSHA256'])
                with self.assertRaisesRegex(ValueError, 'qualification'):
                    M.runtime_source_payload(public, 'documents', 'linux', 'x86_64')

    def test_public_record_omits_local_paths_and_held_stack_rows(self):
        selected = receipt()
        selected['path'] = '/Users/example/private-checkout'
        selected['stacks'] = [{'repository': 'vmlx-swift', 'held': [['/Users/example/private-worktree', 'private-note']]}]
        selected.pop('receiptSHA256')
        selected['receiptSHA256'] = hashlib.sha256(V.canonical(selected)).hexdigest()
        public = M.public_runtime_record(selected)
        encoded = json.dumps(public)
        self.assertNotIn('/Users/', encoded)
        self.assertNotIn('private-note', encoded)
        self.assertNotIn('stacks', public)
        self.assertEqual(public['captureReceiptSHA256'], selected['receiptSHA256'])
        self.assertEqual(public['revision'], selected['revision'])

    def test_source_document_descriptor_keeps_format_and_removes_private_patch_recipe(self):
        selected = receipt()
        summary = M.runtime_source_payload(selected, 'documents', 'macos', 'arm64', admitted=False)
        original_digest = M.digest
        def source_digest(path):
            if 'RuntimePatches' in path.parts:
                raise AssertionError('New source descriptor read a historical private patch recipe')
            return original_digest(path)
        with tempfile.TemporaryDirectory() as folder:
            helper = Path(folder) / 'tractanda-document-converter'
            helper.write_bytes(b'fixture executable'); helper.chmod(0o755)
            with patch.object(M, 'digest', side_effect=source_digest), \
                    patch.object(M, 'run', return_value='arm64'), patch.object(M, 'verify_document_protocols'), \
                    patch.object(M, 'verify_selected_runtime_candidate', return_value={'qualified': False}), \
                    patch.object(M, 'verify_document_identity') as verify_identity, \
                    patch.object(M, 'runtime_source_payload', return_value=summary):
                descriptor = M.document_descriptor(helper, None, selected)
            self.assertEqual(verify_identity.call_args.args, (helper, descriptor['identity']))
            self.assertEqual(descriptor['identity']['runtimeRevision'], selected['runtimeCodeSHA256'])
            self.assertEqual(descriptor['identity']['converter'], 'tractanda.docling-native.v3-shared-source')
            self.assertEqual(descriptor['identity']['preprocessing'], 'opaque-rgb-content-crop-hf4561-pillow123-grid-v2')
            self.assertEqual(descriptor['identity']['parser'], 'doctags-strict-v1')
            self.assertEqual(descriptor['runtimeSource'], summary)
            self.assertFalse(any(key.startswith('runtimePatch') for key in descriptor))

    def test_consumer_lock_normalization_keeps_all_transitive_pins(self):
        graph = {'version': 3, 'originHash': 'local-selection', 'pins': [
            {'identity': 'vmlx-swift', 'state': {'revision': 'a' * 40}},
            {'identity': 'tokenizers', 'state': {'version': '1.2.3', 'revision': 'b' * 40}}]}
        selected = copy.deepcopy(graph)
        selected['originHash'] = 'url-selection'
        selected['pins'] = selected['pins'][1:]
        self.assertEqual(P.runtime_lock_bytes(json.dumps(graph)), P.runtime_lock_bytes(json.dumps(selected)))
        selected['pins'][0]['state']['revision'] = 'c' * 40
        self.assertNotEqual(P.runtime_lock_bytes(json.dumps(graph)), P.runtime_lock_bytes(json.dumps(selected)))

    def test_compiled_metadata_is_bound_to_actual_selected_receipt(self):
        source = receipt()
        metadata = dict(schema='tractanda.compiled-runtime-source.v1', vmlxRevision=source['revision'],
                        mlxRevision='c' * 40, runtimeCodeSHA256=source['runtimeCodeSHA256'], receiptSHA256=source['receiptSHA256'], qualified=False)
        runner = lambda *_: json.dumps(metadata)
        self.assertEqual(M.verify_selected_runtime_candidate(Path('/helper'), source, runner), metadata)
        metadata['receiptSHA256'] = '0' * 64
        with self.assertRaisesRegex(ValueError, 'differs'):
            M.verify_selected_runtime_candidate(Path('/helper'), source, runner)

    def test_runtime_selector_and_stamp_are_narrow_exceptions(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            names = list(P.EXECUTION_RECIPES) + ['scripts/vmlx-source.py', 'scripts/build-vmlx-helper.py',
                    'scripts/snapshot-vmlx-source.py']
            for name in names:
                path = root / name; path.parent.mkdir(parents=True, exist_ok=True); path.write_bytes(b'fixture')
            package = root / 'Packages/TractandaEmbeddings'
            target = package / 'Sources/TractandaEmbeddingsHost/RuntimeBuildIdentity.swift'
            target.parent.mkdir(parents=True)
            template = V.template_bytes(package)
            target.write_bytes(template)
            (package / 'Package.swift').write_bytes((ROOT / 'Packages/TractandaEmbeddings/Package.swift').read_bytes())
            (package / 'ListenerRuntime/Sources').mkdir(parents=True)
            (package / 'ListenerRuntime/Package.swift').write_text('let dependencies = []')
            source = receipt()
            with patch.object(P, 'selected_runtime_module', return_value=V):
                captured = P.rows(root, skip=P.SKIP)
                first = P.execution_source(root, 'embeddings', captured, runtime_source=source)
                V.stamp(package, source)
                self.assertEqual(P.execution_source(root, 'embeddings', captured, runtime_source=source), first)
                target.write_bytes(V.stamp_bytes(package, source) + b'// injected arbitrary code\n')
                with self.assertRaisesRegex(ValueError, 'neither the exact template'):
                    P.execution_source(root, 'embeddings', captured, runtime_source=source)
                target.write_bytes(template)
                manifest = package / 'Package.swift'
                manifest.write_text(manifest.read_text().replace('runtimeDependency,', '.package(path: "/foreign"),'))
                with self.assertRaisesRegex(ValueError, 'reviewed declaration'):
                    P.execution_source(root, 'embeddings', runtime_source=source)


if __name__ == '__main__': unittest.main()
