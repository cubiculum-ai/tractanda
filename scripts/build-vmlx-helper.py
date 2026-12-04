#!/usr/bin/env python3
"""Build an unadmitted helper against exactly the selected runtime, without patches."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('tractanda_vmlx_source', ROOT / 'scripts/vmlx-source.py')
V = importlib.util.module_from_spec(spec)
spec.loader.exec_module(V)
ROLES = {'documents': ('TractandaDocuments', 'tractanda-document-converter'),
         'embeddings': ('TractandaEmbeddings', 'TractandaEmbeddingsHost')}


def stage_artifact(artifact, work):
    """Retain exact products independently of reusable compiler output names."""
    artifact, work = Path(artifact), Path(work)
    destination = work / 'artifacts'
    destination.mkdir(mode=0o700)
    shutil.copy2(artifact, destination / artifact.name)
    for bundle in sorted(artifact.parent.glob('*.bundle')):
        if bundle.is_dir() and not bundle.is_symlink():
            shutil.copytree(bundle, destination / bundle.name, symlinks=True)
    files = V.snapshot_files(destination)
    if V.digest(destination / artifact.name) != V.digest(artifact):
        raise ValueError('Compiler artifact changed during immutable staging.')
    return {'path': str(destination / artifact.name), 'sha256': V.digest(destination / artifact.name),
            'size': (destination / artifact.name).stat().st_size, 'files': files}


def checked(command, environment, work, capture=False):
    """Keep the lock alive until all owned compiler children stop, including signals."""
    log = (tempfile.TemporaryFile(mode='w+t', dir=work) if capture else
           (Path(work) / ('resolve.log' if command[1] == 'package' else 'build.log')).open('a'))
    if not capture:
        print('Running selected-runtime command; log: ' + log.name, flush=True)
    process = subprocess.Popen(command, env=environment, start_new_session=True,
                               stdout=log,
                               stderr=None if capture else subprocess.STDOUT, text=True)
    original = {}
    cancelled = None
    def signal_group(signum):
        try:
            os.killpg(process.pid, signum)
        except ProcessLookupError:
            pass
    def forward(signum, _frame):
        nonlocal cancelled
        cancelled = signum
        signal_group(signum)
    def group_active():
        try:
            os.killpg(process.pid, 0)
        except ProcessLookupError:
            return False
        # Zombie descendants cannot access source or execute compiler work.
        try:
            listing = subprocess.check_output(['ps', '-axo', 'pgid=,stat='], text=True)
        except (OSError, subprocess.CalledProcessError):
            # Restricted process inspection must not free the source lock early.
            # Conservatively retain it until even the process group disappears.
            return True
        for line in listing.splitlines():
            fields = line.split()
            if len(fields) >= 2 and fields[0] == str(process.pid) and not fields[1].startswith('Z'):
                return True
        return False
    def retire_failed_group():
        # A crashed/reaped leader can leave active compiler descendants behind.
        # This grace applies only after failure/cancellation, never to healthy work.
        signal_group(signal.SIGTERM)
        grace = time.monotonic() + 5
        while group_active():
            if time.monotonic() >= grace:
                signal_group(signal.SIGKILL)
            time.sleep(0.05)
        process.wait()
    for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        original[signum] = signal.signal(signum, forward)
    try:
        while process.poll() is None:
            if cancelled is not None:
                raise InterruptedError('Selected runtime build cancelled by signal ' + str(cancelled))
            V.storage(work)
            time.sleep(1)
        if cancelled is not None:
            raise InterruptedError('Selected runtime build cancelled by signal ' + str(cancelled))
        output = None
        if capture:
            log.flush()
            log.seek(0)
            output = log.read()
        if process.returncode:
            if not capture:
                log.flush()
                print(Path(log.name).read_text(errors='replace')[-6000:], file=sys.stderr)
            raise subprocess.CalledProcessError(process.returncode, command, output=output)
        return output
    except BaseException:
        retire_failed_group()
        raise
    finally:
        for signum, handler in original.items():
            signal.signal(signum, handler)
        log.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--component', choices=ROLES, required=True)
    parser.add_argument('--source', choices=('local', 'public', 'upstream'), default='local')
    parser.add_argument('--package', type=Path)
    parser.add_argument('--shared-root', type=Path)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--scratch', type=Path)
    for name in ('cache', 'config', 'security'):
        parser.add_argument('--' + name, type=Path)
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--swift', default='swift')
    parser.add_argument('--resolve-only', action='store_true')
    parser.add_argument('--reuse-resolved', action='store_true',
                        help='Compile the unchanged disposable --work captured by --resolve-only.')
    parser.add_argument('--stage-result', action='store_true',
                        help='Make a verified immutable copy of an existing result; never relabel its source.')
    args = parser.parse_args()
    if args.stage_result:
        if args.work is None:
            raise ValueError('--stage-result requires an existing build result --work.')
        result = json.loads((args.work / 'result.json').read_text())
        artifact = Path(result['artifact']['path'])
        if result['component'] != args.component or V.digest(artifact) != result['artifact']['sha256']:
            raise ValueError('Original compiled result no longer matches its actual artifact bytes.')
        copy = stage_artifact(artifact, args.work)
        V.write(args.work / 'artifact-copy.json', {'originalResultSHA256': V.digest(args.work / 'result.json'),
                                                 'originalArtifact': result['artifact'], 'copy': copy})
        print(json.dumps({'copy': copy, 'receipt': str(args.work / 'artifact-copy.json')}))
        return 0
    home = V.shared_home(args.shared_root) if args.source == 'local' else None
    if args.source == 'local' and os.environ.get('TRACTANDA_VMLX_LOCK_HELD') != '1':
        environment = dict(os.environ, TRACTANDA_VMLX_LOCK_HELD='1')
        return subprocess.call(V.lock_command([sys.executable, __file__, *sys.argv[1:]], home), env=environment)
    # The shared helper chooses verified external storage or the explicit fallback.
    base = V.scratch(home) if home else (args.work.parent if args.work else Path(tempfile.gettempdir()) / 'tractanda-builds')
    base.mkdir(parents=True, exist_ok=True)
    work = args.work.resolve() if args.work else Path(tempfile.mkdtemp(prefix=args.component + '-', dir=base))
    V.storage(work)
    if args.reuse_resolved and args.work is None:
        raise ValueError('--reuse-resolved requires its exact existing --work.')
    if args.work and not args.reuse_resolved:
        work.mkdir(parents=True, exist_ok=False)
    package_name, product = ROLES[args.component]
    original = (args.package or ROOT / 'Packages' / package_name).resolve(strict=True)
    if original.name != package_name:
        raise ValueError('Selected package differs from the helper component.')
    # Include local package dependencies; do not create any second runtime clone.
    source = work / 'source'
    if not args.reuse_resolved:
        shutil.copytree(original.parent, source / 'Packages', ignore=shutil.ignore_patterns('.git', '.build', '.swiftpm', '__pycache__'))
    package = source / 'Packages' / package_name
    environment = dict(os.environ, TRACTANDA_VMLX_SOURCE=args.source)
    environment.pop('TRACTANDA_DOCLING_V2', None)
    if args.source == 'local':
        environment['TRACTANDA_VMLX_PATH'] = str(home / 'vmlx-swift')
    paths = {name: (getattr(args, name) or work / name).resolve() for name in ('scratch', 'cache', 'config', 'security')}
    common = ['--disable-sandbox', '--package-path', str(package)]
    for name, path in paths.items():
        V.storage(path)
        common += ['--' + name + '-path', str(path)]
    checkout = home / 'vmlx-swift' if args.source == 'local' else paths['scratch'] / 'checkouts/vmlx-swift'
    if args.reuse_resolved:
        plan = json.loads((work / 'resolved-build.json').read_text())
        receipt = json.loads((work / 'runtime-source.json').read_text())
        if (plan['component'] != args.component or plan['mode'] != args.source
                or plan['paths'] != {name: str(path) for name, path in paths.items()}
                or plan['consumerFiles'] != V.snapshot_files(source / 'Packages')
                or V.capture(checkout, args.source, package / 'Package.resolved', home=home) != receipt):
            raise ValueError('Resolved source or build paths changed; create a new build snapshot.')
    else:
        if args.source == 'local':
            V.prepare_local_lock(package)
        checked([args.swift, 'package', *common, 'resolve'], environment, work)
        receipt = V.capture(checkout, args.source, package / 'Package.resolved', home=home)
        V.write(work / 'runtime-source.json', receipt)
        V.write(work / 'runtime-code-inventory.json', V.code_inventory(checkout, receipt))
        V.stamp(package, receipt)
        plan = {'component': args.component, 'mode': args.source,
                'paths': {name: str(path) for name, path in paths.items()},
                'consumerFiles': V.snapshot_files(source / 'Packages')}
        V.write(work / 'resolved-build.json', plan)
    V.configure_document_features(environment, args.component, checkout)
    graph = json.loads(checked([args.swift, 'package', *common, 'show-dependencies', '--format', 'json'],
                              environment, work, capture=True))
    selected_graph = V.verify_dependency_graph(graph, checkout)
    V.write(work / 'dependency-graph.json', graph)
    if args.resolve_only:
        print(json.dumps({'work': str(work), 'runtimeSource': receipt, 'status': 'RESOLVED_NOT_COMPILED'}))
        return 0
    command = [args.swift, 'build', *common, '--disable-automatic-resolution', '-c', 'release',
               '-debug-info-format', 'none', '--jobs', str(args.jobs), '--product', product]
    checked(command, environment, work)
    directory = Path(checked([*command, '--show-bin-path'], environment, work, capture=True).strip())
    artifact = directory / product
    if V.capture(checkout, args.source, package / 'Package.resolved', home=home) != receipt:
        raise ValueError('Selected runtime changed during compilation.')
    if V.snapshot_files(source / 'Packages') != plan['consumerFiles']:
        raise ValueError('Selected consumer source changed during compilation.')
    V.storage(work)
    staged = stage_artifact(artifact, work)
    result = {'status': 'COMPILED_NOT_RUNTIME_ADMITTED_NOT_MODEL_QUALIFIED',
              'component': args.component, 'runtimeSource': receipt, 'selectedDependencyGraph': selected_graph,
              'package': str(package), 'compilerArtifact': {'path': str(artifact), 'sha256': V.digest(artifact)},
              'artifact': staged}
    V.write(work / 'result.json', result)
    print(json.dumps({'work': str(work), 'result': str(work / 'result.json'), **result}))
    return 0


if __name__ == '__main__':
    sys.exit(main())
