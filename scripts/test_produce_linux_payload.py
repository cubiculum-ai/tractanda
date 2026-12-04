#!/usr/bin/env python3
"""Tiny contract/failure-path fixtures. No compiler, models, dpkg or inference."""
import argparse
import errno
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import sys
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location('producer', Path(__file__).with_name('produce-linux-payload.py'))
P = importlib.util.module_from_spec(spec)
spec.loader.exec_module(P)
V = P.selected_runtime_module()


class ProducerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='tractanda-producer-unit-')
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        self.runtime_source = dict(schema=V.SCHEMA, mode='local', repository='local-shared',
                                   path='/canonical/shared/vmlx-swift', stacks=[],
                                   revision='a' * 40, tree='b' * 40, runtimeCodeSHA256='9' * 64,
                                   submodules=[{'path': 'Source/Cmlx/mlx', 'revision': 'c' * 40}],
                                   behaviorSources=[{'path': name, 'sha256': 'd' * 64} for name in
                                                    ('Libraries/MLXVLM/Models/Idefics3.swift',
                                                     'Libraries/MLXLMCommon/SwitchLayers.swift')])
        self.runtime_source['receiptSHA256'] = P.sha(V.canonical(self.runtime_source))

    def put(self, path, data=b'tiny', mode=0o644):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        path.chmod(mode)
        return path

    def fixture(self):
        recipe = self.put(self.root / 'scripts/component.py')
        for name in (*P.EXECUTION_RECIPES, 'scripts/vmlx-source.py', 'scripts/build-vmlx-helper.py',
                     'scripts/snapshot-vmlx-source.py'):
            self.put(self.root / name)
        package = self.root / 'Packages/TractandaEmbeddings'
        self.put(package / 'Package.swift', b'let dependencies = [.package(path: "ListenerRuntime")]')
        self.put(package / 'Package.resolved', b'{"pins": []}')
        self.put(package / 'Sources/Helper/HTTPServer.swift', b'listener with reuse address')
        self.put(package / 'Sources/TractandaEmbeddingsHost/RuntimeBuildIdentity.swift',
                 V.template_bytes(package))
        self.put(package / 'ListenerRuntime/Package.swift', b'let dependencies = []')
        self.put(package / 'ListenerRuntime/Package.resolved', b'{"pins": []}')
        self.put(package / 'ListenerRuntime/Sources/Listener/LoopbackListener.swift', b'listener implementation')
        tree = self.root / 'artifacts'
        self.put(tree / 'bin/tractanda-embeddings', b'fixture-executable', 0o755)
        self.put(tree / 'licenses/runtime/LICENSE')
        value = dict(profile='tractanda.linux-component-artifacts.v3', component='embeddings', arch='amd64',
                     baseline={'buildOS': 'debian13', 'minimumCPU': 'x86-64', 'swiftABI': '6.4'},
                     modelRevision=P.MODELS['embeddings'], runtimeRevision=self.runtime_source['revision'],
                     runtimeSource=self.runtime_source,
                     sourceInputsSHA256='1' * 64, executionSource=P.execution_source(self.root, 'embeddings', runtime_source=self.runtime_source),
                     recipe={'path': 'scripts/component.py', 'sha256': P.B.digest(recipe)},
                     patches=[], toolchain={'version': 'Swift version 6.4.1', 'swiftSHA256': '2' * 64,
                     'swiftFrontendSHA256': '3' * 64, 'clangSHA256': '4' * 64}, files=P.rows(tree),
                     dynamicLoads=[], runtimeNotices=['licenses/runtime/LICENSE'], documentExtraction=None)
        manifest = self.root / 'component.json'
        manifest.write_bytes(P.B.canonical(value))
        return manifest, tree, value

    def admit(self, path, tree, value):
        with (mock.patch.object(P, 'ROOT', self.root),
              mock.patch.object(P, 'selected_runtime_module', return_value=V),
              mock.patch.object(P.B.MAC, 'runtime_source_payload')):
            return P.component(path, tree, 'embeddings', 'amd64', P.sha(P.B.canonical(value)))

    def test_exact_tokenizer_resource_admits_read_only_regular_file(self):
        manifest, tree, value = self.fixture()
        resource = self.put(tree / P.COMPONENT_TOKENIZER_RESOURCES[0], b'{}', 0o444)
        value['files'] = P.rows(tree)
        manifest.write_bytes(P.B.canonical(value))
        self.assertEqual(self.admit(manifest, tree, value), value)
        row = next(item for item in value['files'] if item['path'] == P.COMPONENT_TOKENIZER_RESOURCES[0])
        for mode in (0o664, 0o646, 0o755, 0o555):
            with self.subTest(mode=mode), self.assertRaisesRegex(ValueError, 'closed payload entry shape'):
                P.file_entry(dict(row, mode=mode))
        with self.assertRaisesRegex(ValueError, 'closed payload entry shape'):
            P.file_entry(dict(row, path='bin/other.resources/tokenizer.json'))
        resource.unlink()
        resource.symlink_to(tree / 'licenses/runtime/LICENSE')
        with self.assertRaisesRegex(ValueError, 'links/special files'):
            self.admit(manifest, tree, value)

    def test_shared_tokenizer_keeps_document_mode_and_checks_exact_bytes(self):
        relative = P.COMPONENT_TOKENIZER_RESOURCES[0]
        embedding, documents = self.root / 'embedding', self.root / 'documents'
        self.put(embedding / relative, b'{}', 0o644)
        document_file = self.put(documents / relative, b'{}', 0o444)
        with mock.patch.object(P.B, 'capacity'):
            for index, sources in enumerate(((embedding, documents), (documents, embedding))):
                payload = self.root / f'payload-{index}'
                for source in sources:
                    P.merge_files(source, payload, P.rows(source), 1024**2)
                self.assertEqual((payload / relative).stat().st_mode & 0o777, 0o444)
                self.assertEqual((payload / relative).read_bytes(), b'{}')
            document_file.chmod(0o644)
            self.put(document_file, b'[]', 0o444)
            with self.assertRaisesRegex(ValueError, 'Conflicting final payload path'):
                P.merge_files(documents, payload, P.rows(documents), 1024**2)

    def test_legacy_opaque_source_hash_cannot_admit_old_helper(self):
        path, tree, value = self.fixture()
        del value['executionSource']
        value['profile'] = 'tractanda.linux-component-artifacts.v1'
        path.write_bytes(P.B.canonical(value))
        with self.assertRaisesRegex(ValueError, 'execution source binding is missing'):
            self.admit(path, tree, value)

    def test_historical_execution_binding_requires_a_new_selected_runtime_receipt(self):
        path, tree, value = self.fixture()
        del value['runtimeSource']
        value['profile'] = 'tractanda.linux-component-artifacts.v2'
        path.write_bytes(P.B.canonical(value))
        with self.assertRaisesRegex(ValueError, 'Selected runtime source receipt is required'):
            self.admit(path, tree, value)

    def test_same_compiled_closure_is_accepted(self):
        path, tree, value = self.fixture()
        self.assertEqual(self.admit(path, tree, value), value)

    def test_selected_component_rejects_retired_patch_commitment(self):
        path, tree, value = self.fixture()
        retired = 'Packages/TractandaDocuments/RuntimePatches/vmlx-61a4b20-linux-docling.patch'
        patch = self.put(self.root / retired)
        value['patches'] = [{'path': retired, 'sha256': P.B.digest(patch)}]
        path.write_bytes(P.B.canonical(value))
        with self.assertRaisesRegex(ValueError, 'Retired vMLX patch paths'):
            self.admit(path, tree, value)

    def test_selected_component_retains_independent_patch_commitment(self):
        path, tree, value = self.fixture()
        independent = 'Packages/TractandaDocuments/NativeDependencies/pdfium-f512-x64-sse2.patch'
        patch = self.put(self.root / independent)
        value['patches'] = [{'path': independent, 'sha256': P.B.digest(patch)}]
        path.write_bytes(P.B.canonical(value))
        self.assertEqual(self.admit(path, tree, value), value)

    def test_helper_and_nested_local_dependency_changes_reject_artifact(self):
        path, tree, value = self.fixture()
        for relative in ('Sources/Helper/HTTPServer.swift',
                         'ListenerRuntime/Sources/Listener/LoopbackListener.swift',
                         'ListenerRuntime/Package.resolved'):
            source = self.root / 'Packages/TractandaEmbeddings' / relative
            previous = source.read_bytes()
            source.write_bytes(previous + b' changed')
            with self.subTest(path=relative), self.assertRaisesRegex(ValueError, 'execution source is missing or changed'):
                self.admit(path, tree, value)
            source.write_bytes(previous)
        self.assertEqual(self.admit(path, tree, value), value)

    def test_unrelated_app_tests_and_docs_do_not_require_helper_rebuild(self):
        path, tree, value = self.fixture()
        for name in ('Sources/Tractanda/app.swift', 'Tests/app.swift', 'VERSION',
                     'Packages/TractandaEmbeddings/Tests/Test.swift',
                     'Packages/TractandaEmbeddings/ListenerRuntime/Tests/Test.swift',
                     'Packages/TractandaEmbeddings/README.md'):
            self.put(self.root / name, b'unrelated change')
        self.assertEqual(self.admit(path, tree, value), value)

    def test_execution_binding_requires_actual_frozen_compiler_rows(self):
        _, _, value = self.fixture()
        captured = P.rows(self.root, skip=P.SKIP)
        self.assertEqual(P.execution_source(self.root, 'embeddings', captured, runtime_source=self.runtime_source), value['executionSource'])
        for altered in ([row for row in captured if not row['path'].endswith('HTTPServer.swift')],
                        [{**row, 'sha256': 'f' * 64} if row['path'].endswith('HTTPServer.swift') else row
                         for row in captured], captured + [captured[0]]):
            with self.assertRaisesRegex(ValueError, 'actual frozen compiler input receipt'):
                P.execution_source(self.root, 'embeddings', altered, runtime_source=self.runtime_source)

    def test_retained_shared_execution_requires_exact_arch_artifact_and_two_reviewed_closures(self):
        path = 'scripts/produce-linux-payload.py'
        stable = 'Packages/TractandaEmbeddings/Sources/Helper.swift'
        before = [dict(path=stable, sha256='1' * 64, size=1, mode=0o644),
                  dict(path=path, sha256='2' * 64, size=2, mode=0o644)]
        after = [before[0], {**before[1], 'sha256': '3' * 64, 'size': 3}]
        compiler = dict(profile=P.SELECTED_EXECUTION_SOURCE_PROFILE, component='embeddings',
                        files=before, filesSHA256=P.sha(P.B.canonical(before)))
        package = {**compiler, 'files': after, 'filesSHA256': P.sha(P.B.canonical(after))}
        source = dict(runtimeCodeSHA256='a' * 64, executionSHA256='b' * 64, qualificationSHA256='c' * 64)
        artifact = 'd' * 64
        review = dict(componentManifestSHA256=artifact, compilerFilesSHA256=compiler['filesSHA256'],
                      packageFilesSHA256=package['filesSHA256'])
        entry = dict(component='embeddings', platform='linux', arch='x86_64',
                     retainedLinuxArtifact=review, **source)
        value = dict(executionSource=compiler, runtimeSource=source, baseline={'buildOS': P.B.PRIMARY_BUILD_OS})
        with (mock.patch.object(P, 'execution_source', return_value=package) as capture,
              mock.patch.object(P.B.MAC, 'runtime_source_payload', return_value=source),
              mock.patch.object(P.B, 'read_json', return_value={'entries': [entry]})):
            frozen = [dict(path='core-file')]
            P.validate_component_execution(value, 'embeddings', 'amd64', artifact, compiled_files=frozen)
            capture.assert_called_once_with(P.ROOT, 'embeddings', compiled_files=frozen, runtime_source=source)
            for arch, identity in (('arm64', artifact), ('amd64', 'e' * 64)):
                with self.subTest(arch=arch, identity=identity), self.assertRaisesRegex(ValueError, 'execution source'):
                    P.validate_component_execution(value, 'embeddings', arch, identity)
            with self.assertRaisesRegex(ValueError, 'execution source'):
                P.validate_component_execution({**value, 'executionSource': {**compiler, 'filesSHA256': 'e' * 64}},
                                               'embeddings', 'amd64', artifact)
            for unreviewed in (
                [{**after[0], 'sha256': '9' * 64}, after[1]],
                [*after, dict(path=next(path for path in P.RETAINED_ARTIFACT_REVIEW_PATHS if path != after[1]['path']),
                              sha256='f' * 64, size=1, mode=0o644)],
            ):
                capture.return_value = {**package, 'files': unreviewed,
                                        'filesSHA256': P.sha(P.B.canonical(unreviewed))}
                review['packageFilesSHA256'] = capture.return_value['filesSHA256']
                with self.assertRaisesRegex(ValueError, 'execution source'):
                    P.validate_component_execution(value, 'embeddings', 'amd64', artifact)

    def test_poc24_retained_documents_require_exact_review_of_doctags_sdk_changes(self):
        path = 'Packages/TractandaClient/Sources/TractandaClient/'
        original = dict(path=path + 'DoclingPage.swift', sha256='1' * 64, size=1, mode=0o644)
        changed = {**original, 'sha256': '2' * 64, 'size': 2}
        added = {**original, 'path': path + 'DoclingStoredInterpretation.swift', 'sha256': '3' * 64}
        before, after = [original], [changed, added]
        compiler = dict(profile=P.SELECTED_EXECUTION_SOURCE_PROFILE, component='documents',
                        files=before, filesSHA256=P.sha(P.B.canonical(before)))
        package = {**compiler, 'files': after, 'filesSHA256': P.sha(P.B.canonical(after))}
        source = dict(runtimeCodeSHA256='a' * 64, executionSHA256='b' * 64, qualificationSHA256='c' * 64)
        artifact = 'd' * 64
        review = dict(componentManifestSHA256=artifact, compilerFilesSHA256=compiler['filesSHA256'],
                      packageFilesSHA256=package['filesSHA256'])
        entry = dict(component='documents', platform='linux', arch='arm64',
                     retainedLinuxArtifact=review, **source)
        value = dict(executionSource=compiler, runtimeSource=source, baseline={'buildOS': P.B.PRIMARY_BUILD_OS})
        version = self.put(self.root / 'VERSION', b'0.1.0-poc.24\n')
        with (mock.patch.object(P, 'ROOT', self.root),
              mock.patch.object(P, 'execution_source', return_value=package),
              mock.patch.object(P.B.MAC, 'runtime_source_payload', return_value=source),
              mock.patch.object(P.B, 'read_json', return_value={'entries': [entry]})):
            P.validate_component_execution(value, 'documents', 'arm64', artifact)
            review['packageFilesSHA256'] = 'f' * 64
            with self.assertRaisesRegex(ValueError, 'execution source'):
                P.validate_component_execution(value, 'documents', 'arm64', artifact)
            review['packageFilesSHA256'] = package['filesSHA256']
            version.write_bytes(b'0.1.0-poc.25\n')
            with self.assertRaisesRegex(ValueError, 'execution source'):
                P.validate_component_execution(value, 'documents', 'arm64', artifact)

            # A changed .25 native converter needs its actual compiler closure;
            # providing a matching retained-artifact tuple cannot widen the older SDK bridge.
            worker = dict(original, path='Packages/TractandaDocuments/Sources/DoclingRaster/NativeWorkerProtocol.swift')
            old_worker = [worker]
            new_worker = [dict(worker, sha256='4' * 64)]
            preceding = {**compiler, 'files': old_worker, 'filesSHA256': P.sha(P.B.canonical(old_worker))}
            compiled = {**package, 'files': new_worker, 'filesSHA256': P.sha(P.B.canonical(new_worker))}
            review.update(compilerFilesSHA256=preceding['filesSHA256'],
                          packageFilesSHA256=compiled['filesSHA256'])
            with mock.patch.object(P, 'execution_source', return_value=compiled):
                with self.assertRaisesRegex(ValueError, 'execution source'):
                    P.validate_component_execution(dict(value, executionSource=preceding),
                                                   'documents', 'arm64', artifact)
                P.validate_component_execution(dict(value, executionSource=compiled),
                                               'documents', 'arm64', artifact)

    def test_poc25_embedding_reuse_accepts_only_the_reviewed_stamp_transition(self):
        helper = dict(path='Packages/TractandaEmbeddings/Sources/Helper.swift', sha256='1' * 64,
                      size=1, mode=0o644)
        producer = dict(helper, path='scripts/produce-linux-payload.py', sha256='2' * 64)
        stamp = dict(helper, path=P.DOC_IDENTITY_STAMP_PATH, sha256=P.DOC_IDENTITY_STAMP_BEFORE)
        before = [helper, producer, stamp]
        after = [helper, dict(producer, sha256='3' * 64), dict(stamp, sha256=P.DOC_IDENTITY_STAMP_AFTER)]
        runtime = dict(runtimeCodeSHA256='a' * 64, executionSHA256='b' * 64, qualificationSHA256='c' * 64)
        version_file = self.put(self.root / 'VERSION', b'0.1.0-poc.25\n')

        def verify(arch, artifact, role='embeddings', original=before, replacement=after, version='0.1.0-poc.25'):
            version_file.write_text(version + '\n')
            compiler = dict(profile=P.SELECTED_EXECUTION_SOURCE_PROFILE, component=role,
                            files=original, filesSHA256=P.sha(P.B.canonical(original)))
            package = dict(compiler, files=replacement, filesSHA256=P.sha(P.B.canonical(replacement)))
            review = dict(componentManifestSHA256=artifact, compilerFilesSHA256=compiler['filesSHA256'],
                          packageFilesSHA256=package['filesSHA256'])
            entry = dict(component=role, platform='linux', arch=P.B.ARCH[arch][0],
                         retainedLinuxArtifact=review, **runtime)
            value = dict(executionSource=compiler, runtimeSource=runtime, baseline={'buildOS': P.B.PRIMARY_BUILD_OS})
            with (mock.patch.object(P, 'ROOT', self.root),
                  mock.patch.object(P, 'execution_source', return_value=package),
                  mock.patch.object(P.B.MAC, 'runtime_source_payload', return_value=runtime),
                  mock.patch.object(P.B, 'read_json', return_value={'entries': [entry]})):
                P.validate_component_execution(value, role, arch, artifact)

        for arch, artifact in P.POC25_RETAINED_EMBEDDINGS.items():
            verify(arch, artifact)
            for name, changes in (
                ('version', dict(version='0.1.0-poc.26')),
                ('role', dict(role='documents')),
                ('predecessor', dict(original=[helper, producer, dict(stamp, sha256='4' * 64)])),
                ('replacement', dict(replacement=[*after[:2], dict(stamp, sha256='4' * 64)])),
                ('embedding source', dict(replacement=[dict(helper, sha256='4' * 64), *after[1:]])),
            ):
                with self.subTest(arch=arch, name=name), self.assertRaisesRegex(ValueError, 'execution source'):
                    verify(arch, artifact, **changes)
        with self.assertRaisesRegex(ValueError, 'execution source'):
            verify('amd64', P.POC25_RETAINED_EMBEDDINGS['arm64'])
        with self.assertRaisesRegex(ValueError, 'execution source'):
            verify('amd64', 'e' * 64)

    def test_poc25_embedding_recipe_reuse_is_limited_to_the_exact_document_branch_edit(self):
        version_file = self.put(self.root / 'VERSION', b'0.1.0-poc.25\n')
        original = dict(path=P.KALI_PREPARATION_PATH, sha256=P.KALI_PREPARATION_BEFORE)
        with mock.patch.object(P, 'ROOT', self.root):
            for arch, artifact in P.POC25_RETAINED_EMBEDDINGS.items():
                self.assertTrue(P.component_recipe_matches(
                    original, P.KALI_PREPARATION_AFTER, 'embeddings', arch, artifact))
                for commitment, current, role, provided in (
                    (dict(original, sha256='d' * 64), P.KALI_PREPARATION_AFTER, 'embeddings', artifact),
                    (original, 'e' * 64, 'embeddings', artifact),
                    (original, P.KALI_PREPARATION_AFTER, 'documents', artifact),
                    (original, P.KALI_PREPARATION_AFTER, 'embeddings', 'e' * 64),
                    (dict(original, path='scripts/build-linux-ml-component.py'),
                     P.KALI_PREPARATION_AFTER, 'embeddings', artifact),
                ):
                    self.assertFalse(P.component_recipe_matches(commitment, current, role, arch, provided))
            version_file.write_text('0.1.0-poc.26\n')
            self.assertFalse(P.component_recipe_matches(
                original, P.KALI_PREPARATION_AFTER, 'embeddings', 'amd64',
                P.POC25_RETAINED_EMBEDDINGS['amd64']))
            self.assertTrue(P.component_recipe_matches(
                original, P.KALI_PREPARATION_BEFORE, 'documents', 'amd64', 'e' * 64))

    def test_local_package_dynamic_escape_and_link_fail_closed(self):
        self.fixture()
        package = self.root / 'Packages/TractandaEmbeddings'
        for manifest in (b'.package(path: variable)', b'.package(path: "../../outside")',
                         b'.package(path: "ListenerRuntime", other: true)', b'.package(path: compute())',
                         b'.package /* hidden local dependency */ (path: "ListenerRuntime")'):
            self.put(package / 'Package.swift', manifest)
            with self.subTest(manifest=manifest), self.assertRaises(ValueError):
                P.execution_source(self.root, 'embeddings', runtime_source=self.runtime_source)
        self.put(package / 'Package.swift', b'.package(path: "Alias")')
        (package / 'Alias').symlink_to(package / 'ListenerRuntime')
        with self.assertRaisesRegex(ValueError, 'escapes the real repository'):
            P.execution_source(self.root, 'embeddings', runtime_source=self.runtime_source)

    def test_unadmitted_stops_before_heavy_or_environment_work(self):
        registry = P.B.read_json(P.REGISTRY)
        registry['baselines'][P.B.PRIMARY_BUILD_OS]['amd64'] = dict.fromkeys(P.COMPONENTS)
        path = self.put(self.root / 'registry.json', json.dumps(registry).encode())
        with mock.patch.object(P, 'REGISTRY', path), \
                mock.patch.object(P.B, 'native_baseline') as native, \
                mock.patch.object(P, 'source_rows') as source, mock.patch.object(P, 'build_environment') as env:
            with self.assertRaisesRegex(ValueError, 'Unadmitted kali-rolling amd64 components: embeddings, documents'):
                P.produce(argparse.Namespace(arch='amd64', build_os=P.B.PRIMARY_BUILD_OS))
            native.assert_not_called()
            source.assert_not_called()
            env.assert_not_called()
        self.assertEqual(list(self.root.iterdir()), [path])
        self.assertTrue(all(P.registry('amd64', P.B.DEBIAN_BUILD_OS).values()))

    def test_registry_rejects_unknown_component_or_nonhash(self):
        value = P.B.read_json(P.REGISTRY)
        value['baselines'][P.B.PRIMARY_BUILD_OS]['arm64'] = dict.fromkeys(P.COMPONENTS)
        path = self.put(self.root / 'registry.json', json.dumps(value).encode())
        with mock.patch.object(P, 'REGISTRY', path):
            self.assertEqual(P.registry('arm64'), {'embeddings': None, 'documents': None})
            value['baselines'][P.B.PRIMARY_BUILD_OS]['arm64']['documents'] = 'd' * 64
            path.write_text(json.dumps(value))
            self.assertEqual(P.registry('arm64'), {'embeddings': None, 'documents': 'd' * 64})
            value['baselines'][P.B.PRIMARY_BUILD_OS]['arm64']['documents'] = 'approved'
            path.write_text(json.dumps(value))
            with self.assertRaisesRegex(ValueError, 'reviewed normalized'):
                P.registry('arm64')

    def test_component_commitment_cannot_cross_build_baselines(self):
        path, tree, value = self.fixture()
        with self.assertRaisesRegex(ValueError, 'mismatched'):
            P.component(path, tree, 'embeddings', 'amd64', P.sha(P.B.canonical(value)), P.B.PRIMARY_BUILD_OS)

    def test_layout17_helper_and_sources_are_versioned_sealed_inputs(self):
        self.assertIn('tractanda-layout17', P.core_products('0.1.0-poc.17'))
        self.assertIn('tractanda-layout17', P.core_products('0.1.0-poc.17.1'))
        self.assertNotIn('tractanda-layout17', P.core_products('0.1.0-poc.17.2'))
        self.assertNotIn('tractanda-layout17', P.core_products('0.1.0-poc.18'))
        self.assertIn('Tools', P.SOURCE_ROOTS)
        self.put(self.root / 'Tools/Layout17Bridge/main.swift', b'first')
        initial = P.rows(self.root, skip=P.SKIP)
        self.put(self.root / 'Tools/Layout17Bridge/main.swift', b'changed')
        self.assertNotEqual(initial, P.rows(self.root, skip=P.SKIP))

    def test_dirty_and_custom_path_sources_are_bound_and_cache_excluded(self):
        self.put(self.root / 'Sources/untracked.swift')
        self.put(self.root / 'scripts/development/first-source-conversion/custom.swift')
        self.put(self.root / 'Packages/P/.build/cache')
        result = P.rows(self.root, skip=P.SKIP)
        self.assertEqual([v['path'] for v in result], [
            'Sources/untracked.swift', 'scripts/development/first-source-conversion/custom.swift'])
        self.put(self.root / 'Sources/untracked.swift', b'changed')
        self.assertNotEqual(result, P.rows(self.root, skip=P.SKIP))

    def test_tree_rejects_links_modes_collisions_and_byte_bound(self):
        target = self.put(self.root / 'real')
        (self.root / 'alias').symlink_to(target)
        with self.assertRaisesRegex(ValueError, 'links/special'):
            P.rows(self.root)
        (self.root / 'alias').unlink()
        with self.assertRaisesRegex(ValueError, 'logical byte'):
            P.rows(self.root, maximum=1)
        target.chmod(0o666)
        with self.assertRaisesRegex(ValueError, 'protected mode'):
            P.rows(self.root)
        target.chmod(0o644)
        # This host folds case at filesystem creation. Inject two distinct directory
        # entries with the same shared normalization instead of relying on that host behavior.
        self.put(self.root / 'alias-name')
        with mock.patch.object(P.unicodedata, 'normalize', side_effect=lambda form, name: 'real' if name == 'alias-name' else name):
            with self.assertRaisesRegex(ValueError, 'collide'):
                P.rows(self.root)

    def test_compiler_storage_accepts_and_accounts_only_contained_scratch_links(self):
        with mock.patch.object(P.B, 'capacity'):
            root = self.root / 'work'
            for name in ('modules', 'scratch', 'cache', 'source', 'payload'):
                (root / name).mkdir(parents=True, exist_ok=True)
            data = self.put(root / 'modules/object.o', b'object')
            (root / 'modules/object.o.lock').symlink_to(root / 'modules/disappearing-lock')
            used = P.build_storage(root, 1024**2)
            self.assertGreaterEqual(used, data.stat().st_blocks * 512)
            with self.assertRaisesRegex(ValueError, 'allocation'):
                P.build_storage(root, 1)

    def test_compiler_storage_accepts_disappearing_temporary_directory(self):
        root = (self.root / 'work').resolve()
        transient = (root / 'tmp/TemporaryDirectory.fixture', root / 'scratch/checkouts/swift-nio-http2')
        for path in transient:
            path.mkdir(parents=True)
        data = self.put(root / 'source/input', b'input')
        original_scandir = os.scandir

        def scan(path):
            candidate = Path(path)
            if candidate in transient:
                candidate.rmdir()
            return original_scandir(path)

        with mock.patch.object(P.B, 'capacity'), mock.patch.object(P.os, 'scandir', side_effect=scan):
            used = P.build_storage(root, 1024**2)
        self.assertGreaterEqual(used, data.stat().st_blocks * 512)
        self.assertFalse(any(path.exists() for path in transient))

    def test_compiler_storage_rejects_other_walk_errors(self):
        root = (self.root / 'work').resolve()
        root.mkdir()
        failures = (
            PermissionError(errno.EACCES, 'denied', str(root / 'tmp/child')),
            OSError(errno.EIO, 'I/O failure', str(root / 'tmp/child')),
            FileNotFoundError(errno.ENOENT, 'missing'),
            FileNotFoundError(errno.ENOENT, 'missing', str(root / 'source/child')),
            FileNotFoundError(errno.ENOENT, 'missing', str(root / 'payload/child')),
            FileNotFoundError(errno.ENOENT, 'missing', str(root / 'tmp/../source/child')),
            FileNotFoundError(errno.ENOENT, 'missing', str(root / 'tmp')),
            FileNotFoundError(errno.ENOENT, 'missing', str(root)),
            FileNotFoundError(errno.ENOENT, 'missing', str(self.root / 'outside')),
        )
        for failure in failures:
            with self.subTest(filename=failure.filename, error=type(failure).__name__):
                def walk(*args, **kwargs):
                    kwargs['onerror'](failure)
                    return iter(())

                with mock.patch.object(P.B, 'capacity'), mock.patch.object(P.os, 'walk', side_effect=walk):
                    with self.assertRaises(type(failure)):
                        P.build_storage(root, 1024**2)

    def test_compiler_storage_rejects_escape_cross_subtree_source_and_special_entries(self):
        with mock.patch.object(P.B, 'capacity'):
            root = self.root / 'work'
            for name in ('modules', 'scratch', 'cache', 'source', 'payload'):
                (root / name).mkdir(parents=True, exist_ok=True)
            link = root / 'modules/lock'
            for target in (Path('/etc/passwd'), root / 'scratch/foreign-target'):
                link.symlink_to(target)
                with self.assertRaisesRegex(ValueError, 'escapes'):
                    P.build_storage(root, 1024**2)
                link.unlink()
            source_link = root / 'source/link'
            source_link.symlink_to(root / 'source/target')
            with self.assertRaisesRegex(ValueError, 'escapes'):
                P.build_storage(root, 1024**2)
            with self.assertRaisesRegex(ValueError, 'links/special'):
                P.rows(root, roots=('source',))
            source_link.unlink()
            payload_link = root / 'payload/link'
            payload_link.symlink_to(root / 'payload/target')
            with self.assertRaisesRegex(ValueError, 'unsafe type'):
                P.B.owned_storage(root / 'payload', 1024**2)
            payload_link.unlink()
            os.mkfifo(root / 'modules/pipe')
            with self.assertRaisesRegex(ValueError, 'file type'):
                P.build_storage(root, 1024**2)

    def test_child_uses_only_explicit_build_guard_and_keeps_default_policy(self):
        work = self.root / 'work'
        for name in ('modules', 'scratch', 'cache', 'source'):
            (work / name).mkdir(parents=True, exist_ok=True)
        (work / 'modules/compiler.lock').symlink_to(work / 'modules/lock-target')
        original = P.B.owned_storage
        process = mock.Mock(pid=999999, poll=mock.Mock(return_value=0), wait=mock.Mock(return_value=0))
        build_guard = mock.Mock(wraps=P.build_storage)
        with mock.patch.object(P.B, 'capacity'), mock.patch.object(P.subprocess, 'Popen', return_value=process), \
                mock.patch.object(P.os, 'killpg'):
            P.child(['/bin/true'], work, {}, 1024**2, storage_guard=build_guard)
        self.assertGreaterEqual(build_guard.call_count, 2)
        self.assertIs(P.B.owned_storage, original)
        failed_process = mock.Mock(pid=999998, poll=mock.Mock(return_value=0), wait=mock.Mock(return_value=1))
        with mock.patch.object(P.B, 'capacity'), mock.patch.object(P.subprocess, 'Popen', return_value=failed_process), \
                mock.patch.object(P.os, 'killpg'):
            with self.assertRaisesRegex(ValueError, 'Build command failed'):
                P.child(['/bin/false'], work, {}, 1024**2, storage_guard=P.build_storage)
        self.assertIs(P.B.owned_storage, original)
        with mock.patch.object(P.B, 'capacity'), mock.patch.object(P.subprocess, 'Popen') as launch:
            with self.assertRaisesRegex(ValueError, 'unsafe type'):
                P.child(['/bin/true'], work, {}, 1024**2)
            launch.assert_not_called()
        self.assertIs(P.B.owned_storage, original)

    def test_component_reordered_json_uses_stable_normalized_hash(self):
        path, tree, value = self.fixture()
        path.write_text(json.dumps(dict(reversed(list(value.items()))), indent=4))
        self.assertEqual(self.admit(path, tree, value), value)

    def test_component_changed_bytes_missing_notice_and_unknown_field_refuse(self):
        path, tree, value = self.fixture()
        self.put(tree / 'bin/tractanda-embeddings', b'other', 0o755)
        with self.assertRaisesRegex(ValueError, 'entire reviewed'):
            self.admit(path, tree, value)
        value['files'] = P.rows(tree)
        value['runtimeNotices'] = ['licenses/missing']
        path.write_bytes(P.B.canonical(value))
        with self.assertRaisesRegex(ValueError, 'roots/notices'):
            self.admit(path, tree, value)
        value['runtimeNotices'] = ['licenses/runtime/LICENSE']
        value['diagnosticPID'] = 123
        path.write_bytes(P.B.canonical(value))
        with self.assertRaisesRegex(ValueError, 'Unapproved'):
            self.admit(path, tree, value)

    def test_component_recipe_source_and_architecture_are_required(self):
        path, tree, value = self.fixture()
        self.put(self.root / 'scripts/component.py', b'new recipe')
        with self.assertRaisesRegex(ValueError, 'recipe/patch is missing or changed'):
            self.admit(path, tree, value)
        with self.assertRaisesRegex(ValueError, 'Unapproved'):
            P.component(path, tree, 'embeddings', 'arm64', P.sha(P.B.canonical(value)))

    def test_component_models_cannot_override_separate_pinned_model_inputs(self):
        path, tree, value = self.fixture()
        self.put(tree / 'models/foreign.bin')
        value['files'] = P.rows(tree)
        path.write_bytes(P.B.canonical(value))
        with self.assertRaisesRegex(ValueError, 'without core/public/model'):
            self.admit(path, tree, value)

    def test_component_duplicate_json_key_is_rejected(self):
        path, tree, value = self.fixture()
        path.write_text('{"component":"documents",' + P.B.canonical(value).decode()[1:])
        with self.assertRaisesRegex(ValueError, 'Duplicate JSON key'):
            self.admit(path, tree, value)

    def test_merge_shared_runtime_accepts_only_identical_bytes_and_modes(self):
        source, destination = self.root / 'input', self.root / 'output'
        self.put(source / 'lib/libswiftCore.so')
        destination.mkdir()
        entries = P.rows(source)
        P.merge_files(source, destination, entries, 1024**2)
        P.merge_files(source, destination, entries, 1024**2)
        (destination / 'lib/libswiftCore.so').chmod(0o755)
        with self.assertRaisesRegex(ValueError, 'Conflicting final'):
            P.merge_files(source, destination, entries, 1024**2)

    def test_clean_environment_drops_host_flags_and_loader_injection(self):
        with mock.patch.dict(os.environ, {'CFLAGS': '-march=native', 'LD_PRELOAD': 'evil.so', 'SWIFT_EXEC': 'evil'}):
            environment = P.controlled_environment(self.root, Path('/opt/swift/usr/bin'))
        self.assertEqual(environment['GIT_ALLOW_PROTOCOL'], 'file')
        self.assertEqual(environment['GIT_CONFIG_GLOBAL'], '/dev/null')
        self.assertFalse({'CFLAGS', 'LD_PRELOAD', 'SWIFT_EXEC'} & environment.keys())

    def test_fixed_flags_include_native_driver_and_declared_thread_budget(self):
        for arch in P.B.ARCH:
            self.assertEqual(P.core_build_flags(arch), ['-march=' + P.B.ARCH[arch][2], '-target-cpu', 'generic',
                                                       '--build-system', 'native', '-num-threads', '4'])
            P.B.global_isa_flags(P.core_build_flags(arch), arch)
        with self.assertRaisesRegex(ValueError, 'baseline'):
            P.B.global_isa_flags(['-march=native', '-num-threads', '4'], 'amd64')

    def test_fast_child_still_checks_final_storage_and_reaps(self):
        (self.root / 'source').mkdir()
        process = mock.Mock(pid=999999, poll=mock.Mock(return_value=0), wait=mock.Mock(return_value=0))
        with mock.patch.object(P.subprocess, 'Popen', return_value=process), \
                mock.patch.object(P.os, 'killpg'), mock.patch.object(P.B, 'owned_storage', side_effect=[0, ValueError('final reserve')]) as storage:
            with self.assertRaisesRegex(ValueError, 'final reserve'):
                P.child(['/bin/true'], self.root, {}, 1024**2)
        self.assertEqual(storage.call_count, 2)
        process.wait.assert_called()
        self.assertEqual(P.B.read_json(self.root / 'operation.json')['state'], 'failed')

    def test_offline_mirrors_require_exact_locked_set(self):
        self.put(self.root / 'Package.resolved', json.dumps({'pins': [{'identity': 'x'}]}).encode())
        mirrors = self.put(self.root / 'mirrors.json', b'{}')
        with self.assertRaisesRegex(ValueError, 'exactly the frozen'):
            P.mirrored_pins(self.root, mirrors)

    def test_offline_mirror_object_validation_and_locked_tag_are_required(self):
        revision = 'a' * 40
        pin = {'identity': 'x', 'location': 'https://example.invalid/x.git',
               'state': {'revision': revision, 'version': '1.0.0'}}
        self.put(self.root / 'Package.resolved', json.dumps({'pins': [pin]}).encode())
        mirror = self.root / 'mirror.git'
        mirror.mkdir()
        contract = self.put(self.root / 'mirrors.json', json.dumps({'x': str(mirror)}).encode())
        def run(command, **kwargs):
            return '' if 'fsck' in command else revision + '\n'
        with mock.patch.object(P.B, 'run', side_effect=run) as checked:
            result = P.mirrored_pins(self.root, contract)
        self.assertEqual(result['object'], [{'original': pin['location'], 'mirror': mirror.as_uri()}])
        self.assertTrue(any('fsck' in call.args[0] and '--strict' in call.args[0] and call.kwargs == {'timeout_seconds': None}
                            for call in checked.call_args_list))
        with mock.patch.object(P.B, 'run', side_effect=ValueError('corrupt object')):
            with self.assertRaisesRegex(ValueError, 'corrupt object'):
                P.mirrored_pins(self.root, contract)

    def test_offline_mirror_map_covers_both_transitive_github_lock_spellings(self):
        revision = 'a' * 40
        location = 'https://github.com/apple/swift-system'
        runtime = 'https://github.com/cubiculum-ai/vmlx-swift.git'
        dependency = {'identity': 'swift-system', 'kind': 'remoteSourceControl',
                      'state': {'revision': revision, 'version': '1.8.1'}}
        runtime_pin = {'identity': 'vmlx-swift', 'kind': 'remoteSourceControl', 'location': runtime,
                       'state': {'revision': revision, 'branch': 'shared'}}
        system_mirror, runtime_mirror = self.root / 'swift-system.git', self.root / 'vmlx-swift.git'
        for directory in (system_mirror, runtime_mirror):
            directory.mkdir()
        contract = self.put(self.root / 'mirrors.json', json.dumps({
            'swift-system': str(system_mirror), 'vmlx-swift': str(runtime_mirror)}).encode())
        for original in (location, location + '.git'):
            with self.subTest(original=original):
                raw = json.dumps({'pins': [{**dependency, 'location': original}, runtime_pin]}).encode()
                lock = self.put(self.root / 'Package.resolved', raw)
                with mock.patch.object(P.B, 'run', side_effect=lambda command, **kwargs: '' if 'fsck' in command else revision):
                    config = P.mirrored_pins(self.root, contract)
                lookup = {row['original']: row['mirror'] for row in config['object']}
                rewritten = location if original.endswith('.git') else location + '.git'
                self.assertEqual(lookup[original], system_mirror.as_uri())
                self.assertEqual(lookup[rewritten], system_mirror.as_uri())
                self.assertEqual(lookup[runtime], runtime_mirror.as_uri())
                self.assertNotIn(runtime.removesuffix('.git'), lookup)
                self.assertEqual(lock.read_bytes(), raw)

    def test_offline_mirror_map_refuses_conflicting_alias_owners(self):
        revision = 'a' * 40
        location = 'https://github.com/example-org/example-repo'
        common = {'kind': 'remoteSourceControl', 'state': {'revision': revision}}
        pins = [{**common, 'identity': 'one', 'location': location},
                {**common, 'identity': 'two', 'location': location + '.git'}]
        self.put(self.root / 'Package.resolved', json.dumps({'pins': pins}).encode())
        mirrors = {name: self.root / (name + '.git') for name in ('one', 'two')}
        for directory in mirrors.values():
            directory.mkdir()
        contract = self.put(self.root / 'mirrors.json', json.dumps({name: str(path) for name, path in mirrors.items()}).encode())
        with mock.patch.object(P.B, 'run', side_effect=lambda command, **kwargs: '' if 'fsck' in command else revision):
            with self.assertRaisesRegex(ValueError, 'aliases refer to different'):
                P.mirrored_pins(self.root, contract)

    def test_swift_reported_product_directory_is_confined_and_actual(self):
        (self.root / 'scratch').mkdir()
        reported = self.root / 'scratch/out/Products/Release-linux-x86_64'
        reported.mkdir(parents=True)
        self.assertEqual(P.reported_bin_directory(str(reported) + '\n', self.root), reported.resolve())
        outside = self.root / 'elsewhere'
        outside.mkdir()
        for output in (str(outside), 'relative/path', str(reported) + '\nextra'):
            with self.subTest(output=output), self.assertRaises(ValueError):
                P.reported_bin_directory(output, self.root)

    def test_build_and_show_bin_path_use_identical_native_arguments(self):
        (self.root / 'scratch').mkdir()
        output = self.root / 'scratch/out/Products/Release-linux-x86_64'
        output.mkdir(parents=True)
        with mock.patch.object(P, 'child', side_effect=[None, str(output) + '\n']) as child:
            actual = P.build_core_product('/opt/swift/usr/bin/swift', ['--package-path', '/owned/source'],
                                          'amd64', 'tractanda', self.root, {}, 1024**2)
        build_call, discovery_call = child.call_args_list
        self.assertEqual(discovery_call.args[0], [*build_call.args[0], '--show-bin-path'])
        self.assertTrue(discovery_call.kwargs['capture'])
        self.assertIs(discovery_call.kwargs['storage_guard'], P.build_storage)
        self.assertEqual(actual, output.resolve())
        command = build_call.args[0]
        self.assertEqual(command[command.index('--build-system') + 1], 'native')
        self.assertEqual(command[command.index('-c') + 1], 'release')
        self.assertEqual(command[command.index('-j') + 1], '1')
        forwarded = [command[i+1] for i, value in enumerate(command[:-1]) if value == '-Xswiftc']
        self.assertEqual(forwarded, ['-target-cpu', 'generic', '-num-threads', '4'])
        self.assertIn('--disable-index-store', command)

    def test_existing_descriptor_default_and_injected_runner_keep_exact_validation(self):
        model = self.root / 'model'
        weight = self.put(model / 'model.safetensors', b'tiny-fixture-only')
        pinned_assets = {'files': [{'path': 'model.safetensors', 'size': weight.stat().st_size,
                                    'sha256': P.B.digest(weight)}]}
        profile = {'alias': 'tractanda-granite-embedding-311m-multilingual-r2-vmlx-fp32-44399559',
                   'modelRevision': P.MODELS['embeddings'], 'vmlxRevision': P.RUNTIME, 'dimensions': 768,
                   'pooling': 'cls', 'normalization': 'l2', 'revision': 'fixture-profile',
                   'assets': {'model.safetensors': P.B.digest(weight)}}
        host = self.root / 'tractanda-embeddings'
        catalogs = {'granite-embedding-311m-multilingual-r2': pinned_assets,
                    'granite-docling-258m-mlx': {'files': []}}
        with mock.patch.object(P.B.MAC, 'model_artifacts', return_value=catalogs), \
                mock.patch.object(P.B.MAC, 'run', return_value=json.dumps(profile)) as default:
            descriptor = P.B.MAC.embedding_descriptor(host, model)
            default.assert_called_once_with(str(host), '--describe')
        runner = mock.Mock(return_value=json.dumps(profile))
        with mock.patch.object(P.B.MAC, 'model_artifacts', return_value=catalogs), \
                mock.patch.object(P.B.MAC, 'run', side_effect=AssertionError('default runner must not execute')):
            self.assertEqual(P.B.MAC.embedding_descriptor(host, model, runner=runner), descriptor)
        runner.assert_called_once_with(str(host), '--describe')
        self.put(weight, b'changed')
        with mock.patch.object(P.B.MAC, 'model_artifacts', return_value=catalogs), \
                self.assertRaisesRegex(ValueError, 'Offline model snapshot'):
            P.B.MAC.embedding_descriptor(host, model, runner=runner)
        profile['dimensions'] = 1024
        runner.return_value = json.dumps(profile)
        with mock.patch.object(P.B.MAC, 'model_artifacts', return_value=catalogs), \
                self.assertRaisesRegex(ValueError, 'bundled Granite profile'):
            P.B.MAC.embedding_descriptor(host, model, runner=runner)

    def test_d3_handoff_forwards_same_probe_runner_through_both_levels(self):
        payload = self.root / 'payload'
        payload.mkdir()
        spec = self.put(self.root / 'spec.json', b'{}')
        runner = mock.Mock(side_effect=ValueError('controlled probe sentinel'))
        with mock.patch.object(P.B, 'native_baseline'), mock.patch.object(P.B, 'validate_spec'), \
                mock.patch.object(P.B, 'inventory', return_value=[]), mock.patch.object(P.B, 'public_assets'), \
                mock.patch.object(P.B, 'runtime_closure'), \
                mock.patch.object(P.B, 'full_components', side_effect=ValueError('handoff sentinel')) as components:
            with self.assertRaisesRegex(ValueError, 'handoff sentinel'):
                P.B.assemble(payload, spec, self.root / 'bundle', 'amd64', 1024**2, embedding_runner=runner)
        self.assertIs(components.call_args.kwargs['embedding_runner'], runner)
        web_rows = [{'path': 'bin/Tractanda_TractandaWeb.resources/fixture'}]
        with mock.patch.object(P.B.MAC, 'embedding_descriptor',
                               side_effect=lambda host, model, runner=None, **kwargs: runner(str(host), '--describe')):
            with self.assertRaisesRegex(ValueError, 'controlled probe sentinel'):
                P.B.full_components(payload, {}, web_rows, embedding_runner=runner)
        runner.assert_called_once_with(str(payload / 'bin/tractanda-embeddings'), '--describe')

    def test_probe_runner_is_fixed_bounded_and_uses_controlled_environment(self):
        environment = P.controlled_environment(self.root, Path(sys.executable).parent)
        runner = P.descriptor_runner(self.root, environment, 1024**2)
        with mock.patch.object(P, 'child', return_value='{}') as child:
            self.assertEqual(runner('/fixture/tractanda-embeddings', '--describe'), '{}')
        child.assert_called_once_with(('/fixture/tractanda-embeddings', '--describe'), self.root,
                                      environment, 1024**2, timeout=60, capture=True)
        with self.assertRaisesRegex(ValueError, 'fixed embedding descriptor'):
            runner('/fixture/other', '--describe')

    def synthetic_probe(self, body):
        (self.root / 'source').mkdir(exist_ok=True)
        host = self.put(self.root / 'tractanda-embeddings',
                        ('#!' + sys.executable + '\n' + body).encode(), 0o755)
        return host, P.controlled_environment(self.root, Path(sys.executable).parent)

    def test_synthetic_probe_captures_bounded_stdout_separately_and_cleans(self):
        host, environment = self.synthetic_probe('import os,json,sys\nsys.stderr.write("diagnostic only\\n")\n'
            'print(json.dumps({"loader":os.environ.get("LD_PRELOAD"),"cflags":os.environ.get("CFLAGS")}))\n')
        with mock.patch.dict(os.environ, {'LD_PRELOAD': 'untrusted.so', 'CFLAGS': '-march=native'}):
            result = P.descriptor_runner(self.root, environment, 1024**2)(str(host), '--describe')
        self.assertEqual(json.loads(result), {'loader': None, 'cflags': None})
        self.assertEqual((self.root / 'build.log').read_text(), 'diagnostic only\n')
        self.assertFalse((self.root / 'probe-output.json').exists())
        self.assertEqual(P.B.read_json(self.root / 'operation.json')['state'], 'completed')

    def test_synthetic_probe_timeout_exit_and_oversize_reap_and_remove_partial_output(self):
        scenarios = [('import time\ntime.sleep(10)\n', 0.05, 'time bound'),
                     ('import sys\nprint("partial")\nsys.exit(7)\n', 5, 'exit 7'),
                     ('import os\nos.write(1,b"x"*' + str(P.PROBE_BYTES + 1) + ')\n', 5, 'output bound')]
        real_popen = P.subprocess.Popen
        for body, timeout, message in scenarios:
            with self.subTest(message=message):
                host, environment = self.synthetic_probe(body)
                processes = []
                def launch(*args, **kwargs):
                    process = real_popen(*args, **kwargs)
                    processes.append(process)
                    return process
                with mock.patch.object(P.subprocess, 'Popen', side_effect=launch):
                    with self.assertRaisesRegex(ValueError, message):
                        P.child([host, '--describe'], self.root, environment, 1024**2, timeout=timeout, capture=True)
                self.assertEqual(len(processes), 1)
                self.assertIsNotNone(processes[0].returncode)
                with self.assertRaises(ProcessLookupError):
                    os.kill(processes[0].pid, 0)
                self.assertFalse((self.root / 'probe-output.json').exists())
                self.assertEqual(P.B.read_json(self.root / 'operation.json')['state'], 'failed')

    def test_probe_refuses_existing_capture_without_deleting_it_or_starting_child(self):
        (self.root / 'source').mkdir()
        existing = self.put(self.root / 'probe-output.json', b'retained-existing-bytes')
        with mock.patch.object(P.subprocess, 'Popen') as launch:
            with self.assertRaises(FileExistsError):
                P.child(['/fixture/tractanda-embeddings', '--describe'], self.root, {}, 1024**2, capture=True)
        launch.assert_not_called()
        self.assertEqual(existing.read_bytes(), b'retained-existing-bytes')


