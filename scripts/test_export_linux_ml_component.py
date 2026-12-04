import importlib.util
from pathlib import Path
import tempfile
import unittest
import sys
from unittest.mock import patch


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


E = load('component_export', Path(__file__).with_name('export-linux-ml-component.py'))
# This test also runs from the frozen staging tree without changing active scripts.
REPO = next(parent for parent in Path(__file__).resolve().parents if (parent / 'debian/linux-runtime-inputs.json').is_file())
P = E.producer(REPO)


class ExportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / 'artifacts'
        self.source.mkdir()
        (self.source / 'bin').mkdir()
        (self.source / 'bin/helper').write_bytes(b'unchanged-verified-artifact')
        (self.source / 'bin/helper').chmod(0o755)
        license = self.source / 'licenses/Docling/Granite-Docling-LICENSE'
        license.parent.mkdir(parents=True)
        license.write_bytes(b'fixture upstream license')
        license.chmod(0o644)
        self.value = dict(component='documents', arch='amd64', runtimeSource={}, files=P.rows(self.source))

    def project(self):
        return E.projection(P, self.value, self.source, 'documents', 'amd64', P.sha(P.B.canonical(self.value)))

    def test_complete_projection_preserves_the_exact_inventory_including_notices(self):
        before = P.rows(self.source)
        self.assertEqual(self.project(), before)
        self.assertEqual(P.rows(self.source), before)

    def test_rejects_changed_artifact_and_undeclared_file(self):
        (self.source / 'bin/helper').write_bytes(b'changed')
        with self.assertRaises(ValueError):
            self.project()
        (self.source / 'bin/helper').write_bytes(b'unchanged-verified-artifact')
        (self.source / 'extra').write_text('unreviewed')
        with self.assertRaises(ValueError):
            self.project()

    def test_rejects_changed_missing_or_linked_notice(self):
        target = self.source / 'licenses/Docling/Granite-Docling-LICENSE'
        target.write_text('changed-source')
        with self.assertRaises(ValueError):
            self.project()
        target.unlink()
        with self.assertRaises(ValueError):
            self.project()
        target.symlink_to(self.source / 'bin/helper')
        with self.assertRaises(ValueError):
            self.project()

    def test_rejects_unapproved_wrapper_and_undeclared_notice(self):
        with self.assertRaises(ValueError):
            E.projection(P, self.value, self.source, 'documents', 'amd64', '0' * 64)
        self.value['files'] = self.value['files'][:1]
        with self.assertRaises(ValueError):
            self.project()

    def test_rejects_duplicate_inventory(self):
        self.value['files'].append(self.value['files'][-1])
        with self.assertRaises(ValueError):
            self.project()

    def test_cli_refuses_null_registry_before_reading_artifacts(self):
        args = ['export', '--arch', 'amd64', '--component', 'documents',
                '--manifest', 'absent', '--component-root', 'absent', '--output', 'absent']
        with patch.object(E, 'producer', return_value=P), \
                patch.object(P, 'registry', return_value={'documents': None, 'embeddings': None}), \
                patch.object(sys, 'argv', args):
            with self.assertRaisesRegex(ValueError, 'Unadmitted'):
                E.main()

    def test_cli_routes_the_selected_baseline_through_registry_and_final_validation(self):
        manifest = self.root / 'manifest.json'
        for baseline, flags in ((P.B.PRIMARY_BUILD_OS, []),
                                (P.B.DEBIAN_BUILD_OS, ['--build-os', P.B.DEBIAN_BUILD_OS])):
            with self.subTest(baseline=baseline):
                output = self.root / baseline
                value = {**self.value, 'baseline': {'buildOS': baseline}}
                P.write_json(manifest, value)
                checksum = P.sha(P.B.canonical(value))
                args = ['export', '--arch', 'amd64', '--component', 'documents',
                        '--manifest', str(manifest), '--component-root', str(self.source),
                        '--output', str(output), *flags]
                with (patch.object(E, 'producer', return_value=P),
                      patch.object(P, 'require_admitted', return_value={'documents': checksum}) as registry,
                      patch.object(P, 'component', return_value=value) as validate,
                      patch.object(sys, 'argv', args)):
                    E.main()
                registry.assert_called_once_with('amd64', baseline)
                validate.assert_called_once_with(
                    manifest, output, 'documents', 'amd64', checksum, build_os=baseline)
                self.assertEqual(P.rows(output), value['files'])

    def test_historical_export_requires_original_checkout_before_copying(self):
        manifest = self.root / 'historical.json'
        del self.value['runtimeSource']
        P.write_json(manifest, self.value)
        output = self.root / 'output'
        checksum = P.sha(P.B.canonical(self.value))
        with self.assertRaisesRegex(ValueError, 'original byte-bound exporter and source checkout'):
            E.export(P, manifest, self.source, output, 'documents', 'amd64', checksum, 8 * 1024**3,
                     build_os=P.B.DEBIAN_BUILD_OS)
        self.assertFalse(output.exists())

    def test_retired_patch_notice_is_rejected_before_copying(self):
        target = self.source / 'licenses/Docling/runtime-patches.json'
        target.write_text('retired patch metadata')
        target.chmod(0o644)
        self.value['files'] = P.rows(self.source)
        manifest = self.root / 'manifest.json'
        P.write_json(manifest, self.value)
        output = self.root / 'output'
        checksum = P.sha(P.B.canonical(self.value))
        with self.assertRaisesRegex(ValueError, 'Retired vMLX patch paths'):
            E.export(P, manifest, self.source, output, 'documents', 'amd64', checksum, 8 * 1024**3,
                     build_os=P.B.PRIMARY_BUILD_OS)
        self.assertFalse(output.exists())

    def test_export_reuses_d4_validation_and_refuses_existing_output(self):
        manifest = self.root / 'manifest.json'
        P.write_json(manifest, self.value)
        output = self.root / 'output'
        checksum = P.sha(P.B.canonical(self.value))
        # Synthetic bytes test export containment/copy behavior only; they do
        # not pretend to be an admitted executable or runtime proof.
        with patch.object(P, 'component', return_value=self.value) as validate:
            self.assertEqual(E.export(
                P, manifest, self.source, output, 'documents', 'amd64', checksum, 8 * 1024**3,
                build_os=P.B.PRIMARY_BUILD_OS), self.value)
            validate.assert_called_once()
        self.assertEqual(P.rows(output), self.value['files'])
        with self.assertRaises(ValueError):
            E.export(P, manifest, self.source, output, 'documents', 'amd64', checksum, 8 * 1024**3,
                     build_os=P.B.PRIMARY_BUILD_OS)


if __name__ == '__main__':
    unittest.main()
