#!/usr/bin/env python3
"""Resume an audited macOS prerelease through validation, installation and publication.

prepare seals a completed changeset; run works only on that committed snapshot.
Machine paths/signing identities live in an ignored JSON configuration. No keys
are exported, no production uninstall is performed, and no privileged helper is
left behind. Administrator authentication uses the ordinary macOS dialog.
"""
import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import signal
import shutil
import subprocess
import sys
import tempfile
import tarfile
import time
from urllib.error import HTTPError, URLError
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
_delivery_spec = importlib.util.spec_from_file_location('release_delivery', Path(__file__).with_name('release-delivery.py'))
delivery = importlib.util.module_from_spec(_delivery_spec)
_delivery_spec.loader.exec_module(delivery)
_maintenance_spec = importlib.util.spec_from_file_location(
    'release_resource_maintenance', Path(__file__).with_name('release-resource-maintenance.py'))
maintenance = importlib.util.module_from_spec(_maintenance_spec)
_maintenance_spec.loader.exec_module(maintenance)
_storage_spec = importlib.util.spec_from_file_location('macos_disposable_storage', Path(__file__).with_name('macos-disposable-storage.py'))
storage = importlib.util.module_from_spec(_storage_spec)
_storage_spec.loader.exec_module(storage)
RELEASE_STEPS = tuple(json.loads(Path(__file__).with_name('release-steps-legacy-v2.json').read_text()))
PUBLIC_STEPS = tuple(json.loads(Path(__file__).with_name('release-steps.json').read_text()))
CONTROL = ROOT / 'work/release-pipeline'
DEFAULT_CONFIG = CONTROL / 'config.json'
VERSION_FILES = ['plugins/tractanda/.codex-plugin/plugin.json',
                 'plugins/tractanda/.claude-plugin/plugin.json', '.claude-plugin/marketplace.json']
SIGNIFICANT = ('Sources/', 'Packages/', 'Tests/', 'Tools/', 'scripts/', 'templates/', 'examples/',
               'plugins/', '.github/', 'docs/', '.claude-plugin/', '.agents/plugins/')


def now():
    return datetime.now(timezone.utc).isoformat()


def read(path):
    return json.loads(Path(path).read_text())