class GenerousBuildTimeoutTests(unittest.TestCase):
    def test_configurable_budget_is_finite_and_addressable(self):
        self.assertEqual(P.DEFAULT_BUILD_TIMEOUT_SECONDS, 86400)
        for value in (1, 90000, '604800'):
            self.assertEqual(P.timeout_seconds(value), float(value))
        for value in (True, False, 0, -1, float('inf'), float('nan'), 'invalid', 2**31):
            with self.subTest(value=value), self.assertRaises(argparse.ArgumentTypeError):
                P.timeout_seconds(value)

    def test_configured_budget_reaches_build_and_discovery(self):
        with tempfile.TemporaryDirectory() as folder:
            work = Path(folder); output = work / 'scratch/bin'; output.mkdir(parents=True)
            with mock.patch.object(P, 'child', side_effect=[None, str(output) + '\n']) as child:
                P.build_core_product('/usr/bin/swift', [], 'amd64', 'tractanda', work, {}, 2**30, timeout=604800)
            self.assertEqual([call.kwargs['timeout'] for call in child.call_args_list], [604800, 604800])

    def test_invalid_budget_is_rejected_before_guard_or_process(self):
        with mock.patch.object(P.B, 'owned_storage') as guard, mock.patch.object(P.subprocess, 'Popen') as process:
            with self.assertRaises(argparse.ArgumentTypeError):
                P.child([], Path('/not-used'), {}, 1, timeout=float('nan'))
        guard.assert_not_called(); process.assert_not_called()


class ModelModeProjectionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='tractanda-model-projection-')
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        self.runtime_source = dict(schema=V.SCHEMA, mode='local', repository='local-shared',
                                   path='/canonical/shared/vmlx-swift', stacks=[],
                                   revision='a' * 40, tree='b' * 40, runtimeCodeSHA256='9' * 64,
                                   submodules=[{'path': 'Source/Cmlx/mlx', 'revision': 'c' * 40}],
                                   behaviorSources=[{'path': name, 'sha256': 'd' * 64} for name in
                                                    ('Libraries/MLXVLM/Models/Idefics3.swift',
                                                     'Libraries/MLXLMCommon/SwitchLayers.swift')])
        self.runtime_source['receiptSHA256'] = P.sha(V.canonical(self.runtime_source))

    def test_private_input_stays_private_and_package_tree_is_readable(self):
        source = self.root / 'private-model'
        nested = source / 'nested'
        nested.mkdir(parents=True, mode=0o700)
        model = nested / 'weights.bin'
        model.write_bytes(b'tiny private model fixture')
        model.chmod(0o600)
        nested.chmod(0o700)
        source.chmod(0o700)

        entries = P.rows(source)
        source_before = {
            path: (path.lstat().st_ino, path.lstat().st_ctime_ns, path.lstat().st_mode,
                   path.read_bytes() if path.is_file() else None)
            for path in (source, nested, model)
        }
        receipt = P.merge_model_files(source, self.root / 'payload-model', entries, 1024**2)

        for path, expected in source_before.items():
            info = path.lstat()
            self.assertEqual((info.st_ino, info.st_ctime_ns, info.st_mode), expected[:3])
            if expected[3] is not None:
                self.assertEqual(path.read_bytes(), expected[3])
        payload = self.root / 'payload-model'
        self.assertEqual(payload.stat().st_mode & 0o777, 0o755)
        self.assertEqual((payload / 'nested').stat().st_mode & 0o777, 0o755)
        projected = payload / 'nested/weights.bin'
        self.assertEqual(projected.stat().st_mode & 0o777, 0o644)
        self.assertEqual(projected.read_bytes(), b'tiny private model fixture')
        self.assertEqual(receipt['inputFiles'][0]['mode'], 0o600)
        self.assertEqual(receipt['payloadFiles'][0]['mode'], 0o644)
        self.assertEqual(receipt['inputFiles'][0]['sha256'], receipt['payloadFiles'][0]['sha256'])
        self.assertTrue(receipt['sourceMetadataUnchanged'])

    def test_same_bytes_with_changed_source_mode_is_rejected(self):
        source = self.root / 'private-model'
        source.mkdir(mode=0o700)
        model = source / 'weights.bin'
        model.write_bytes(b'tiny private model fixture')
        model.chmod(0o600)
        entries = P.rows(source)
        model.chmod(0o644)

        destination = self.root / 'payload-model'
        with self.assertRaisesRegex(ValueError, 'size/mode differs'):
            P.merge_model_files(source, destination, entries, 1024**2)
        self.assertFalse(destination.exists())
        self.assertEqual(model.read_bytes(), b'tiny private model fixture')
        model.chmod(0o600)


if __name__ == '__main__':
    unittest.main()
