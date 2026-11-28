#!/usr/bin/env python3
"""Private package-choice and hook tests; no Installer or system paths are changed."""
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shlex
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('tractanda_pkg', ROOT / 'scripts/build-macos-pkg.py')
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)

class PackageSelectionTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == 'darwin', 'native Installer archive tools are macOS-only')
    def test_private_umask_keeps_package_directories_traversable(self):
        with tempfile.TemporaryDirectory(prefix='tractanda-pkg-directory-modes-') as temp:
            root = Path(temp)
            bundle, payload, scripts = (root / name for name in ('bundle', 'payload', 'scripts'))
            bundle.mkdir()
            scripts.mkdir()
            (scripts / 'postinstall').write_text('#!/bin/sh\nexit 0\n')
            (scripts / 'postinstall').chmod(0o755)
            file = bundle / 'bin/nested/resource'
            file.parent.mkdir(parents=True)
            file.write_text('test resource\n')
            (bundle / 'bundle-manifest.json').write_text('{}\n')
            manifest = {'files': [{'path': 'bin/nested/resource', 'mode': 0o644}]}
            previous = os.umask(0o077)
            try:
                with mock.patch.object(builder, 'run'):
                    builder.stage_payload(bundle, payload, manifest)
                component = root / 'Tractanda.pkg'
                builder.run('/usr/bin/pkgbuild', '--root', payload, '--scripts', scripts,
                            '--identifier', 'ai.tractanda.fixture', '--version', '1', component)
                builder.remove_component_metadata(component, root, payload, scripts)
            finally:
                os.umask(previous)
            expected = {'.', './bin', './bin/nested'}
            listing = subprocess.check_output(['/usr/bin/lsbom', str(root / 'expanded-Tractanda/Bom')], text=True)
            actual = {fields[0]: int(fields[1], 8) for line in listing.splitlines()
                      if (fields := line.split('\t'))[0] in expected}
            self.assertEqual(actual, dict.fromkeys(expected, stat.S_IFDIR | 0o755))
            expanded = root / 'extracted'
            builder.run('/usr/sbin/pkgutil', '--expand-full', component, expanded)
            for name in expected:
                self.assertEqual(stat.S_IMODE((expanded / 'Payload' / name).stat().st_mode), 0o755)
            self.assertEqual((expanded / 'Payload/bin/nested/resource').read_text(), 'test resource\n')

    def test_distribution_requires_payload_and_defaults_sample_with_customization(self):
        manifest = {'version': '0.1.0', 'files': [{'size': 1024}]}
        root = builder.make_distribution(manifest, 'base.id', 'Tractanda.pkg', 'sample.id', 'Sample.pkg')
        self.assertEqual(root.find('options').get('customize'), 'allow')
        choices = {node.get('id'): node for node in root.findall('choice')}
        self.assertEqual(choices['tractanda'].get('selected'), 'true')
        self.assertEqual(choices['tractanda'].get('enabled'), 'false')
        self.assertEqual(choices['sample-store'].get('start_selected'), 'true')
        self.assertEqual(choices['sample-store'].find('pkg-ref').get('id'), 'sample.id')
        self.assertEqual([x.get('choice') for x in root.find('choices-outline')], ['tractanda', 'sample-store'])
        conclusion = builder.render_conclusion('@FRESH_TARGET_JOIN@', '/protected/release')
        self.assertIn('/protected/release/bin/tractanda', conclusion)
        self.assertIn('cluster join --prepare-new production', conclusion)
        self.assertIn('--hostname HOSTNAME', conclusion)
        self.assertNotIn('--store-id', conclusion)
        self.assertNotIn('--code', conclusion)

    def test_installer_only_targets_new_roots(self):
        for name in ('preinstall', 'postinstall', 'postinstall-sample'):
            source = (ROOT / 'scripts/macos-package' / name).read_text()
            self.assertNotIn('/Users/Shared', source)
            self.assertIn('/Library/Tractanda/', source)
        builder_source = (ROOT / 'scripts/build-macos-pkg.py').read_text()
        self.assertIn('/Library/Tractanda/Software/releases/', builder_source)
        self.assertNotIn('/Users/Shared/Library/Application Support', builder_source)

    def test_candidate_payload_already_present_does_not_discover_legacy_copy(self):
        # Simulate Installer's pre/post hooks with the candidate already in the
        # new release tree. The unselected cloud copy remains opaque and intact.
        with tempfile.TemporaryDirectory(prefix='tractanda-pkg-existing-payload-') as temp:
            root = Path(temp); base = root / 'Software'; installation = root / 'Installation'
            configuration = root / 'Configuration'; scripts = root / 'scripts'
            release = base / 'releases/candidate'; (release / 'bin').mkdir(parents=True)
            scripts.mkdir(); legacy = root / 'cloud-copy/receipts'; legacy.mkdir(parents=True)
            sentinel = legacy / 'production.json'; sentinel.write_bytes(b'opaque unselected copy')
            log = root / 'setup.log'; setup = release / 'bin/tractanda-setup'
            setup.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALL_LOG"\n'); setup.chmod(0o755)
            (scripts / 'release-path').write_text(str(release) + '\n')
            (scripts / 'setup-sha256').write_text(hashlib.sha256(setup.read_bytes()).hexdigest() + '\n')
            stat = root / 'stat'; stat.write_text('#!/bin/sh\ncase "$2" in %Op) echo 755;; *) echo 0;; esac\n'); stat.chmod(0o755)
            for name in ('preinstall', 'postinstall'):
                text = (ROOT / 'scripts/macos-package' / name).read_text()
                text = text.replace("base='/Library/Tractanda/Software'", 'base=' + shlex.quote(str(base)))
                text = text.replace("installation='/Library/Tractanda/Installation'", 'installation=' + shlex.quote(str(installation)))
                text = text.replace("configuration='/Library/Tractanda/Configuration'", 'configuration=' + shlex.quote(str(configuration)))
                text = text.replace('/Library /Library/Tractanda "$base"', shlex.quote(str(root)) + ' "$base"')
                text = text.replace('/usr/bin/stat', shlex.quote(str(stat)))
                path = scripts / name; path.write_text(text); path.chmod(0o755)
            env = dict(os.environ, CALL_LOG=str(log))
            for name in ('preinstall', 'postinstall'):
                subprocess.run(['/bin/sh', str(scripts / name), '', '', '/'], env=env,
                               text=True, capture_output=True, check=True)
            self.assertEqual(log.read_text().splitlines(), ['plan --bundle ' + str(release)])
            self.assertEqual(sentinel.read_bytes(), b'opaque unselected copy')
            self.assertFalse(installation.exists())

    def test_reinstall_keeps_prepared_layout17_peers_stopped_until_completion(self):
        with tempfile.TemporaryDirectory(prefix='tractanda-layout17-hook-') as temp:
            root = Path(temp); installation = root / 'Installation'; scripts = root / 'scripts'; bundle = root / 'bundle'
            (installation / 'receipts').mkdir(parents=True); scripts.mkdir(); (bundle / 'bin').mkdir(parents=True)
            (installation / 'receipts/default.json').write_text('{}')
            intents = installation / 'layout17-intents'; intents.mkdir(); intent = intents / 'peer.json'; intent.write_text('{}')
            log = root / 'calls'; setup = bundle / 'bin/tractanda-setup'
            setup.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALL_LOG"\n'); setup.chmod(0o755)
            (scripts / 'release-path').write_text(str(bundle) + '\n')
            (scripts / 'stopped-instances').write_text('peer\n')
            stat = root / 'stat'; stat.write_text('#!/bin/sh\necho 0\n'); stat.chmod(0o755)
            text = (ROOT / 'scripts/macos-package/postinstall').read_text()
            text = text.replace("installation='/Library/Tractanda/Installation'", 'installation=' + shlex.quote(str(installation)))
            text = text.replace("configuration='/Library/Tractanda/Configuration'", 'configuration=' + shlex.quote(str(root / 'Configuration')))
            text = text.replace('/usr/bin/stat', shlex.quote(str(stat)))
            script = scripts / 'postinstall'; script.write_text(text)
            environment = dict(os.environ, CALL_LOG=str(log))
            subprocess.run(['/bin/sh', script, '', '', '/'], env=environment, capture_output=True, check=True)
            self.assertEqual(log.read_text().splitlines(), ['upgrade --bundle ' + str(bundle) + ' --name default'])
            intent.unlink()
            subprocess.run(['/bin/sh', script, '', '', '/'], env=environment, capture_output=True, check=True)
            self.assertEqual(log.read_text().splitlines()[-1], 'start --name peer')

    @unittest.skipUnless(sys.platform == 'darwin', 'native plutil is macOS-only')
    def test_doctags_cluster_upgrade_requires_hold_and_does_not_activate(self):
        with tempfile.TemporaryDirectory(prefix='tractanda-pkg-coordinated-') as temp:
            root = Path(temp)
            installation, config, base, scripts, store = (root / name for name in (
                'Installation', 'Configuration', 'Software', 'scripts', 'store'))
            previous, candidate = (base / 'releases' / name for name in ('previous', 'candidate'))
            for directory in (previous, candidate / 'bin', installation / 'receipts', config, scripts, store):
                directory.mkdir(parents=True)
            setup = candidate / 'bin/tractanda-setup'
            setup.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALL_LOG"\n')
            setup.chmod(0o755)
            manifest = previous / 'bundle-manifest.json'
            manifest.write_text(json.dumps({'canonicalFormats': {'capabilities': ['existing']}}))
            next_manifest = candidate / 'bundle-manifest.json'
            next_manifest.write_text('{}')
            digest = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
            (config / 'connections.json').write_text('{"defaultProfile":"production"}')
            (store / 'canonical-reader.json').write_text('{"storeID":"test-store"}')
            receipt = installation / 'receipts/production.json'
            details = {'instance': 'production', 'state': 'active', 'store': str(store), 'release': str(previous),
                       'manifestSHA256': digest(manifest), 'peerRuntimeConfiguration': {'path': '/fixture'}}
            receipt.write_text(json.dumps(details))
            for name, value in {'release-path': str(candidate), 'setup-sha256': digest(setup),
                                'coordinated-capability': 'tractanda.document-doctags-code.v1',
                                'manifest-sha256': digest(next_manifest)}.items():
                (scripts / name).write_text(value + '\n')
            stat_tool = root / 'stat'
            stat_tool.write_text('#!/bin/sh\ncase "$2" in %Op) echo 755;; %u:%Lp) echo 0:700;; *) echo 0;; esac\n')
            stat_tool.chmod(0o755)
            launchctl = root / 'launchctl'
            launchctl.write_text('''#!/bin/sh
if [ "$1" = print-disabled ]; then
    for role in server embeddings; do printf '\t"ai.tractanda.%s.production" => %s\n' "$role" "$BOOT_STATE"; done
    exit 0
fi
[ "$LOADED" = 0 ] || exit 0
printf 'Could not find service "%s" in domain for system\n' "${2#system/}" >&2
exit 113
''')
            launchctl.chmod(0o755)
            for name in ('preinstall', 'postinstall', 'coordinated-upgrade.sh'):
                hook = (ROOT / 'scripts/macos-package' / name).read_text()
                for variable, target in {'base': base, 'installation': installation, 'configuration': config}.items():
                    hook = hook.replace(f"{variable}='/Library/Tractanda/{target.name}'",
                                        f'{variable}={shlex.quote(str(target))}')
                hook = hook.replace('/Library /Library/Tractanda "$base"', shlex.quote(str(root)) + ' "$base"')
                hook = hook.replace('/usr/bin/stat', shlex.quote(str(stat_tool)))
                hook = hook.replace('/bin/launchctl', shlex.quote(str(launchctl)))
                (scripts / name).write_text(hook)
            calls = root / 'setup.log'

            def run(name, boot='disabled', loaded='0'):
                return subprocess.run(['/bin/sh', str(scripts / name), '', '', '/'], capture_output=True, text=True,
                                      env=dict(os.environ, BOOT_STATE=boot, LOADED=loaded, CALL_LOG=str(calls)))

            for hook in ('preinstall', 'postinstall'):
                self.assertIn('protected coordinated maintenance hold', run(hook).stderr)
            self.assertFalse(calls.exists())
            directory = installation / 'coordinated-upgrades'
            directory.mkdir(mode=0o700)
            hold = directory / 'production.plist'
            data = {'profile': 'tractanda.macos-coordinated-upgrade.v1', 'phase': 'quiesced',
                    'instance': 'production', 'store': str(store), 'storeID': 'test-store',
                    'predecessorReceiptSHA256': digest(receipt), 'predecessorManifestSHA256': digest(manifest),
                    'candidateManifestSHA256': 'different'}
            hold.write_bytes(plistlib.dumps(data))
            self.assertIn('does not match this upgrade', run('preinstall').stderr)
            data['candidateManifestSHA256'] = digest(next_manifest)
            hold.write_bytes(plistlib.dumps(data))
            self.assertIn('not held disabled', run('preinstall', boot='enabled').stderr)
            self.assertIn('still loaded', run('postinstall', loaded='1').stderr)
            self.assertEqual(run('preinstall').returncode, 0)
            success = run('postinstall')
            self.assertEqual(success.returncode, 0, success.stderr)
            self.assertEqual(calls.read_text().splitlines(), [f'plan --bundle {candidate} --name production'])
            details.pop('peerRuntimeConfiguration')
            receipt.write_text(json.dumps(details))
            self.assertEqual(run('postinstall').returncode, 0)
            self.assertEqual(calls.read_text().splitlines()[-1], f'upgrade --bundle {candidate} --name production')

    def test_fresh_software_only_sample_and_existing_upgrade(self):
        with tempfile.TemporaryDirectory(prefix='tractanda-pkg-hook-') as temp:
            root = Path(temp); base = root / 'base'; bundle = root / 'release'; scripts = root / 'scripts'
            (bundle / 'bin').mkdir(parents=True); scripts.mkdir(); base.mkdir()
            log = root / 'setup.log'; setup = bundle / 'bin/tractanda-setup'
            setup.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALL_LOG"\n')
            setup.chmod(0o755); (scripts / 'release-path').write_text(str(bundle) + '\n')
            stat = root / 'stat'
            stat.write_text('#!/bin/sh\nif [ "$2" = "%Su" ]; then echo fixture; else echo 0; fi\n')
            stat.chmod(0o755)
            for source, name in [('postinstall', 'payload'), ('postinstall-sample', 'sample')]:
                text = (ROOT / 'scripts/macos-package' / source).read_text()
                text = text.replace("configuration='/Library/Tractanda/Configuration'", 'configuration=' + shlex.quote(str(base)))
                text = text.replace("installation='/Library/Tractanda/Installation'", 'installation=' + shlex.quote(str(base)))
                text = text.replace('/usr/bin/stat', shlex.quote(str(stat)))
                path = scripts / name; path.write_text(text); path.chmod(0o755)
            env = dict(os.environ, CALL_LOG=str(log))
            def run(name):
                return subprocess.run(['/bin/sh', str(scripts / name), '', '', '/'], env=env,
                                      text=True, capture_output=True, check=True)
            setup.chmod(0o644)
            missing = subprocess.run(['/bin/sh', str(scripts / 'sample'), '', '', '/'], env=env, capture_output=True)
            self.assertNotEqual(missing.returncode, 0, 'sample requires the payload first')
            setup.chmod(0o755)
            run('payload')
            self.assertFalse(log.exists(), 'software-only must not initialize a store')
            run('sample')
            self.assertIn('install --bundle ' + str(bundle) + ' --name default --owner fixture --sample', log.read_text())
            log.unlink(); (base / 'receipts').mkdir(); (base / 'receipts/default.json').write_text('{}')
            run('payload'); run('sample')
            self.assertEqual(log.read_text().splitlines(), ['upgrade --bundle ' + str(bundle) + ' --name default'])

if __name__ == '__main__':
    unittest.main()