def write(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as stream:
        json.dump(value, stream, indent=2)
        stream.write('\n')
        temporary = Path(stream.name)
    temporary.replace(path)


def sha(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def publication_asset_names(artifacts, linux_assets):
    """Map admitted local Debian names to GitHub's deterministic transport names."""
    names = {name: name for name in artifacts}
    for asset in linux_assets:
        canonical = f"tractanda_{asset['debianVersion']}_{asset['arch']}.deb"
        if (asset['arch'] not in delivery.ARCHES or asset['name'] != canonical
                or canonical not in artifacts or artifacts[canonical] != asset['sha256']
                or type(asset['bytes']) is not int or asset['bytes'] <= 0):
            raise RuntimeError('Publication Debian identity differs from admitted package.')
        transport = canonical.replace('~', '.')
        if not re.fullmatch(r'[A-Za-z0-9_.-]+', transport):
            raise RuntimeError('Unsupported GitHub publication filename.')
        names[canonical] = transport
    if len(set(names.values())) != len(names):
        raise RuntimeError('Publication transport filenames collide.')
    return names


def publication_checksums(artifacts, linux_assets):
    names = publication_asset_names(artifacts, linux_assets)
    return ''.join(f'{digest}  {names[name]}\n' for name, digest in artifacts.items())


def command(args, cwd=ROOT, env=None):
    return subprocess.check_output([str(a) for a in args], cwd=cwd, env=env, text=True).strip()


def select_metal_toolchain(environment):
    """Select an installed Metal component only when the default compiler fails."""
    def probe(args, env):
        result = subprocess.run(args, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        return result.returncode, result.stdout.strip(), result.stderr.strip()

    selected = dict(environment)
    code, version, error = probe(['xcrun', 'metal', '--version'], selected)
    if code == 0 and version:
        return selected, {'selection': 'default', 'metalVersion': version}
    diagnostic = {'exitCode': code, 'stdout': version, 'stderr': error}
    code, output, error = probe(['xcodebuild', '-showComponent', 'metalToolchain', '-json'], selected)
    if code:
        raise RuntimeError('Metal compiler unavailable; installed-component query failed: ' + error)
    try:
        component = json.loads(output)
        identifier = component['toolchainIdentifier']
        if (component['status'] != 'installed' or not isinstance(identifier, str)
                or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]*', identifier)):
            raise ValueError('invalid installed component')
    except (ValueError, KeyError, TypeError) as exc:
        raise RuntimeError('Metal compiler unavailable; invalid installed component metadata') from exc

    def identities(env):
        values = {}
        for name, args in {'swift': ['xcrun', '--find', 'swift'], 'clang': ['xcrun', '--find', 'clang'],
                           'sdk': ['xcrun', '--sdk', 'macosx', '--show-sdk-path']}.items():
            result, value, detail = probe(args, env)
            if result or not value:
                raise RuntimeError('Cannot verify ' + name + ' identity: ' + detail)
            values[name] = value
        return values

    before = identities(selected)
    selected['TOOLCHAINS'] = identifier
    after = identities(selected)
    if before != after:
        raise RuntimeError('Metal toolchain selection changed Swift, clang, or SDK identity')
    code, version, error = probe(['xcrun', 'metal', '--version'], selected)
    if code or not version:
        raise RuntimeError('Installed Metal compiler is unusable: ' + error)
    return selected, {'selection': 'installed-component', 'toolchainIdentifier': identifier,
                      'metalVersion': version, 'defaultProbe': diagnostic, 'identities': after}


def git(*args, cwd=ROOT):
    return command(['git', *args], cwd=cwd)


def render_release_notes(template, version, commit, notes, repository):
    """Render self-contained user guidance from the sealed release's template."""
    if (not re.fullmatch(r'\d+\.\d+\.\d+-poc\.\d+(?:\.\d+)?', version)
            or not re.fullmatch(r'[0-9a-f]{40}', commit)
            or not re.fullmatch(r'[\w.-]+/[\w.-]+', repository)):
        raise ValueError('Invalid release-note identity.')
    values = {'VERSION': version, 'SOURCE_COMMIT': commit, 'CHANGES': notes,
              'TAG_URL': f'https://github.com/{repository}/blob/v{version}'}
    pattern = r'\{\{([A-Z_]+)\}\}'
    if set(re.findall(pattern, template)) != set(values):
        raise ValueError('Release-note template has missing or unknown placeholders.')
    return re.sub(pattern, lambda match: values[match.group(1)], template)


def release_info(repository, tag):
    # GitHub's tag endpoint cannot find an unpublished draft without a tag ref.
    identity = json.loads(command(['gh', 'release', 'view', tag, '--repo', repository,
                                   '--json', 'databaseId']))
    identifier = identity['databaseId']
    if not isinstance(identifier, int) or identifier <= 0:
        raise ValueError('GitHub returned an invalid release ID.')
    return json.loads(command(['gh', 'api', f'repos/{repository}/releases/{identifier}']))


@contextmanager
def lock():
    if CONTROL.parent.is_symlink() or CONTROL.is_symlink() or (CONTROL / 'pipeline.lock').is_symlink():
        raise RuntimeError('Release lock paths must not be symlinks.')
    CONTROL.mkdir(parents=True, exist_ok=True)
    with (CONTROL / 'pipeline.lock').open('a') as stream:
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError('Another release operation is running; inspect status instead of starting a duplicate.')
        yield


def config(path):
    value = read(path)
    required = ('repository', 'branch', 'instance', 'softwareRoot', 'applicationIdentity',
                'installerIdentity', 'modelDirectory', 'documentModelDirectory',
                'developerTeamID')
    missing = [k for k in required if not isinstance(value.get(k), str) or not value[k]]
    if missing:
        raise ValueError('Missing local release configuration: ' + ', '.join(missing))
    if not re.fullmatch(r'[\w.-]+/[\w.-]+', value['repository']):
        raise ValueError('Invalid repository.')
    if not re.fullmatch(r'[a-z0-9-]+', value['instance']):
        raise ValueError('Invalid installation name.')
    if value['applicationIdentity'] == '-' or value['installerIdentity'] == '-':
        raise ValueError('Published releases require persistent Developer ID identities.')
    if not re.fullmatch(r'[A-Z0-9]{10}', value['developerTeamID']):
        raise ValueError('developerTeamID must identify the expected Apple Developer team.')
    public_steps(value)
    storage.validate_settings(value)
    return value


def public_steps(settings):
    install = settings.get('installAfterPublication', True)
    if type(install) is not bool:
        raise ValueError('installAfterPublication must be a boolean.')
    if install:
        return list(PUBLIC_STEPS)
    return [step for step in PUBLIC_STEPS if step not in ('install', 'health')]


def resumed_storage_identity(identity, settings, *, verify=storage.verify):
    """Reopen the same private run on its configured volume after a remount."""
    if identity['mount']:
        configured = storage.validate_settings(settings)
        if configured is None:
            raise RuntimeError('External disposable storage is no longer configured.')
        mount, parent, expected_uuid = configured
        run = storage.physical(identity['path'])
        if (str(mount) != identity['mount'] or expected_uuid.upper() != identity['volumeUUID']
                or run.parent != parent or not run.name.startswith('macos-release-')):
            raise RuntimeError('Recorded disposable run differs from its configured location.')
        storage.private_directory(parent)
        # st_dev can be reassigned on reboot. verify() still checks the mounted
        # volume UUID, the run inode and ownership, and device membership.
        identity = {**identity, 'device': os.stat(mount).st_dev}
    verify(identity)
    return identity


def validate_signing_environment(settings):
    # Inspect certificate identity metadata only. Xcode owns account authentication
    # during export; no password, API key or separate notarytool profile is needed.
    command(['xcodebuild', '-version'])
    identities = command(['/usr/bin/security', 'find-identity', '-v'])
    for key, kind in (('applicationIdentity', 'Application'), ('installerIdentity', 'Installer')):
        matches = re.findall(r'([A-Fa-f0-9]{40}) "(Developer ID ' + kind + r': [^"\n]+)"', identities)
        valid = [identity for identity in matches if
                 identity[1].endswith('(' + settings['developerTeamID'] + ')') and
                 settings[key] in identity]
        if not valid:
            raise RuntimeError('The configured Developer ID ' + kind +
                               ' identity is unavailable for this team. Check certificates in Xcode. '
                               'No release has been prepared.')


def significant(paths):
    return any(p.startswith(SIGNIFICANT) or p in {
        'Package.swift', 'Package.resolved', 'VERSION', 'README.md', 'RELEASING.md',
        'CHANGELOG.md', 'LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'install.sh',
    } for p in paths)


def unpublished_changes(branch):
    """Compare with a freshly checked origin branch and reject divergent history."""
    ref = 'refs/heads/' + branch
    def remote_head():
        rows = git('ls-remote', '--exit-code', 'origin', ref).splitlines()
        if len(rows) != 1:
            raise RuntimeError('Cannot verify the remote publication branch.')
        fields = rows[0].split()
        if len(fields) != 2 or fields[1] != ref or not re.fullmatch(r'[0-9a-f]{40}', fields[0]):
            raise RuntimeError('Invalid remote publication branch identity.')
        return fields[0]

    before = remote_head()
    git('fetch', '--no-tags', 'origin', ref)
    fetched = git('rev-parse', 'FETCH_HEAD^{commit}')
    if fetched != before or remote_head() != before:
        raise RuntimeError('Remote publication branch moved during verification.')
    ancestor = subprocess.run(['git', 'merge-base', '--is-ancestor', fetched, 'HEAD'],
                              cwd=ROOT, check=False)
    if ancestor.returncode != 0:
        raise RuntimeError('Local publication branch is behind or diverged from origin.')
    changed = git('diff', '--name-only', fetched, 'HEAD').splitlines()
    changed += git('diff', '--name-only', 'HEAD').splitlines()
    changed += git('ls-files', '--others', '--exclude-standard').splitlines()
    return changed


def next_version(version):
    match = re.fullmatch(r'(\d+\.\d+\.\d+-poc\.)(\d+)(?:\.\d+)?', version)
    if not match:
        raise ValueError('Expected a numbered proof-of-concept version.')
    return match[1] + str(int(match[2]) + 1)


def release_version(path):
    match = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)-poc\.(\d+)(?:\.(\d+))?', Path(path).name)
    return tuple(int(part or 0) for part in match.groups()) if match else None


def is_verified_published(state):
    if not isinstance(state, dict) or state.get('status') != 'complete':
        return False
    version = state.get('version', '')
    configuration = state.get('configuration', {})
    steps = state.get('steps', {})
    if not isinstance(configuration, dict) or not isinstance(steps, dict):
        return False
    published = steps.get('publish', {})
    result = published.get('result', {}) if isinstance(published, dict) else {}
    repo = configuration.get('repository', '')
    if not isinstance(result, dict) or not isinstance(repo, str) or not re.fullmatch(r'[\w.-]+/[\w.-]+', repo):
        return False
    if not isinstance(version, str) or release_version(version) is None:
        return False
    if not isinstance(state.get('commit'), str) or not re.fullmatch(r'[0-9a-f]{40}', state['commit']):
        return False
    if result.get('url') != f'https://github.com/{repo}/releases/tag/v{version}':
        return False
    hashes = result.get('sha256')
    expected = {f'tractanda-{version}-macos-arm64.tar.gz', f'Tractanda-{version}-arm64.pkg', 'SHA256SUMS'}
    if not isinstance(hashes, dict):
        return False
    if delivery.active(state):
        try:
            rows = state['delivery']['linuxAssets']
            transport = publication_asset_names({r['name']: r['sha256'] for r in rows}, rows)
            if (len(rows) != 2 or {r['arch'] for r in rows} != set(delivery.ARCHES)
                    or any(hashes.get(transport[r['name']]) != r['sha256'] for r in rows)
                    or not delivery.public(state) and (state['delivery']['acceptance']['candidateID'] != delivery.digest(delivery.canonical(delivery.binding(state)))
                    or state['delivery']['installAuthorization']['candidateID'] != state['delivery']['acceptance']['candidateID']
                    or steps.get('install-authorization', {}).get('result') != state['delivery']['installAuthorization']
                    or steps.get('cluster-acceptance', {}).get('result') != state['delivery']['acceptance'])):
                return False
        except (AttributeError, KeyError, TypeError, RuntimeError):
            return False
    if delivery.public(state):
        try:
            if (hashes.get('apt-site.tar.gz') is None
                    or steps['published-source']['result']['commit'] != state['commit']
                    or steps['published-source']['result']['tree'] != state['tree']
                    or not steps['pages']['result']['runID']):
                return False
        except (KeyError, TypeError):
            return False
    return (isinstance(hashes, dict) and expected.issubset(hashes)
            and all(isinstance(name, str) and Path(name).name == name
                    and isinstance(value, str) and re.fullmatch(r'[0-9a-f]{64}', value)
                    for name, value in hashes.items()))


def prune_retired_artifacts(directory, state, report):
    """Remove prior candidate payloads when the archived bytes match their receipts."""
    version = state['version']
    package = f'Tractanda-{version}-arm64.pkg'
    archive = f'tractanda-{version}-macos-arm64.tar.gz'
    archive_roots = {name: directory / name for name in ('artifact-history', 'delivery-history')}
    artifacts, deliveries = {}, {}
    previous = state.get('previousCandidates', [])
    for entry in previous if isinstance(previous, list) else []:
        if not isinstance(entry, dict):
            continue
        commit = entry.get('commit')
        if not isinstance(commit, str) or commit == state['commit'] or not re.fullmatch(r'[0-9a-f]{40}', commit):
            continue
        expected = artifacts.setdefault(commit, {})
        steps = entry.get('steps')
        if isinstance(steps, dict):
            for step, names in (('artifacts', (archive, package, 'apt-site.tar.gz')),
                                ('notarization', (package,)), ('package', (package,))):
                result = steps.get(step)
                result = result.get('result') if isinstance(result, dict) else None
                if not isinstance(result, dict):
                    continue
                for name in names:
                    digest = result.get(name if step == 'artifacts' else 'sha256')
                    if isinstance(digest, str) and re.fullmatch(r'[0-9a-f]{64}', digest):
                        expected.setdefault(name, set()).add(digest)
        delivery_state = entry.get('delivery')
        evidence = entry.get('deliveryEvidence')
        if not isinstance(delivery_state, dict) or not isinstance(evidence, str):
            continue
        retained = Path(evidence)
        if (retained.parent != archive_roots['delivery-history']
                or not re.fullmatch(commit[:12] + r'-[a-z0-9_]+-retained', retained.name)):
            continue
        rows = delivery_state.get('linuxAssets')
        for row in rows if isinstance(rows, list) else []:
            if not isinstance(row, dict):
                continue
            name, digest = row.get('name'), row.get('sha256')
            if (isinstance(name, str) and re.fullmatch(r'tractanda_[0-9A-Za-z.+~:-]+_(amd64|arm64)\.deb', name)
                    and isinstance(digest, str) and re.fullmatch(r'[0-9a-f]{64}', digest)):
                deliveries.setdefault(retained, {}).setdefault(name, set()).add(digest)
                expected.setdefault(name, set()).add(digest)

    def remove_matching(path, digests):
        try:
            if not digests or delivery.fingerprint(path)['sha256'] not in digests:
                raise RuntimeError('no matching retired artifact receipt')
            path.unlink()
            report['removedRetiredArtifacts'].append(str(path.relative_to(directory)))
        except (OSError, RuntimeError) as error:
            report['skipped'].append({'version': version, 'path': str(path.relative_to(directory)), 'reason': str(error)})

    for kind, root in archive_roots.items():
        if not root.exists() and not root.is_symlink():
            continue
        if root.is_symlink() or not root.is_dir() or root.is_mount():
            report['skipped'].append({'version': version, 'path': kind, 'reason': 'unsafe artifact history'})
            continue
        for item in sorted(root.iterdir()):
            if kind == 'artifact-history' and item.suffix in ('.pkg', '.gz', '.deb'):
                digests = set().union(*(files.get(item.name, set()) for files in artifacts.values()))
                remove_matching(item, digests)
                continue
            if kind == 'delivery-history':
                files = deliveries.get(item)
            else:
                matches = [files for commit, files in artifacts.items() if item.name in (commit, commit[:12])]
                files = matches[0] if len(matches) == 1 else None
            if files is None or item.is_symlink() or not item.is_dir() or item.is_mount():
                if item.suffix != '.json' or item.is_symlink():
                    report['skipped'].append({'version': version, 'path': str(item.relative_to(directory)),
                                              'reason': 'unregistered or unsafe artifact history entry'})
                continue
            for payload in sorted(item.iterdir()):
                if payload.suffix in ('.pkg', '.gz', '.deb'):
                    remove_matching(payload, files.get(payload.name))


def prune_releases(*, maintain_resources=True):
    """Caller holds pipeline.lock. Reclaim only self-bound, published build trees."""
    report = {'removed': [], 'compacted': [], 'retained': [], 'skipped': [], 'prunedWorktrees': [],
              'removedRetiredArtifacts': []}
    if not CONTROL.exists():
        return report
    receipts = CONTROL / 'receipts'
    current_path = CONTROL / 'current.json'
    if CONTROL.parent.is_symlink() or CONTROL.is_symlink() or receipts.is_symlink() or current_path.is_symlink():
        raise RuntimeError('Release control/receipt paths must not be symlinks.')
    current = read(current_path) if current_path.exists() else {}
    if not isinstance(current, dict):
        raise RuntimeError('Invalid current release state; refusing cleanup.')
    active = current.get('directory') if current.get('status') != 'complete' else None
    active_path = Path(active).resolve() if isinstance(active, str) and active else None
    protected = {active_path.name} if active_path is not None and release_version(active_path) else set()
    if current.get('status') != 'complete' and isinstance(current.get('version'), str) and release_version(current['version']):
        protected.add(current['version'])
    candidates = []
    for path in sorted(CONTROL.iterdir()):
        if release_version(path) is None:
            continue
        if path.is_symlink() or not path.is_dir() or path.is_mount() or path.name in protected:
            protected.add(path.name)
            continue
        state_path = path / 'state.json'
        if state_path.is_symlink() or not state_path.is_file():
            protected.add(path.name)
            continue
        try:
            state = read(state_path)
        except (OSError, ValueError):
            protected.add(path.name)
            report['skipped'].append({'version': path.name, 'reason': 'unreadable state'})
            continue
        if (not is_verified_published(state) or state.get('directory') != str(path)
                or state['version'] != path.name):
            protected.add(path.name)
            continue
        candidates.append((path, state))
    newest = max((path for path, _ in candidates), key=release_version, default=None)
    # Git's NUL-delimited format preserves spaces in linked checkout paths.
    registered, entry = {}, None
    for field in git('worktree', 'list', '--porcelain', '-z').split('\0'):
        if field.startswith('worktree '):
            entry = str(Path(field[9:]).resolve()); registered[entry] = {'locked': False}
        elif field.startswith('locked') and entry:
            registered[entry]['locked'] = True
    for path, state in candidates:
        source = path / 'source'
        source_key = str(source.resolve())
        if any(Path(name).is_relative_to(path.resolve()) and name != source_key for name in registered):
            protected.add(path.name)
            report['skipped'].append({'version': path.name, 'reason': 'other registered checkout within release tree'})
            continue
        if (source.is_symlink() or (source.exists() and not source.is_dir())
                or (source / '.git').is_dir() or (source / '.git').is_symlink()):
            protected.add(path.name)
            report['skipped'].append({'version': path.name, 'reason': 'unsafe source path'})
            continue
        if source.exists():
            try:
                if (source_key not in registered or registered[source_key]['locked']
                        or git('rev-parse', 'HEAD', cwd=source) != state['commit']
                        or git('status', '--porcelain', cwd=source)):
                    protected.add(path.name)
                    report['skipped'].append({'version': path.name, 'reason': 'source changed, locked or unregistered'})
                    continue
            except (OSError, subprocess.CalledProcessError):
                protected.add(path.name)
                report['skipped'].append({'version': path.name, 'reason': 'source check failed'})
                continue
        # Record provenance before removing any version tree. write() replaces
        # a receipt atomically and never follows a pre-existing receipt symlink.
        write(receipts / (path.name + '.json'), state)
        if source.exists() or source_key in registered:
            try:
                if registered.get(source_key, {}).get('locked'):
                    protected.add(path.name)
                    report['skipped'].append({'version': path.name, 'reason': 'locked checkout'})
                    continue
                git('worktree', 'remove', '--force', str(source))
                registered.pop(source_key, None)
            except (OSError, subprocess.CalledProcessError):
                protected.add(path.name)
                report['skipped'].append({'version': path.name, 'reason': 'checkout removal failed'})
                continue
        if path != newest:
            shutil.rmtree(path)  # rmtree unlinks nested symlinks; it does not visit their targets.
            report['removed'].append(path.name)
            continue
        # Completed source and unpacked payloads are disposable; retain final
        # downloads plus compact state/log/notarization evidence for the newest.
        payloads = [path / name for name in ('.build', 'bundle', 'signed', 'staging', 'unpacked',
                    f'tractanda-{path.name}-macos-arm64')]
        payloads += list(path.glob('*.incomplete-*'))
        for target in payloads:
            if target.is_symlink(): target.unlink()
            elif target.is_dir(): shutil.rmtree(target)
            elif target.exists(): target.unlink()
        prune_retired_artifacts(path, state, report)
        report['compacted'].append(path.name)
        report['retained'].append(path.name)
    # The user may already have removed a version folder. Remove only its
    # missing linked-checkout registration, never prune unrelated worktrees.
    for name, details in registered.items():
        source = Path(name)
        if (source.name != 'source' or source.parent.parent.resolve() != CONTROL.resolve()
                or release_version(source.parent) is None or source.parent.name in protected
                or details['locked'] or source.exists() or source.is_symlink()):
            continue
        try:
            git('worktree', 'remove', '--force', str(source))
            report['prunedWorktrees'].append(name)
        except (OSError, subprocess.CalledProcessError):
            report['skipped'].append({'version': source.parent.name, 'reason': 'stale checkout removal failed'})
    if maintain_resources:
        try:
            # Prior releases may already have been compacted into receipts. A
            # missing or unpublished version is never retirement authority.
            published = {}
            for receipt in sorted(receipts.glob('*.json')):
                version = receipt.stem
                if version in protected or release_version(version) is None or receipt.is_symlink() or not receipt.is_file():
                    continue
                try:
                    saved = read(receipt)
                except (OSError, ValueError):
                    report['skipped'].append({'version': version, 'reason': 'unreadable compact publication receipt'})
                    continue
                if (is_verified_published(saved) and saved['version'] == version
                        and saved.get('directory') == str(CONTROL / version)):
                    published[version] = saved
            if published:
                latest = max(published, key=release_version)
                repository = published[latest]['configuration']['repository']
                retired = {version for version, saved in published.items()
                           if saved['configuration']['repository'] == repository}
                report['buildResources'] = maintenance.maintain(CONTROL, published[latest], protected, retired)
        except (AttributeError, KeyError, OSError, TypeError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            report['buildResources'] = {'warning': str(error)}
    return report


def record_release_retention(pipeline):
    """A cleanup failure must not make a published release require rebuilding."""
    try:
        result = prune_releases(maintain_resources=is_verified_published(pipeline.state))
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        result = {'warning': str(error)}
    resources = result.get('buildResources', {})
    if (result.get('warning') or result.get('skipped') or resources.get('warning')
            or resources.get('warnings') or resources.get('skipped')
            or resources.get('unregistered') or resources.get('unregisteredImages')):
        print('Warning: post-release maintenance reported items requiring review. See the retention report.',
              file=sys.stderr)
    pipeline.state['retention'] = result
    try:
        pipeline.save()
    except OSError as error:
        print(f'Warning: could not save post-release retention report: {error}', file=sys.stderr)


def prepare(settings, notes):
    current_path = CONTROL / 'current.json'
    if current_path.exists() and read(current_path)['status'] != 'complete':
        raise RuntimeError('Finish or explicitly retire the pending release before preparing another.')
    prune_releases(maintain_resources=False)
    if git('branch', '--show-current') != settings['branch']:
        raise RuntimeError('Prepare from the configured publication branch.')
    origins = {f'https://github.com/{settings["repository"]}.git', f'git@github.com:{settings["repository"]}.git'}
    if git('remote', 'get-url', 'origin') not in origins:
        raise RuntimeError('origin does not match the configured publication repository.')
    validate_signing_environment(settings)
    audit_path = CONTROL / 'candidate-audit.json'
    command([sys.executable, 'scripts/audit-release.py', '--output', audit_path])
    audited = read(audit_path)
    paths = [entry['path'] for entry in audited['manifest']]
    changed = unpublished_changes(settings['branch'])
    if not significant(changed):
        raise RuntimeError('No significant unpublished change was found.')
    version = next_version((ROOT / 'VERSION').read_text().strip())
    (ROOT / 'VERSION').write_text(version + '\n')
    for relative in VERSION_FILES:
        data = read(ROOT / relative)
        if relative == '.claude-plugin/marketplace.json':
            for plugin in data['plugins']:
                if plugin['name'] == 'tractanda':
                    plugin['version'] = version
        else:
            data['version'] = version
        write(ROOT / relative, data)
        os.chmod(ROOT / relative, 0o644)
    command([sys.executable, 'scripts/audit-release.py', '--output', audit_path])
    git('add', '--', *paths)
    command([sys.executable, 'scripts/audit-release.py', '--staged', '--output', CONTROL / 'staged-audit.json'])
    git('commit', '-m', f'Release {version}: {notes}')
    commit = git('rev-parse', 'HEAD')
    destination = CONTROL / version
    destination.mkdir()
    source = destination / 'source'
    git('worktree', 'add', '--detach', str(source), commit)
    state = {'version': version, 'commit': commit, 'tree': git('rev-parse', 'HEAD^{tree}'),
             'status': 'ready', 'createdAt': now(), 'steps': {}, 'directory': str(destination),
             'notes': notes, 'configuration': settings, 'delivery': delivery.public_fresh(),
             'plannedSteps': public_steps(settings)}
    write(destination / 'state.json', state)
    write(current_path, state)
    return state


def archive_notarization_evidence(state, new_commit):
    """Retain an old attempt before a revised payload creates a new receipt."""
    directory = Path(state['directory'])
    names = ('notarization', 'notarization.log', 'ticket-probe')
    present = [name for name in names if (directory / name).exists() or (directory / name).is_symlink()]
    if not present:
        (directory / 'notarization').mkdir(exist_ok=False)
        return None
    for name in present:
        if (directory / name).is_symlink():
            raise RuntimeError('Notarization evidence path is a symlink; refusing revision.')
    history = directory / 'notarization-history'
    if history.is_symlink() or (history.exists() and not history.is_dir()):
        raise RuntimeError('Notarization history path is unsafe; refusing revision.')
    history.mkdir(exist_ok=True)
    number = len(state.get('previousCandidates', [])) + 1
    destination = history / f'{number:04d}-{state["commit"][:12]}-to-{new_commit[:12]}'
    receipt = directory / 'notarization/notarization.json'
    if receipt.is_symlink():
        raise RuntimeError('Notarization receipt is a symlink; refusing revision.')
    details = read(receipt) if receipt.is_file() else {}
    package_sha = details.get('inputSHA256')
    candidates = [*state.get('previousCandidates', []), state]
    matching = [entry.get('commit') for entry in candidates
                if isinstance(package_sha, str) and re.fullmatch(r'[0-9a-f]{64}', package_sha)
                and entry.get('steps', {}).get('package', {}).get('result', {}).get('sha256') == package_sha]
    provenance = {
        'archivedAt': now(), 'controllerCommit': state['commit'], 'nextCommit': new_commit,
        'receiptOwnerCommit': matching[-1] if matching else None,
        'inputSHA256': package_sha, 'submissionID': details.get('submissionID'),
        'submissionState': details.get('submissionState'), 'archive': details.get('archive'),
        'receiptSHA256': sha(receipt) if receipt.is_file() else None, 'preserved': present,
    }
    destination.mkdir(exist_ok=False)
    write(destination / 'provenance.json', provenance)
    for name in present:
        (directory / name).rename(destination / name)
    (directory / 'notarization').mkdir(exist_ok=False)
    return str(destination)


def require_unpublished_version(state):
    """Require authenticated release visibility and conclusive tag/release absence."""
    repository = state['configuration']['repository']
    metadata = json.loads(command(['gh', 'api', 'repos/' + repository]))
    if not isinstance(metadata, dict) or metadata.get('permissions', {}).get('push') is not True:
        raise RuntimeError('Remote release visibility is uncertain; refusing revision.')
    tag = 'v' + state['version']
    releases = command(['gh', 'api', '--paginate', 'repos/' + repository + '/releases?per_page=100',
                        '--jq', '.[].tag_name']).splitlines()
    if any(not name or re.search(r'\s', name) for name in releases):
        raise RuntimeError('Remote release response is malformed; refusing revision.')
    if tag in releases:
        raise RuntimeError('A remote release already exists for this version; refusing revision.')
    remote = subprocess.run(['git', 'ls-remote', '--exit-code', '--tags',
        'https://github.com/' + repository + '.git', 'refs/tags/' + tag],
        capture_output=True, text=True, check=False, timeout=30)
    if remote.returncode == 0:
        raise RuntimeError('A public tag already exists for this version; refusing revision.')
    if remote.returncode != 2 or remote.stdout.strip() or remote.stderr.strip():
        raise RuntimeError('Remote tag absence is uncertain; refusing revision.')
    return {'verifiedAt': now(), 'remoteTag': tag, 'remoteReleaseAbsent': True}


def require_unpublished_ci_repair(state):
    """Permit a same-version repair only after an installed, unpublished CI failure."""
    required = {'verify', 'release-build', 'bundle', 'package', 'notarization',
                'artifacts', 'install', 'health', 'push'}
    if delivery.active(state): required.update(('install-authorization', 'cluster-acceptance'))
    if (state.get('status') != 'failed' or state.get('activeStep') != 'ci'
            or set(state.get('steps', {})) != required):
        raise RuntimeError('Only a terminal unpublished CI failure can revise an installed candidate.')
    runner_path = CONTROL / 'runner.json'
    if runner_path.is_symlink() or not runner_path.is_file():
        raise RuntimeError('Runner state is unavailable; refusing installed-candidate revision.')
    runner = read(runner_path)
    pid = runner.get('pid')
    if (runner.get('version') != state['version'] or runner.get('status') != 'failed'
            or not isinstance(runner.get('stoppedAt'), str) or type(pid) is not int or pid <= 0):
        raise RuntimeError('Runner termination is unproven; refusing installed-candidate revision.')
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    except OSError as error:
        raise RuntimeError('Runner presence is uncertain; refusing installed-candidate revision.') from error
    else:
        raise RuntimeError('A recorded runner process is still present; refusing revision.')
    current = Path(state['configuration']['softwareRoot']) / 'current/bundle-manifest.json'
    expected = state['steps']['bundle'].get('result', {}).get('manifestSHA256')
    if (not isinstance(expected, str) or not re.fullmatch(r'[0-9a-f]{64}', expected)
            or not current.is_file() or read(current).get('version') != state['version']
            or sha(current) != expected):
        raise RuntimeError('The live bundle does not match the failed installed candidate; refusing revision.')
    repository = state['configuration']['repository']
    runs = json.loads(command(['gh', 'run', 'list', '--repo', repository,
        '--workflow', 'verify.yml', '--commit', state['commit'], '--event', 'push',
        '--json', 'databaseId,status,conclusion,headSha']))
    if (not isinstance(runs, list) or not runs or not isinstance(runs[0], dict)
            or runs[0].get('headSha') != state['commit'] or runs[0].get('status') != 'completed'
            or runs[0].get('conclusion') != 'failure'):
        raise RuntimeError('A completed verification failure for this exact source is unproven.')
    return {**require_unpublished_version(state), 'failedCI': runs[0],
            'liveManifestSHA256': expected}


def require_public_ci_repair(state):
    """Repair a pushed v3 candidate only after terminal CI failure, before any publication/update."""
    required = set(PUBLIC_STEPS[:PUBLIC_STEPS.index('ci')])
    if (not delivery.public(state) or state.get('status') != 'failed' or state.get('activeStep') != 'ci'
            or set(state.get('steps', {})) != required):
        raise RuntimeError('Only terminal pre-publication CI failure permits public candidate revision.')
    runner = read(CONTROL / 'runner.json')
    pid = runner.get('pid')
    if (runner.get('version') != state['version'] or runner.get('status') != 'failed'
            or not isinstance(runner.get('stoppedAt'), str) or type(pid) is not int or pid <= 0):
        raise RuntimeError('Public candidate runner termination is unproven.')
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    except OSError as error:
        raise RuntimeError('Public candidate runner presence is uncertain.') from error
    else:
        raise RuntimeError('Public candidate runner remains present.')
    runs = json.loads(command(['gh', 'run', 'list', '--repo', state['configuration']['repository'],
        '--workflow', 'verify.yml', '--commit', state['commit'], '--event', 'push',
        '--json', 'databaseId,status,conclusion,headSha']))
    if (not runs or runs[0].get('headSha') != state['commit'] or runs[0].get('status') != 'completed'
            or runs[0].get('conclusion') != 'failure'):
        raise RuntimeError('A terminal CI failure for this public source commit is unproven.')
    return {**require_unpublished_version(state), 'failedCI': runs[0], 'gate': 'public-pre-update-ci'}


def require_unpublished_cluster_repair(state):
    """Permit explicit repair at the unaccepted cluster gate, without changing live state."""
    required = {'verify', 'release-build', 'bundle', 'package', 'notarization',
                'artifacts', 'install-authorization', 'install', 'health'}
    if (not delivery.active(state) or state.get('status') != 'paused'
            or state.get('activeStep') != 'cluster-acceptance'
            or set(state.get('steps', {})) != required
            or state['delivery'].get('acceptance')):
        raise RuntimeError('Only an installed candidate paused before cluster acceptance may use cluster repair.')
    authorization = delivery.verify_install(state)
    if authorization is None:
        raise RuntimeError('The installed candidate authorization is unproven; refusing cluster repair.')
    runner_path = CONTROL / 'runner.json'
    if runner_path.is_symlink() or not runner_path.is_file():
        raise RuntimeError('Runner termination is unproven; refusing cluster repair.')
    runner = read(runner_path)
    pid = runner.get('pid')
    if (runner.get('version') != state['version'] or runner.get('status') != 'paused'
            or not isinstance(runner.get('stoppedAt'), str) or type(pid) is not int or pid <= 0):
        raise RuntimeError('Runner termination is unproven; refusing cluster repair.')
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    except OSError as error:
        raise RuntimeError('Runner presence is uncertain; refusing cluster repair.') from error
    else:
        raise RuntimeError('A recorded runner is still present; refusing cluster repair.')
    current = Path(state['configuration']['softwareRoot']) / 'current/bundle-manifest.json'
    expected = state['steps']['bundle'].get('result', {}).get('manifestSHA256')
    health = state['steps']['health'].get('result', {})
    executable = health.get('server', {}).get('executableSHA256')
    if (not isinstance(expected, str) or not re.fullmatch(r'[0-9a-f]{64}', expected)
            or current.is_symlink() or not current.is_file() or sha(current) != expected
            or read(current).get('version') != state['version']
            or health.get('release') != str(current.parent.resolve())
            or not isinstance(executable, str) or not re.fullmatch(r'[0-9a-f]{64}', executable)
            or sha(current.parent / 'bin/tractanda') != executable):
        raise RuntimeError('The live bundle/health identity differs; refusing cluster repair.')
    return {**require_unpublished_version(state), 'liveManifestSHA256': expected,
            'liveExecutableSHA256': executable, 'installCandidateID': authorization['candidateID'],
            'gate': 'cluster-acceptance'}


def require_unpublished_cluster_descendant_repair(state):
    """Revise an uninstalled descendant while its archived cluster ancestor stays live."""
    allowed = {'verify', 'release-build', 'bundle', 'package', 'notarization', 'artifacts'}
    failed_before_replacement = (state.get('status') == 'failed' and state.get('activeStep') == 'install'
                                 and set(state.get('steps', {})) == allowed | {'install-authorization'}
                                 and delivery.verify_install(state) is not None)
    if (not delivery.active(state) or state.get('status') not in ('failed', 'paused')
            or not failed_before_replacement and (not set(state.get('steps', {})) <= allowed
                or state.get('activeStep') not in allowed | {'archive', 'install-authorization'}
                or state['delivery'].get('installAuthorization'))
            or state['delivery'].get('acceptance')):
        raise RuntimeError('Only a stopped, uninstalled cluster-repair descendant may be revised.')
    runner_path = CONTROL / 'runner.json'
    if runner_path.is_symlink() or not runner_path.is_file():
        raise RuntimeError('Descendant runner termination is unproven.')
    runner = read(runner_path)
    pid = runner.get('pid')
    if (runner.get('version') != state['version'] or runner.get('status') != state['status']
            or not isinstance(runner.get('stoppedAt'), str) or type(pid) is not int or pid <= 0):
        raise RuntimeError('Descendant runner termination does not match the candidate.')
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        pass
    except OSError as error:
        raise RuntimeError('Descendant runner presence is uncertain.') from error
    else:
        raise RuntimeError('Descendant runner is still present.')
    current = Path(state['configuration']['softwareRoot']) / 'current/bundle-manifest.json'
    if current.is_symlink() or not current.is_file():
        raise RuntimeError('Installed cluster ancestor manifest is unavailable.')
    manifest, digest = read(current), sha(current)
    ancestors = [a for a in state.get('previousCandidates', [])
                 if isinstance(a.get('unpublishedClusterRepair'), dict)
                 and a['unpublishedClusterRepair'].get('liveManifestSHA256') == digest]
    if len(ancestors) != 1:
        raise RuntimeError('Installed cluster-repair ancestor is missing or ambiguous.')
    ancestor = ancestors[0]
    saved = ancestor['unpublishedClusterRepair']
    required = allowed | {'install-authorization', 'install', 'health'}
    if (set(ancestor.get('steps', {})) != required or saved.get('gate') != 'cluster-acceptance'
            or saved.get('remoteReleaseAbsent') is not True or saved.get('remoteTag') != 'v' + state['version']
            or manifest.get('version') != state['version']
            or manifest.get('sourceCommit') != ancestor.get('commit')
            or ancestor.get('delivery', {}).get('acceptance')):
        raise RuntimeError('Archived cluster ancestor proof is inconsistent.')
    authorization = ancestor['delivery']['installAuthorization']
    history = Path(ancestor['deliveryEvidence'])
    expected_history = Path(state['directory']) / 'delivery-history'
    if history.parent != expected_history or any(p.is_symlink() for p in (expected_history, history, history / 'install-evidence')):
        raise RuntimeError('Archived cluster authorization escaped its retained history.')
    proof_path = history / 'install-evidence' / (authorization['sha256'] + '.json')
    value, _raw, fingerprint = delivery.json_input(proof_path)
    candidate = value.get('candidate', {})
    if (fingerprint['sha256'] != authorization['sha256']
            or value.get('profile') != 'tractanda.release-install-authorization.v1'
            or value.get('candidateID') != saved.get('installCandidateID')
            or value['candidateID'] != authorization.get('candidateID')
            or value['candidateID'] != delivery.digest(delivery.canonical(candidate))
            or candidate.get('commit') != ancestor['commit'] or candidate.get('version') != state['version']
            or candidate.get('macBundleManifestSHA256') != digest
            or candidate.get('installation') != {k: state['configuration'][k] for k in ('instance', 'softwareRoot')}
            or value.get('raven') != authorization.get('raven')
            or ancestor['steps']['install-authorization'].get('result') != authorization):
        raise RuntimeError('Archived cluster authorization bytes or candidate binding changed.')
    executable = current.parent / 'bin/tractanda'
    health = ancestor['steps']['health'].get('result', {})
    if (executable.is_symlink() or not executable.is_file()
            or sha(executable) != saved.get('liveExecutableSHA256')
            or health.get('server', {}).get('executableSHA256') != saved['liveExecutableSHA256']
            or health.get('release') != str(current.parent.resolve())):
        raise RuntimeError('Installed cluster ancestor executable/health identity changed.')
    git('merge-base', '--is-ancestor', ancestor['commit'], state['commit'])
    command(['/usr/bin/codesign', '--verify', '--strict', str(executable)])
    return {**require_unpublished_version(state), 'gate': 'cluster-acceptance-descendant',
            'installedAncestorCommit': ancestor['commit'], 'liveManifestSHA256': digest,
            'liveExecutableSHA256': saved['liveExecutableSHA256'],
            'archivedAuthorizationSHA256': fingerprint['sha256'],
            'failedBeforeReplacement': failed_before_replacement}


def require_ready_ci_descendant_repair(state):
    """Continue source-first repair while its proven installed ancestor stays pinned."""
    if state.get('status') != 'ready' or state.get('steps') != {}:
        raise RuntimeError('Only a zero-gate READY source-first descendant may continue repair.')
    if not isinstance(state.get('commit'), str) or not re.fullmatch(r'[0-9a-f]{40}', state['commit']):
        raise RuntimeError('The source-first descendant commit is invalid.')
    current = Path(state['configuration']['softwareRoot']) / 'current/bundle-manifest.json'
    if current.is_symlink() or not current.is_file():
        raise RuntimeError('The installed ancestor manifest is unavailable.')
    manifest, digest = read(current), sha(current)
    ancestors = [entry for entry in state.get('previousCandidates', [])
                 if entry.get('steps', {}).get('bundle', {}).get('result', {}).get('manifestSHA256') == digest
                 and isinstance(entry.get('unpublishedCIRepair'), dict)]
    if len(ancestors) != 1:
        raise RuntimeError('The installed unpublished-CI ancestor is missing or ambiguous.')
    ancestor = ancestors[0]
    saved = ancestor['unpublishedCIRepair']
    if (saved.get('liveManifestSHA256') != digest
            or saved.get('failedCI', {}).get('headSha') != ancestor.get('commit')
            or saved.get('remoteReleaseAbsent') is not True
            or saved.get('remoteTag') != 'v' + state['version']
            or manifest.get('sourceCommit') != ancestor.get('commit')):
        raise RuntimeError('The installed ancestor source identity/proof does not match.')
    # Reuse the existing terminal-runner, exact live pin and fresh remote absence gates.
    installed = {**state, 'commit': ancestor['commit'], 'steps': ancestor['steps'],
                 'status': 'failed', 'activeStep': 'ci', 'delivery': ancestor.get('delivery')}
    proof = require_unpublished_ci_repair(installed)
    git('merge-base', '--is-ancestor', ancestor['commit'], state['commit'])
    executable = current.parent / 'bin/tractanda'
    expected = [entry.get('sha256') for entry in manifest.get('files', [])
                if entry.get('path') == 'bin/tractanda']
    if (len(expected) != 1 or not isinstance(expected[0], str)
            or not re.fullmatch(r'[0-9a-f]{64}', expected[0])
            or executable.is_symlink() or not executable.is_file() or sha(executable) != expected[0]):
        raise RuntimeError('The installed ancestor executable differs from its signed inventory.')
    command(['/usr/bin/codesign', '--verify', '--strict', str(executable)])
    runs = json.loads(command(['gh', 'run', 'list', '--repo', state['configuration']['repository'],
        '--workflow', 'verify.yml', '--commit', state['commit'], '--event', 'push',
        '--json', 'databaseId,status,conclusion,headSha']))
    if (not isinstance(runs, list) or not runs or not isinstance(runs[0], dict)
            or runs[0].get('headSha') != state['commit'] or runs[0].get('status') != 'completed'
            or runs[0].get('conclusion') != 'failure'):
        raise RuntimeError('A terminal source-first CI failure for this exact descendant is unproven.')
    return {**proof, 'installedAncestorCommit': ancestor['commit'],
            'sourceFirstFailedCI': runs[0], 'liveExecutableSHA256': expected[0]}


def revise(state, notes):
    """Repair an unpublished candidate without replacing any live/published release."""
    if 'publish' in state['steps'] or state.get('status') == 'complete':
        raise RuntimeError('This candidate has been published; prepare a separate release after resolving it.')
    cluster_repair = (require_unpublished_cluster_repair(state)
                      if state.get('status') == 'paused' and state.get('activeStep') == 'cluster-acceptance' else None)
    repair_proof = (require_public_ci_repair(state) if delivery.public(state) and 'push' in state['steps']
                    else cluster_repair or (require_unpublished_ci_repair(state)
                    if any(name in state['steps'] for name in ('install', 'push')) else None))
    current = Path(state['configuration']['softwareRoot']) / 'current/bundle-manifest.json'
    if not repair_proof and current.exists() and read(current).get('version') == state['version']:
        repair_proof = (require_unpublished_cluster_descendant_repair(state)
                        if any(a.get('unpublishedClusterRepair') for a in state.get('previousCandidates', []))
                        else require_ready_ci_descendant_repair(state))
    if (ROOT / 'VERSION').read_text().strip() != state['version']:
        raise RuntimeError('The pending candidate version must be retained during repair.')
    audit_path = CONTROL / 'repair-audit.json'
    command([sys.executable, 'scripts/audit-release.py', '--output', audit_path])
    git('add', '--', *[entry['path'] for entry in read(audit_path)['manifest']])
    command([sys.executable, 'scripts/audit-release.py', '--staged'])
    git('commit', '-m', f'Fix pending {state["version"]}: {notes}')
    source = Path(state['directory']) / 'source'
    if git('status', '--porcelain', cwd=source):
        raise RuntimeError('The sealed checkout changed; resolve it before revising the candidate.')
    commit = git('rev-parse', 'HEAD')
    git('checkout', '--detach', commit, cwd=source)
    notarization_history = archive_notarization_evidence(state, commit)
    state.setdefault('previousCandidates', []).append({
        'commit': state['commit'], 'steps': state['steps'], 'error': state.get('error'),
        'notarizationEvidence': notarization_history,
        'unpublishedCIRepair': repair_proof if cluster_repair is None and (repair_proof or {}).get('gate') != 'cluster-acceptance-descendant' else None,
        'unpublishedClusterRepair': cluster_repair,
        'unpublishedClusterDescendantRepair': repair_proof if (repair_proof or {}).get('gate') == 'cluster-acceptance-descendant' else None,
        'delivery': state.get('delivery')})
    state['previousCandidates'][-1]['deliveryEvidence'] = delivery.archive_for_revision(state)
    was_public = delivery.public(state)
    state.update(commit=commit, tree=git('rev-parse', 'HEAD^{tree}'), steps={}, status='ready',
                 plannedSteps=public_steps(state['configuration']) if was_public else delivery.release_plan(RELEASE_STEPS),
                 notes=notes, delivery=delivery.public_fresh() if was_public else delivery.fresh())
    state.pop('error', None)
    state.pop('pauseReason', None)
    state.pop('activeStep', None)
    write(Path(state['directory']) / 'state.json', state)
    write(CONTROL / 'current.json', state)
    return state


class Pipeline:
    def __init__(self, state):
        self.state = state
        self.directory = Path(state['directory'])
        self.source = self.directory / 'source'
        self.settings = state['configuration']
        self.bundle = self.directory / f'tractanda-{state["version"]}-macos-arm64'
        self.package = self.directory / f'Tractanda-{state["version"]}-arm64.pkg'
        self.signed_package = self.directory / 'signed' / self.package.name
        self.archive = self.directory / (self.bundle.name + '.tar.gz')
        self.environment = {**os.environ, 'CLANG_MODULE_CACHE_PATH': str(self.source / '.build/module-cache')}
        self.disposable = None

    def retire_disposable(self):
        identity = self.state.pop('disposableStorage', None)
        if identity is not None:
            pending = self.state.setdefault('retiredDisposableStorage', [])
            if identity not in pending:
                pending.append(identity)
            self.save()

    def reconcile_disposable(self):
        pending = self.state.get('retiredDisposableStorage', [])
        remaining = []
        errors = []
        for identity in pending:
            if identity == self.state.get('disposableStorage'):
                remaining.append(identity)
                errors.append('Refusing to clean the active disposable run.')
                continue
            try:
                parent = (Path(self.settings['disposableRoot']) if identity.get('mount')
                          else self.directory / 'disposable-fallback')
                storage.dispose(identity, parent)
            except Exception as error:
                # Cleanup is best effort after the internal bundle checkpoint;
                # retain unknown or unavailable identities for later review.
                remaining.append(identity)
                errors.append(str(error))
        if pending:
            self.state['retiredDisposableStorage'] = remaining
            self.state['disposableCleanupErrors'] = errors
            self.save()

    def prepare_disposable(self):
        # Once the verified bundle is promoted, subsequent stages require only
        # internal inputs. Never reset notarization or any deployment checkpoint.
        if 'bundle' in self.state['steps']:
            self.retire_disposable()
            self.reconcile_disposable()
            return
        self.reconcile_disposable()
        configured_root = self.settings.get('disposableRoot')
        if configured_root:
            candidate = storage.physical(configured_root)
            for protected in (storage.physical(self.directory), storage.physical(ROOT)):
                if candidate == protected or candidate in protected.parents or protected in candidate.parents:
                    raise RuntimeError('Disposable root must not overlap the source or release control directory.')
        fallback = self.directory / 'disposable-fallback'
        if not fallback.exists():
            fallback.mkdir(mode=0o700)
        storage.private_directory(fallback)
        identity = self.state.get('disposableStorage')
        if identity:
            try:
                resumed = resumed_storage_identity(identity, self.settings)
                if resumed['device'] != identity['device']:
                    self.state.setdefault('disposableRemounts', []).append({
                        'at': now(), 'previousDevice': identity['device'], 'device': resumed['device'],
                        'volumeUUID': resumed['volumeUUID'], 'inode': resumed['inode']})
                    self.state['disposableStorage'] = identity = resumed
                    self.save()
            except (OSError, RuntimeError, subprocess.SubprocessError):
                self.retire_disposable()
                identity = None
                self.state['steps'].pop('release-build', None)
        if identity is None:
            self.state['steps'].pop('release-build', None)
            identity = storage.select(self.settings, fallback)
            self.state['disposableStorage'] = identity
            self.save()
        self.disposable = Path(identity['path'])
        fs = os.statvfs(self.disposable)
        if fs.f_frsize <= 0 or fs.f_bavail * fs.f_frsize < storage.RESERVE:
            raise RuntimeError('Disposable volume lacks the 10 GiB free-space reserve.')
        self.environment['CLANG_MODULE_CACHE_PATH'] = str(self.disposable / 'module-cache')
        self.environment['TRACTANDA_TEST_SCRATCH'] = str(self.disposable / 'verification')
        temporary = self.disposable / 'tmp'
        temporary.mkdir(mode=0o700, exist_ok=True)
        storage.private_directory(temporary)
        self.environment['TMPDIR'] = str(temporary)

    def verify_disposable(self):
        if self.disposable is not None:
            storage.verify(self.state['disposableStorage'])

    def swift_scratch(self, component):
        return ['--scratch-path', str(self.disposable / component)] if self.disposable is not None else []

    def save(self):
        self.state['updatedAt'] = now()
        write(self.directory / 'state.json', self.state)
        write(CONTROL / 'current.json', self.state)

    def run_command(self, name, args, cwd=None):
        self.verify_disposable()
        self.state['activeStep'] = name
        self.state['activeStepStartedAt'] = now()
        self.state['status'] = 'running'
        self.save()
        print(name, flush=True)
        with (self.directory / (name + '.log')).open('a') as log:
            log.write('\n' + now() + ' ' + shlex.join(map(str, args)) + '\n')
            log.flush()
            if self.disposable is None:
                subprocess.run(list(map(str, args)), cwd=cwd or self.source, env=self.environment,
                               stdout=log, stderr=subprocess.STDOUT, check=True)
            else:
                # Isolate only our own child process tree so loss of its selected
                # volume can stop it without touching other jobs or services.
                child = subprocess.Popen(list(map(str, args)), cwd=cwd or self.source, env=self.environment,
                                         stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
                try:
                    while True:
                        try:
                            code = child.wait(timeout=2)
                            break
                        except subprocess.TimeoutExpired:
                            self.verify_disposable()
                    self.verify_disposable()
                    if code:
                        raise subprocess.CalledProcessError(code, args)
                except BaseException:
                    if child.poll() is None:
                        try:
                            os.killpg(child.pid, signal.SIGTERM)
                        except ProcessLookupError:
                            pass
                        try:
                            child.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            try:
                                os.killpg(child.pid, signal.SIGKILL)
                            except ProcessLookupError:
                                pass
                            child.wait()
                    raise
        self.verify_disposable()

    def step(self, name, action):
        if name not in self.state['steps']:
            result = action()
            self.state['steps'][name] = {'completedAt': now(), 'result': result}
            self.save()
            if name == 'bundle':
                self.disposable = None
                if 'TMPDIR' in os.environ:
                    self.environment['TMPDIR'] = os.environ['TMPDIR']
                else:
                    self.environment.pop('TMPDIR', None)
                self.environment.pop('TRACTANDA_TEST_SCRATCH', None)
                self.environment['CLANG_MODULE_CACHE_PATH'] = str(self.source / '.build/module-cache')
                self.retire_disposable()
                self.reconcile_disposable()

    def linux_context(self):
        # Use the candidate's existing source capture/configuration algorithm.
        if (git('rev-parse', 'HEAD', cwd=self.source) != self.state['commit']
                or git('rev-parse', 'HEAD^{tree}', cwd=self.source) != self.state['tree']
                or git('status', '--porcelain', cwd=self.source)):
            raise RuntimeError('Linux receipts require the unchanged sealed candidate checkout.')
        spec = importlib.util.spec_from_file_location('candidate_linux_producer', self.source / 'scripts/produce-linux-payload.py')
        producer = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(producer)
        build_os = producer.B.PRIMARY_BUILD_OS
        return {'files': producer.source_rows(), 'buildOS': build_os,
                'sourceRoot': str(self.source), 'sourceRoots': producer.SOURCE_ROOTS,
                'sourceFiles': producer.SOURCE_FILES, 'publicRoots': producer.B.PUBLIC,
                'sourceSkip': sorted(producer.SKIP),
                'components': {arch: producer.require_admitted(arch, build_os) for arch in delivery.ARCHES},
                'flags': {arch: producer.core_build_flags(arch, build_os) for arch in delivery.ARCHES}}

    def install_gate(self):
        self.state['activeStep'] = 'install-authorization'
        accepted = delivery.verify_install(self.state)
        if accepted is None:
            self.state.update(status='paused', pauseReason='Verify candidate compatibility/maintenance and current installation identity, then use explicit allow-install and run.',
                              installCandidateID=delivery.install_challenge(self.state)['candidateID'])
            self.save()
            return False
        self.state['steps']['install-authorization'] = {'completedAt': now(), 'result': accepted}
        self.save()
        return True

    def cluster_gate(self):
        self.state['activeStep'] = 'cluster-acceptance'
        accepted = delivery.verify_acceptance(self.state)
        if accepted is None:
            self.state.update(status='paused', pauseReason='Complete the ordered Raven/Stash checks, then use explicit accept-cluster and run.',
                              clusterCandidateID=delivery.challenge(self.state)['candidateID'])
            self.save()
            return False
        self.state['steps']['cluster-acceptance'] = {'completedAt': now(), 'result': accepted}
        self.save()
        return True

    def helper_build_directory(self, role):
        if role not in ('embeddings', 'documents'):
            raise RuntimeError('Unknown optional runtime helper.')
        pointer = self.directory / 'runtime-helper-paths.json'
        paths = json.loads(pointer.read_text()) if pointer.exists() else {}
        if role not in paths:
            mode = self.environment.get('TRACTANDA_VMLX_SOURCE', 'public')
            if mode == 'local':
                spec = importlib.util.spec_from_file_location('release_vmlx_source', ROOT / 'scripts/vmlx-source.py')
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                base = module.scratch(module.shared_home())
                selected = base / ('release-' + self.directory.name + '-' + role)
            elif mode in ('public', 'upstream'):
                selected = (self.disposable or self.directory) / ('runtime-' + role)
            else:
                raise RuntimeError('Choose local, public or upstream runtime source explicitly.')
            paths[role] = str(selected)
            write(pointer, paths)
        return Path(paths[role])

    def helper_build_result(self, role):
        directory = self.helper_build_directory(role)
        result = json.loads((directory / 'result.json').read_text())
        artifact = Path(result['artifact']['path'])
        stage = (directory / 'artifacts').resolve(strict=True)
        runtime = directory / 'runtime-source.json'
        if (result.get('status') != 'COMPILED_NOT_RUNTIME_ADMITTED_NOT_MODEL_QUALIFIED'
                or result.get('component') != role or artifact != artifact.resolve(strict=True)
                or not artifact.is_relative_to(stage)
                or artifact.is_symlink() or sha(artifact) != result['artifact']['sha256']
                or json.loads(runtime.read_text()) != result['runtimeSource']):
            raise RuntimeError('Optional helper does not match its actual isolated compiler/source result.')
        spec = importlib.util.spec_from_file_location('release_vmlx_source', ROOT / 'scripts/vmlx-source.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.validate_receipt(result['runtimeSource'])
        if module.snapshot_files(directory / 'artifacts') != result['artifact']['files']:
            raise RuntimeError('Optional helper resource closure changed after compilation.')
        return result, runtime

    def build_runtime_helper(self, role):
        directory = self.helper_build_directory(role)
        if not (directory / 'result.json').exists():
            mode = self.environment.get('TRACTANDA_VMLX_SOURCE', 'public')
            if mode not in ('local', 'public', 'upstream'):
                raise RuntimeError('Choose local, public or upstream runtime source explicitly.')
            args = [sys.executable, 'scripts/build-vmlx-helper.py', '--component', role,
                    '--source', mode, '--work', str(directory)]
            if mode == 'local':
                spec = importlib.util.spec_from_file_location('release_vmlx_source', ROOT / 'scripts/vmlx-source.py')
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                args += ['--shared-root', str(module.shared_home())]
            if directory.exists():
                if (directory / 'resolved-build.json').exists():
                    args.append('--reuse-resolved')
                else:
                    directory.rename(directory.with_name(directory.name + '.incomplete-' + str(time.time_ns())))
            self.run_command('release-build-' + role, args)
        return self.helper_build_result(role)

    def verify_document_model(self, directory, evidence):
        proof = json.loads(command([sys.executable, 'scripts/validate-docling-model.py', str(directory)],
                                   cwd=self.source, env=self.environment))
        if proof.get('status') != 'verified' or proof.get('fileCount') != 14:
            raise RuntimeError('Pinned document model validation did not complete.')
        write(self.directory / evidence, proof)

    def build(self):
        self.environment, metal_receipt = select_metal_toolchain(self.environment)
        write(self.directory / 'metal-toolchain-selection.json', metal_receipt)
        self.run_command('release-build', ['swift', 'build', '-c', 'release', '--disable-sandbox',
                                        '--disable-automatic-resolution', *self.swift_scratch('swift-root')])
        # The provider is part of this source snapshot too. Reusing an installed
        # helper can silently pair an old runtime/model profile with new weights.
        embedding, _ = self.build_runtime_helper('embeddings')
        smoke = ['sh', 'scripts/validate-granite-runtime.sh',
                 embedding['artifact']['path'], self.settings['modelDirectory']]
        if embedding['runtimeSource']['mode'] == 'local':
            spec = importlib.util.spec_from_file_location('release_vmlx_source', ROOT / 'scripts/vmlx-source.py')
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            smoke = module.lock_command(smoke, module.shared_home())
        self.run_command('release-build', smoke)

        self.verify_document_model(self.settings['documentModelDirectory'], 'document-model-input.json')
        document, _ = self.build_runtime_helper('documents')
        write(self.directory / 'runtime-helper-builds.json', {
            'embeddings': embedding, 'documents': document,
            'qualification': 'Separate finite source admissions are required by packaging.'})

    def assemble(self):
        if self.bundle.exists():
            self.bundle.rename(self.bundle.with_name(self.bundle.name + '.incomplete-' + str(os.getpid())))
        products = command(['swift', 'build', '-c', 'release', '--show-bin-path', *self.swift_scratch('swift-root')], cwd=self.source,
                           env=self.environment)
        embedding, embedding_source = self.helper_build_result('embeddings')
        document, document_source = self.helper_build_result('documents')
        s = self.settings
        output_bundle = self.disposable / self.bundle.name if self.disposable else self.bundle
        if output_bundle != self.bundle and output_bundle.exists():
            output_bundle.rename(output_bundle.with_name(output_bundle.name + '.incomplete-' + str(time.time_ns())))
        self.run_command('bundle', [sys.executable, 'scripts/package-macos.py', '--build-products', products,
            '--output', output_bundle, '--version', self.state['version'], '--sign-identity', s['applicationIdentity'],
            '--embeddings-host', embedding['artifact']['path'],
            '--embedding-runtime-source', str(embedding_source),
            '--document-converter', document['artifact']['path'],
            '--document-runtime-source', str(document_source)])
        if output_bundle != self.bundle:
            self.promote_bundle(output_bundle)
        bundle_manifest = json.loads((self.bundle / 'bundle-manifest.json').read_text(encoding='utf-8'))
        catalog = self.bundle / 'models/manifest.json'
        if (bundle_manifest.get('modelProvisioningManifestPath') != 'models/manifest.json'
                or bundle_manifest.get('modelProvisioningManifestSHA256') != sha(catalog)):
            raise RuntimeError('Slim release bundle does not bind the pinned model artifact catalog.')
        self.run_command('bundle-skills', [sys.executable, 'scripts/verify-release-skills.py', '--bundle', self.bundle])
        return {'manifestSHA256': sha(self.bundle / 'bundle-manifest.json')}

    def promote_bundle(self, source):
        self.verify_disposable()
        size = sum(p.stat().st_size for p in source.rglob('*') if p.is_file() and not p.is_symlink())
        fs = os.statvfs(self.directory)
        if fs.f_frsize <= 0 or fs.f_bavail * fs.f_frsize < size + storage.RESERVE:
            raise RuntimeError('Internal bundle promotion would violate the 10 GiB reserve.')
        staging = self.bundle.with_name(self.bundle.name + '.incomplete-' + str(time.time_ns()))
        self.run_command('bundle-promote', ['/usr/bin/ditto', str(source), str(staging)], self.directory)
        self.verify_disposable()
        source_paths = {item.relative_to(source) for item in source.rglob('*')}
        if source_paths != {item.relative_to(staging) for item in staging.rglob('*')}:
            raise RuntimeError('Bundle promotion changed its inventory.')
        for relative in source_paths:
            item = source / relative
            target = staging / relative
            if (item.lstat().st_mode & 0o7777) != (target.lstat().st_mode & 0o7777):
                raise RuntimeError('Bundle promotion changed file modes.')
            if item.is_symlink():
                if not target.is_symlink() or os.readlink(item) != os.readlink(target):
                    raise RuntimeError('Bundle promotion changed a symlink.')
            elif item.is_file() and (not target.is_file() or sha(item) != sha(target)):
                raise RuntimeError('Bundle promotion changed file contents.')
        self.verify_disposable()
        staging.rename(self.bundle)

    def verify_promoted_bundle(self):
        """Check the checkpoint-bound internal candidate before external effects."""
        manifest_path = self.bundle / 'bundle-manifest.json'
        expected_manifest = self.state['steps']['bundle']['result']['manifestSHA256']
        if manifest_path.is_symlink() or sha(manifest_path) != expected_manifest:
            raise RuntimeError('The promoted bundle manifest is missing or changed.')
        manifest = read(manifest_path)
        expected = set()
        for row in manifest['files']:
            name = row['path']
            if not isinstance(name, str) or not name or name.startswith('/') or any(x in ('', '.', '..') for x in name.split('/')):
                raise RuntimeError('Unsafe path in promoted bundle manifest.')
            if name in expected or name == 'bundle-manifest.json':
                raise RuntimeError('Duplicate path in promoted bundle manifest.')
            expected.add(name)
            path = self.bundle / name
            if any(part.is_symlink() for part in (path, *path.parents) if part != self.bundle.parent):
                raise RuntimeError('Symlink in promoted bundle path.')
            if (not path.is_file() or path.stat().st_size != row['size']
                    or path.stat().st_mode & 0o777 != row['mode'] or sha(path) != row['sha256']):
                raise RuntimeError('The promoted bundle payload is missing or changed: ' + name)
        actual = set()
        for path in self.bundle.rglob('*'):
            if path.is_symlink():
                raise RuntimeError('Symlink in promoted bundle.')
            if path.is_file():
                actual.add(path.relative_to(self.bundle).as_posix())
            elif not path.is_dir():
                raise RuntimeError('Unsupported promoted bundle entry.')
        if actual != expected | {'bundle-manifest.json'}:
            raise RuntimeError('The promoted bundle inventory changed.')

    def build_package(self):
        self.signed_package.parent.mkdir(parents=True, exist_ok=True)
        if self.signed_package.exists():
            self.signed_package.rename(self.signed_package.with_name(
                self.signed_package.name + '.incomplete-' + str(os.getpid())))
        self.run_command('package', [sys.executable, 'scripts/build-macos-pkg.py', '--bundle', self.bundle,
                                    '--output', self.signed_package, '--sign-identity', self.settings['installerIdentity']])
        return {'sha256': sha(self.signed_package)}

    def notarize_package(self):
        if sha(self.signed_package) != self.state['steps']['package']['result']['sha256']:
            raise RuntimeError('The signed package changed before notarization.')
        evidence = self.directory / 'notarization'
        self.run_command('notarization', [sys.executable, 'scripts/notarize-macos.py',
            '--package', self.signed_package, '--output', self.package,
            '--application-identity', self.settings['applicationIdentity'],
            '--wrapper-executable', self.bundle / 'bin' / 'tractanda',
            '--expected-team-id', self.settings['developerTeamID'],
            '--evidence-directory', evidence])
        receipt = read(evidence / 'notarization.json')
        if not receipt.get('notarized') or receipt.get('outputSHA256') != sha(self.package):
            raise RuntimeError('Notarization did not produce a verified final package.')
        return {'submissionID': receipt['submissionID'], 'sha256': receipt['outputSHA256'],
                'notarized': True, 'teamID': receipt['teamID']}

    def package_artifacts(self):
        self.verify_notarization()
        if self.archive.exists():
            self.archive.rename(self.archive.with_name(self.archive.name + '.incomplete-' + str(os.getpid())))
        self.run_command('archive', ['/usr/bin/tar', '--no-xattrs', '--no-acls', '--no-fflags', '--no-mac-metadata',
                                    '-czf', self.archive, '-C', self.directory, self.bundle.name])
        checksums = {p.name: sha(p) for p in (self.archive, self.package)}
        if delivery.active(self.state):
            checksums.update(delivery.verify_linux(self.state, self.linux_context()))
        if delivery.public(self.state):
            checksums['apt-site.tar.gz'] = sha(self.directory / 'apt-site.tar.gz')
        (self.directory / 'SHA256SUMS').write_text(publication_checksums(checksums, self.state.get('delivery', {}).get('linuxAssets', [])))
        return checksums

    def verify_notarization(self):
        receipt = self.state['steps'].get('notarization', {}).get('result', {})
        if receipt.get('notarized') is not True or receipt.get('sha256') != sha(self.package):
            raise RuntimeError('A verified notarized package is required before installation or publication.')
        self.run_command('gatekeeper', ['xcrun', 'stapler', 'validate', self.package])
        self.run_command('gatekeeper', ['/usr/sbin/spctl', '--assess', '--type', 'install', '--verbose=4', self.package])

    def verify_artifacts(self):
        if sha(self.bundle / 'bundle-manifest.json') != self.state['steps']['bundle']['result']['manifestSHA256']:
            raise RuntimeError('The prepared bundle manifest changed.')
        for name, expected in self.state['steps']['artifacts']['result'].items():
            if Path(name).name != name:
                raise RuntimeError('Unsafe release artifact name.')
            if sha(self.directory / name) != expected:
                raise RuntimeError('The prepared release artifact changed: ' + name)
        if delivery.active(self.state):
            linux = delivery.verify_linux(self.state, self.linux_context())
            expected = self.state['steps']['artifacts']['result']
            if any(expected.get(name) != value for name, value in linux.items()):
                raise RuntimeError('Both bound Linux assets must be in the release inventory.')
            sums = publication_checksums(expected, self.state.get('delivery', {}).get('linuxAssets', []))
            if (self.directory / 'SHA256SUMS').read_text() != sums:
                raise RuntimeError('Release checksums changed.')

    def install(self):
        if not delivery.active(self.state):
            raise RuntimeError('Revise the pending legacy candidate explicitly to the current delivery contract.')
        self.verify_notarization()
        if delivery.public(self.state):
            self.verify_published_package()
        elif delivery.verify_install(self.state) is None:
            raise RuntimeError('Explicit candidate-bound allow-install is required before managed installation.')
        # Root authorization does not bypass macOS privacy protection for Documents.
        # Give the administrator process a private, verified temporary payload and cwd.
        with tempfile.TemporaryDirectory(prefix='tractanda-release-', dir='/private/var/tmp') as staging:
            staging = Path(staging)
            shutil.copyfile(self.source / 'scripts/activate-release.py', staging / 'activate.py')
            shutil.copyfile(self.source / 'scripts/canonical-format-guard.py', staging / 'canonical-format-guard.py')
            self.run_command('stage-install', ['/usr/bin/ditto', '--noextattr', '--norsrc',
                                              self.bundle, staging / 'bundle'])
            shutil.copyfile(self.package, staging / 'release.pkg')
            args = [sys.executable, '-B', str(staging / 'activate.py'), '--bundle', str(staging / 'bundle'),
                    '--software-root', self.settings['softwareRoot'], '--instance', self.settings['instance'],
                    '--manifest-sha256', self.state['steps']['bundle']['result']['manifestSHA256'],
                    '--package', str(staging / 'release.pkg'), '--package-sha256',
                    self.state['steps']['artifacts']['result'][self.package.name]]
            script = ('on run argv\n do shell script (item 1 of argv) with administrator privileges '
                      'altering line endings false\nend run')
            log = self.directory / 'install.log'
            before = log.stat().st_size if log.exists() else 0
            self.run_command('install', ['/usr/bin/osascript', '-e', script, shlex.join(args)], cwd=staging)
            with log.open('rb') as stream:
                end = stream.seek(0, os.SEEK_END)
                stream.seek(max(before, end - 128 * 1024))
                lines = stream.read().strip().splitlines()
            try:
                proof = json.loads(lines[-1])
                if (proof['status'] != 'passed' or proof['manifestSHA256'] !=
                        self.state['steps']['bundle']['result']['manifestSHA256']):
                    raise ValueError('Activation receipt differs from the signed bundle.')
                if 'documentIdentity' in proof:
                    return {'documentIdentity': proof['documentIdentity']}
                if not read(self.bundle / 'bundle-manifest.json').get('documentProfiles'):
                    return {}  # Earlier activation helpers did not report the selected profile.
                raise ValueError('Activation receipt lacks a document profile.')
            except (IndexError, KeyError, TypeError, ValueError) as error:
                raise RuntimeError('The privileged installer did not report an owned document profile.') from error

    def health(self):
        base = Path(self.settings['softwareRoot'])
        client = base / 'current/bin/tractanda'
        environment = {**os.environ, 'TRACTANDA_SERVER_USER': 'daemon'}
        socket = Path('/private/var/run/tractanda') / self.settings['instance'] / 'server.sock'
        info = json.loads(command([client, 'info', socket], env=environment))
        manifest = read(self.bundle / 'bundle-manifest.json')
        expected = next(f['sha256'] for f in manifest['files'] if f['path'] == 'bin/tractanda')
        expected_formats = manifest.get('canonicalFormats')
        if expected_formats is None or info.get('canonicalFormats') != expected_formats:
            raise RuntimeError('Runtime canonical reader/writer formats differ from the signed bundle.')
        if info.get('server', {}).get('executableSHA256') != expected:
            raise RuntimeError('The live native server does not match the prepared signed executable.')
        release = base / 'current'
        if sha(release / 'bundle-manifest.json') != sha(self.bundle / 'bundle-manifest.json'):
            raise RuntimeError('The shared client pin does not match this release.')
        semantic = None
        if manifest.get('embedding'):
            semantic = json.loads(command([client, 'call', socket, 'TractandaSemantic/status', '{}'],
                                          env=environment))
            if not semantic.get('enabled') or semantic.get('model') != manifest['embedding']['model']:
                raise RuntimeError('The live semantic configuration does not match the bundled model.')
        observed = info.get('documentExtraction') or {}
        installation = self.state['steps'].get('install', {}).get('result') or {}
        if 'documentIdentity' in installation and observed.get('identity') != installation['documentIdentity']:
            raise RuntimeError('Running document identity differs from the selected installation profile.')
        if 'documentIdentity' in installation and installation['documentIdentity'] is None:
            if observed.get('state') != 'unavailable' or observed.get('executableSHA256') is not None:
                raise RuntimeError('The installed instance does not report its preserved disabled document profile.')
        elif manifest.get('documentExtraction'):
            documents = [manifest['documentExtraction'], *manifest.get('documentProfiles', {}).values()]
            document = next((entry for entry in documents if entry['identity'] == observed.get('identity')), None)
            if document is None:
                raise RuntimeError('Running document identity is absent from the signed payload.')
            expected_converter = next(f['sha256'] for f in manifest['files']
                                      if f['path'] == document['converterPath'])
            if (observed.get('state') not in ('configured', 'awaitingModel')
                    or observed.get('executableSHA256') != expected_converter
                    or observed.get('requiresPreparedInput') is not False
                    or info.get('documentJobs', {}).get('protocol') != document['workerProtocol']
                    or (document.get('workerPoolProtocol') is not None
                        and info.get('documentJobs', {}).get('workerPoolProtocol') != document['workerPoolProtocol'])):
                raise RuntimeError('Running document configuration differs from the signed payload.')
        return {'documentExtraction': info.get('documentExtraction'), 'server': info['server'], 'features': info.get('features'),
                'release': str(release.resolve()), 'semantic': semantic}

    def push(self):
        self.run_command('push', ['git', 'push', 'origin', self.state['commit'] + ':refs/heads/' + self.settings['branch']], self.source)

    def ci(self):
        runs = json.loads(command(['gh', 'run', 'list', '--repo', self.settings['repository'],
            '--workflow', 'verify.yml', '--commit', self.state['commit'], '--event', 'push',
            '--json', 'databaseId,status,conclusion,headSha']))
        if not runs or runs[0]['status'] != 'completed':
            if self.state.get('activeStep') != 'ci':
                self.state['activeStepStartedAt'] = now()
            self.state['status'] = 'waitingForCI'
            self.state['activeStep'] = 'ci'
            self.save()
            return False
        if runs[0]['conclusion'] != 'success':
            raise RuntimeError('GitHub verification did not pass: ' + str(runs[0]))
        self.state['steps']['ci'] = {'completedAt': now(), 'result': runs[0]}
        self.save()
        return True

    def wait_for_ci(self, timeout):
        deadline = time.monotonic() + timeout
        while not self.ci():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError('CI wait timed out; run the same script again to resume without rebuilding.')
            time.sleep(min(30, remaining))

    def publish(self):
        if not delivery.active(self.state):
            raise RuntimeError('Revise the pending legacy candidate explicitly to the current delivery contract.')
        self.verify_artifacts()
        self.verify_notarization()
        if not delivery.public(self.state) and delivery.verify_acceptance(self.state) is None:
            raise RuntimeError('Explicit candidate-bound cluster acceptance is required before publication.')
        repo, version = self.settings['repository'], self.state['version']
        tag = 'v' + version
        notes = self.directory / 'release-notes.md'
        notes.write_text(render_release_notes(
            (self.source / 'docs/github-release-template.md').read_text(), version,
            self.state['commit'], self.state['notes'], repo))
        probe = subprocess.run(['gh', 'release', 'view', tag, '--repo', repo, '--json', 'isDraft'],
                               capture_output=True, text=True)
        if probe.returncode:
            # A network failure must not be mistaken for permission to replace anything.
            self.run_command('release-create', ['gh', 'release', 'create', tag, '--repo', repo,
                '--target', self.state['commit'], '--draft', '--prerelease', '--title', 'Tractanda ' + version,
                '--notes-file', notes], ROOT)
        assets = release_info(repo, tag)
        if assets['target_commitish'] != self.state['commit']:
            raise RuntimeError('The draft/release targets a different source commit; refusing to modify it.')
        canonical = {**self.state['steps']['artifacts']['result'], 'SHA256SUMS': sha(self.directory / 'SHA256SUMS')}
        transport = publication_asset_names(canonical, self.state.get('delivery', {}).get('linuxAssets', []))
        local_names = {published: name for name, published in transport.items()}
        expected = {transport[name]: digest for name, digest in canonical.items()}
        existing = {asset['name']: asset for asset in assets['assets']}
        if len(existing) != len(assets['assets']):
            raise RuntimeError('Duplicate remote release asset names.')
        if delivery.active(self.state) and set(existing) - set(expected):
            raise RuntimeError('Unexpected remote asset outside the sealed release inventory.')
        # Keep pending uploads outside synced Documents: a sync client may rename an
        # artifact while an earlier large upload runs. Verify a private local snapshot.
        with tempfile.TemporaryDirectory(prefix='tractanda-upload-', dir='/private/tmp') as staging:
            fs = os.statvfs(staging)
            needed = sum((self.directory / local_names[name]).stat().st_size for name in expected if name not in existing)
            if fs.f_frsize <= 0 or fs.f_bavail * fs.f_frsize < needed + delivery.RESERVE:
                raise RuntimeError('Private upload staging capacity/reserve rejected.')
            pending = []
            for name, digest in expected.items():
                if name in existing:
                    if existing[name].get('digest') != 'sha256:' + digest:
                        raise RuntimeError('Existing remote asset differs; refusing to overwrite ' + name)
                else:
                    target = Path(staging) / name
                    shutil.copyfile(self.directory / local_names[name], target)
                    if sha(target) != digest:
                        raise RuntimeError('The upload staging copy differs: ' + name)
                    pending.append(target)
            for target in pending:
                self.run_command('upload-' + target.name, ['gh', 'release', 'upload', tag, target, '--repo', repo], ROOT)
        self.run_command('release-publish', ['gh', 'release', 'edit', tag, '--repo', repo,
                                          '--draft=false', '--prerelease', '--notes-file', notes], ROOT)
        remote = release_info(repo, tag)
        observed = {a['name']: a.get('digest') for a in remote['assets']}
        if (len(observed) != len(remote['assets']) or remote['draft']
                or delivery.active(self.state) and set(observed) != set(expected)
                or any(observed.get(name) != 'sha256:' + digest for name, digest in expected.items())):
            raise RuntimeError('Published asset verification failed.')
        return {'url': remote['html_url'], 'sha256': expected}

    def build_apt(self):
        fingerprint = (self.source / 'docs/apt/fingerprint.txt').read_text().strip()
        output = self.directory / 'apt-site/apt'
        args = [sys.executable, 'scripts/apt-repository.py', 'build', '--root', output,
                '--fingerprint', fingerprint, '--gpg', self.settings.get('aptGPG', 'gpg')]
        valid_until_days = self.settings.get('aptValidUntilDays')
        if valid_until_days is not None:
            args += ['--valid-until-days', str(valid_until_days)]
        for row in self.state['delivery']['linuxAssets']:
            args += ['--package', self.directory / row['name']]
        previous = self.directory / 'previous-pages'
        previous_key = self.settings.get('aptPreviousPublicKey')
        previous_fingerprint = self.settings.get('aptPreviousFingerprint')
        if bool(previous_key) != bool(previous_fingerprint):
            raise RuntimeError('APT rotation requires both reviewed previous public key and full fingerprint.')
        if not previous.exists():
            prior_args = [sys.executable, 'scripts/assemble-pages.py', '--output', previous,
                          '--repository', self.settings['repository'], '--for-retention']
            if previous_key: prior_args += ['--public-key', previous_key, '--fingerprint', previous_fingerprint]
            self.run_command('apt-previous', prior_args)
        if (previous / 'apt/repository.json').is_file():
            record = json.loads(command([sys.executable, 'scripts/apt-repository.py', 'verify',
                '--root', previous / 'apt', '--public-key', previous_key or self.source / 'docs/apt/tractanda-archive-keyring.asc',
                '--fingerprint', previous_fingerprint or fingerprint, '--gpg', self.settings.get('aptGPG', 'gpg'),
                '--for-retention'],
                cwd=self.source, env=self.environment))
            version = record['packages'][0]['Version']
            prior = [r for r in record['packages'] if r['Version'] == version]
            if len(prior) != 2 or {r['Architecture'] for r in prior} != set(delivery.ARCHES):
                raise RuntimeError('Previous signed APT snapshot has an ambiguous current architecture pair.')
            for row in prior:
                args += ['--previous-package', previous / 'apt' / row['Filename']]
        # The key lives outside the checkout. GNUPGHOME is inherited or explicitly
        # configured locally; no private key or passphrase enters release state.
        if self.settings.get('aptGNUPGHome'):
            self.environment['GNUPGHOME'] = self.settings['aptGNUPGHome']
        if output.exists():
            # Retain interrupted output as evidence; never publish a partial tree.
            output.rename(output.with_name('apt.incomplete-' + str(time.time_ns())))
        self.run_command('apt', args)
        if (output / 'tractanda-archive-keyring.asc').read_bytes() != (self.source / 'docs/apt/tractanda-archive-keyring.asc').read_bytes():
            raise RuntimeError('APT signing public key differs from the reviewed source key.')
        with tarfile.open(self.directory / 'apt-site.tar.gz', 'w:gz') as archive:
            archive.add(output, arcname='apt', recursive=True)
        return read(output / 'repository.json')

    def verify_published_source(self):
        # Fetch the actual public tag into a new ref, independently of local HEAD.
        tag = 'v' + self.state['version']
        ref = 'refs/tractanda-published/' + tag
        self.run_command('published-source', ['git', 'fetch', '--no-tags', 'origin',
                         'refs/tags/' + tag + ':' + ref], self.source)
        if (git('rev-parse', ref + '^{commit}', cwd=self.source) != self.state['commit']
                or git('rev-parse', ref + '^{tree}', cwd=self.source) != self.state['tree']):
            raise RuntimeError('Published GitHub source differs from the sealed source/skill snapshot.')
        self.run_command('published-source', [sys.executable, 'scripts/verify-release-skills.py'], self.source)
        return {'commit': self.state['commit'], 'tree': self.state['tree'], 'tag': tag,
                'skills': 'actual public tag equals sealed source tree'}

    def published_pages(self):
        repo = self.settings['repository']; tag = 'v' + self.state['version']
        published = release_info(repo, tag)
        published_at = published.get('published_at')
        expected = self.state['steps']['publish']['result']['sha256'].get('apt-site.tar.gz')
        assets = [a for a in published.get('assets', []) if a.get('name') == 'apt-site.tar.gz']
        if (published.get('draft') or published.get('tag_name') != tag or not published_at
                or not isinstance(expected, str) or not re.fullmatch(r'[0-9a-f]{64}', expected)
                or len(assets) != 1 or assets[0].get('digest') != 'sha256:' + expected
                or sha(self.directory / 'apt-site.tar.gz') != expected):
            raise RuntimeError('Published release or its APT asset differs from the sealed release.')
        # workflow_dispatch assembles the newest published APT-bearing release;
        # require that selection to be this release before accepting such a run.
        pages = json.loads(command(['gh', 'api', '--paginate', '--slurp',
                                    'repos/' + repo + '/releases?per_page=100']))
        releases = [r for page in pages for r in page if not r.get('draft') and r.get('published_at')
                    and any(a.get('name') == 'apt-site.tar.gz' for a in r.get('assets', []))]
        latest = max(releases, key=lambda r: r['published_at']) if releases else None
        runs = json.loads(command(['gh', 'run', 'list', '--repo', repo, '--workflow', 'manual.yml',
            '--limit', '100', '--json', 'databaseId,status,conclusion,headSha,headBranch,event,createdAt']))
        def instant(value):
            try:
                parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
                return parsed if parsed.utcoffset() is not None else None
            except (AttributeError, ValueError):
                return None
        published_time = instant(published_at)
        if published_time is None:
            raise RuntimeError('Published release timestamp is invalid.')
        runs = [r for r in runs if r.get('headSha') == self.state['commit']
                and instant(r.get('createdAt')) is not None and instant(r['createdAt']) >= published_time
                and ((r.get('event') == 'release' and r.get('headBranch') == tag)
                     or (r.get('event') == 'workflow_dispatch' and r.get('headBranch') == self.settings['branch']
                         and latest and latest.get('id') == published.get('id')))]
        runs.sort(key=lambda r: (instant(r['createdAt']), r['databaseId']), reverse=True)
        selected = runs[0] if runs else None
        intent = self.state.get('pagesDispatchIntent')
        if intent is not None:
            if (intent.get('commit') != self.state['commit'] or intent.get('tag') != tag
                    or intent.get('branch') != self.settings['branch'] or instant(intent.get('requestedAt')) is None):
                raise RuntimeError('Saved Pages dispatch intent differs from this candidate.')
            if (not latest or latest.get('id') != published.get('id') or self.settings['branch'] != 'main'
                    or command(['gh', 'api', 'repos/' + repo + '/git/ref/heads/main', '--jq', '.object.sha']) != self.state['commit']):
                raise RuntimeError('Release or remote main changed while Pages dispatch was pending.')
            # GitHub exposes run creation at one-second resolution.
            started = instant(intent['requestedAt']).replace(microsecond=0)
            matches = [r for r in runs if r['event'] == 'workflow_dispatch'
                       and instant(r['createdAt']) >= started
                       and (intent.get('runID') is None or r['databaseId'] == intent['runID'])]
            if len(matches) > 1:
                raise RuntimeError('Multiple Pages runs match an uncertain dispatch; inspect before continuing.')
            selected = matches[0] if matches else None
            if selected is not None and intent.get('runID') is None:
                intent['runID'] = selected['databaseId']
                self.save()
        if selected and selected.get('event') == 'workflow_dispatch' and selected.get('status') == 'completed' and selected.get('conclusion') != 'success':
            raise RuntimeError('The Pages manual dispatch failed: ' + str(selected['databaseId']))
        if selected is None or (selected.get('status') == 'completed' and selected.get('conclusion') != 'success'):
            if intent is None and any(r['event'] == 'workflow_dispatch' and r.get('status') == 'completed'
                                      and r.get('conclusion') != 'success' for r in runs):
                raise RuntimeError('A post-publication Pages manual dispatch failed; inspect before retry.')
            if not latest or latest.get('id') != published.get('id'):
                raise RuntimeError('A newer APT-bearing release prevents Pages fallback for this candidate.')
            branch = self.settings['branch']
            if branch != 'main' or command(['gh', 'api', 'repos/' + repo + '/git/ref/heads/' + branch,
                                            '--jq', '.object.sha']) != self.state['commit']:
                raise RuntimeError('Remote main differs from the release commit; refusing Pages dispatch.')
            if intent is None:
                intent = {'commit': self.state['commit'], 'tag': tag, 'branch': branch, 'requestedAt': now()}
                self.state['pagesDispatchIntent'] = intent
                self.save()  # A crash or uncertain response must never trigger a second dispatch.
                try:
                    dispatched = subprocess.run(['gh', 'workflow', 'run', 'manual.yml', '--repo', repo, '--ref', branch],
                                                text=True, capture_output=True)
                    intent['exitCode'] = dispatched.returncode
                    match = re.search(r'https://github\.com/' + re.escape(repo) + r'/actions/runs/(\d+)(?:\s|$)', dispatched.stdout)
                    if match:
                        intent['runID'] = int(match.group(1)); intent['runURL'] = match.group(0).strip()
                    if dispatched.returncode:
                        intent['diagnostic'] = dispatched.stderr.strip()
                except OSError as error:
                    intent['diagnostic'] = str(error)
                self.save()
            self.state.update(status='waitingForPages', activeStep='pages',
                              pauseReason='Waiting for the recorded Pages dispatch; no duplicate dispatch will be sent.')
            self.save()
            return None
        try:
            self.run_command('pages', ['gh', 'run', 'watch', str(selected['databaseId']), '--repo', repo, '--exit-status'], ROOT)
        except subprocess.CalledProcessError:
            self.state.update(status='waitingForPages', activeStep='pages',
                              pauseReason='Waiting to recheck the Pages run after watch did not succeed.')
            self.save()
            return None
        site = 'https://' + repo.split('/')[0].lower() + '.github.io/' + repo.split('/')[1] + '/'
        wanted = {'apt/dists/preview/InRelease', 'apt/dists/preview/main/binary-amd64/Packages.xz',
                  'apt/dists/preview/main/binary-arm64/Packages.xz', 'apt/tractanda-archive-keyring.asc'}
        paths = {'index.html': (self.source / 'docs/index.html').read_bytes()}
        with tarfile.open(self.directory / 'apt-site.tar.gz', 'r:gz') as archive:
            for member in archive:
                name = member.name.removeprefix('./')
                if name in wanted:
                    if name in paths or not member.isfile() or member.size > 32 * 1024 * 1024:
                        raise RuntimeError('Published APT archive contains invalid or duplicate site metadata.')
                    paths[name] = archive.extractfile(member).read()
        if set(paths) != wanted | {'index.html'}:
            raise RuntimeError('Published APT archive lacks required site metadata.')
        try:
            for name, local in paths.items():
                data = subprocess.check_output(['/usr/bin/curl', '--fail', '--silent', '--show-error', '--location',
                                                '--max-filesize', str(len(local) + 1),
                                                '--header', 'Cache-Control: no-cache', site + name])
                if data != local:
                    raise ValueError('Published Pages bytes differ: ' + name)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            self.state.update(status='waitingForPages', activeStep='pages', pauseReason=str(error))
            self.save()
            return None
        return {'runID': selected['databaseId'], 'event': selected['event'], 'headSha': selected['headSha'],
                'headBranch': selected['headBranch'], 'createdAt': selected['createdAt'],
                'releaseTag': tag, 'aptAssetSHA256': expected, 'url': site + 'apt/'}

    def verify_published_package(self):
        published = self.state['steps'].get('publish', {}).get('result', {})
        if ('published-source' not in self.state['steps'] or 'pages' not in self.state['steps']
                or published.get('sha256', {}).get(self.package.name) != sha(self.package)):
            raise RuntimeError('Published source, Pages and exact package must be verified before update.')
        target = self.directory / 'published-download'
        target.mkdir(exist_ok=True)
        downloaded = target / self.package.name
        if not downloaded.exists():
            self.run_command('download-published-package', ['gh', 'release', 'download', 'v' + self.state['version'],
                '--repo', self.settings['repository'], '--pattern', self.package.name, '--dir', target], ROOT)
        if sha(downloaded) != published['sha256'][self.package.name]:
            raise RuntimeError('Downloaded published package differs from sealed release.')
        # install() stages this downloaded artifact, rather than a private package.
        self.package = downloaded

    def cleanup(self):
        removed = []
        stale = list(self.directory.glob('*.incomplete-*'))
        stale += list(self.signed_package.parent.glob('*.incomplete-*'))
        if self.signed_package.exists():
            stale.append(self.signed_package)
        for path in stale:
            if path.is_symlink():
                path.unlink()
            elif path.is_dir():
                shutil.rmtree(path)
            else:
                path.unlink()
            removed.append(path.relative_to(self.directory).as_posix())
        return {'removedStagingArtifacts': removed, 'installedRetention': 'active and one previous; other databases retain their pins'}

    def run(self, ci_timeout=3600):
        if self.state['status'] == 'complete':
            self.retire_disposable()
            self.reconcile_disposable()
            return
        if not delivery.active(self.state):
            raise RuntimeError('Revise the pending legacy candidate explicitly to the current Linux/cluster delivery contract.')
        if delivery.public(self.state):
            return self.run_public(ci_timeout)
        self.state.pop('error', None)
        self.state.pop('pauseReason', None)
        if git('rev-parse', 'HEAD', cwd=self.source) != self.state['commit'] or git('status', '--porcelain', cwd=self.source):
            raise RuntimeError('The sealed source checkout changed; refusing to release an unverified tree.')
        self.prepare_disposable()
        self.state['plannedSteps'] = delivery.release_plan(RELEASE_STEPS)
        self.save()
        self.step('verify', lambda: self.run_command('verify', ['sh', 'scripts/test.sh']))
        self.step('release-build', self.build)
        self.step('bundle', self.assemble)
        self.verify_promoted_bundle()
        self.step('package', self.build_package)
        self.step('notarization', self.notarize_package)
        self.step('artifacts', self.package_artifacts)
        self.verify_artifacts()
        if not self.install_gate():
            return
        self.step('install', self.install)
        # Recheck after an interruption; a completed step alone cannot prove today's live pin.
        self.state['steps']['health'] = {'completedAt': now(), 'result': self.health()}
        self.save()
        if not self.cluster_gate():
            return
        self.step('push', self.push)
        if 'ci' not in self.state['steps']:
            self.wait_for_ci(ci_timeout)
        self.step('publish', self.publish)
        self.step('cleanup', self.cleanup)
        if set(self.state['steps']) != set(self.state['plannedSteps']):
            raise RuntimeError('Completed stages do not match the declared release plan.')
        self.state['status'] = 'complete'
        self.state.pop('activeStep', None)
        self.state.pop('activeStepStartedAt', None)
        self.state.pop('error', None)
        self.save()
        # Save the completed publication before removing any sealed checkout.
        if getattr(self, 'directory', None) is not None:
            record_release_retention(self)

    def run_public(self, ci_timeout):
        self.state.pop('error', None)
        if git('rev-parse', 'HEAD', cwd=self.source) != self.state['commit'] or git('status', '--porcelain', cwd=self.source):
            raise RuntimeError('Public release source changed after sealing.')
        self.prepare_disposable()
        self.state['plannedSteps'] = public_steps(self.settings)
        self.save()
        self.step('verify', lambda: self.run_command('verify', ['sh', 'scripts/test.sh']))
        self.step('release-build', self.build)
        self.step('bundle', self.assemble)
        self.verify_promoted_bundle()
        self.step('package', self.build_package)
        self.step('notarization', self.notarize_package)
        self.step('apt', self.build_apt)
        self.step('artifacts', self.package_artifacts)
        self.verify_artifacts()
        self.step('push', self.push)
        if 'ci' not in self.state['steps']: self.wait_for_ci(ci_timeout)
        self.step('publish', self.publish)
        self.step('published-source', self.verify_published_source)
        if 'pages' not in self.state['steps']:
            result = self.published_pages()
            while result is None:
                time.sleep(30)
                result = self.published_pages()
            self.state['steps']['pages'] = {'completedAt': now(), 'result': result}
            self.save()
        if 'install' in self.state['plannedSteps']:
            self.step('install', self.install)
            self.state['steps']['health'] = {'completedAt': now(), 'result': self.health()}
            self.save()
        self.step('cleanup', self.cleanup)
        if set(self.state['steps']) != set(self.state['plannedSteps']):
            raise RuntimeError('Public release stages differ from the declared publication-before-update plan.')
        self.state.update(status='complete')
        for key in ('activeStep', 'activeStepStartedAt', 'error'): self.state.pop(key, None)
        self.save()
        record_release_retention(self)



def ensure_dashboard(port=48730):
    """Best-effort developer UI; a busy or unavailable port never blocks release work."""
    url = f'http://127.0.0.1:{port}/'
    expected = hashlib.sha256(str(CONTROL.resolve()).encode()).hexdigest()
    def probe():
        try:
            with urlopen(url + 'status.json', timeout=1) as response:
                return response.headers.get('X-Tractanda-Release-Observer') == expected
        except HTTPError:
            return False
        except (URLError, OSError):
            return None
    existing = probe()
    if existing is not None:
        return url if existing else None
    with (CONTROL / 'dashboard.log').open('a') as log:
        process = subprocess.Popen(
            [sys.executable, str(ROOT / 'scripts/release-status.py'), '--control', str(CONTROL),
             'serve', '--port', str(port)], cwd=ROOT, stdin=subprocess.DEVNULL,
            stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    for _ in range(15):
        if process.poll() is not None:
            return None
        if probe() is True:
            return url
        time.sleep(0.1)
    return None


def start_runner(ci_timeout):
    CONTROL.mkdir(parents=True, exist_ok=True)
    log_path = CONTROL / 'runner.log'
    with log_path.open('a') as log:
        process = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), 'run', '--ci-timeout', str(ci_timeout)],
            cwd=ROOT, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
            start_new_session=True)
    return {'status': 'launched', 'pid': process.pid, 'log': str(log_path),
            'dashboard': ensure_dashboard()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['prepare', 'revise', 'release', 'run', 'status', 'dashboard', 'prune',
                                         'attach-linux', 'install-template', 'allow-install', 'cluster-template', 'accept-cluster'])
    parser.add_argument('--config', type=Path, default=DEFAULT_CONFIG)
    parser.add_argument('--notes', help='Concise description of this completed changeset')
    parser.add_argument('--linux-assets', type=Path, help='Both real Linux packages and existing build receipts (attach-linux only)')
    parser.add_argument('--evidence', type=Path, help='Completed nonsecret operator evidence (allow-install/accept-cluster)')
    parser.add_argument('--candidate', help='Explicit exact candidate ID from the corresponding operator template')
    parser.add_argument('--background', action='store_true', help='Run in a detached local process; no agent or scheduler is used')
    parser.add_argument('--ci-timeout', type=int, default=3600, help='Maximum CI wait in seconds (default: 3600)')
    parser.add_argument('--json', action='store_true', help='Filtered live JSON status (status only)')
    parser.add_argument('--watch', action='store_true', help='Continuously observe the release (status only)')
    parser.add_argument('--port', type=int, default=48730, help='Loopback dashboard port (dashboard only)')
    args = parser.parse_args()
    if args.ci_timeout <= 0:
        parser.error('--ci-timeout must be positive')
    if args.linux_assets is not None and args.action != 'attach-linux':
        parser.error('--linux-assets applies only to attach-linux')
    if (args.evidence is not None or args.candidate is not None) and args.action not in ('allow-install', 'accept-cluster'):
        parser.error('--evidence/--candidate apply only to allow-install or accept-cluster')
    if args.background and args.action not in ('run', 'release'):
        parser.error('--background applies to run or release')
    if (args.json or args.watch) and args.action != 'status':
        parser.error('--json/--watch apply only to status')
    if not 1 <= args.port <= 65535:
        parser.error('--port must be between 1 and 65535')
    if args.action == 'dashboard':
        CONTROL.mkdir(parents=True, exist_ok=True)
        url = ensure_dashboard(args.port)
        print(url or 'Dashboard could not start; inspect work/release-pipeline/dashboard.log.')
        return
    if args.action == 'status':
        arguments = [sys.executable, str(ROOT / 'scripts/release-status.py'), '--control', str(CONTROL)]
        if args.json: arguments.append('--json')
        if args.watch: arguments.append('--watch')
        subprocess.run(arguments, check=True)
        return
    with lock():
        if args.action == 'prune':
            print(json.dumps(prune_releases(), indent=2))
            return
        if args.action in ('attach-linux', 'install-template', 'allow-install', 'cluster-template', 'accept-cluster'):
            pipeline = Pipeline(read(CONTROL / 'current.json'))
            if args.action == 'attach-linux':
                if args.linux_assets is None: parser.error('attach-linux requires --linux-assets')
                delivery.attach(pipeline.state, args.linux_assets, pipeline.linux_context())
                pipeline.save()
            else:
                pipeline.verify_artifacts()
                if args.action in ('install-template', 'cluster-template'):
                    template = delivery.install_challenge if args.action == 'install-template' else delivery.challenge
                    print(json.dumps(template(pipeline.state), indent=2)); return
                if args.evidence is None or args.candidate is None: parser.error(args.action + ' requires --evidence and --candidate')
                action = delivery.allow_install if args.action == 'allow-install' else delivery.accept
                action(pipeline.state, args.evidence, args.candidate)
                pipeline.save()
            state = pipeline.state
        if args.action in ('prepare', 'revise', 'release'):
            if not args.notes:
                parser.error('prepare/revise/release requires --notes')
            state = (prepare(config(args.config), args.notes) if args.action in ('prepare', 'release')
                     else revise(read(CONTROL / 'current.json'), args.notes))
        if args.action in ('run', 'release') and not args.background:
            pipeline = Pipeline(read(CONTROL / 'current.json'))
            runner = {'pid': os.getpid(), 'version': pipeline.state['version'], 'startedAt': now(), 'status': 'running'}
            write(CONTROL / 'runner.json', runner)
            try:
                pipeline.run(ci_timeout=args.ci_timeout)
            except BaseException as error:
                pipeline.state['status'] = 'failed'
                pipeline.state['error'] = str(error)
                pipeline.save()
                raise
            finally:
                runner.update(status=pipeline.state['status'], stoppedAt=now())
                write(CONTROL / 'runner.json', runner)
            state = pipeline.state
        if args.background:
            state = read(CONTROL / 'current.json')
    # Release the preparation mutex before the child takes its exclusive workflow lock.
    if args.background and state['status'] != 'complete':
        print(json.dumps(start_runner(args.ci_timeout), indent=2))
    else:
        print(json.dumps({'status': state['status'], 'version': state['version'],
                          'directory': state['directory']}, indent=2))


if __name__ == '__main__':
    main()
