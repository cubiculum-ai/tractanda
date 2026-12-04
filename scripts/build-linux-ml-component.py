#!/usr/bin/env python3
"""Compile an isolated pinned Linux ML helper; never admit/package/run its model.

Both components use the same Swift/MLX source pins and toolchain. The D4
registry and document runtime expected identity are intentionally untouched.
"""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('linux_producer', ROOT / 'scripts/produce-linux-payload.py')
P = importlib.util.module_from_spec(spec)
spec.loader.exec_module(P)
B = P.B
_runtime_spec = importlib.util.spec_from_file_location('selected_vmlx_source', ROOT / 'scripts/vmlx-source.py')
V = importlib.util.module_from_spec(_runtime_spec)
_runtime_spec.loader.exec_module(V)
ROLES = {'documents': ('TractandaDocuments', 'tractanda-document-converter'),
         'embeddings': ('TractandaEmbeddings', 'TractandaEmbeddingsHost')}
SOURCE_ROOTS = ('Packages/TractandaDocuments', 'Packages/TractandaEmbeddings', 'Packages/TractandaClient',
                'scripts', 'Package.swift', 'Package.resolved', 'VERSION', 'debian/linux-runtime-inputs.json')


# One shared scratch policy, passed explicitly; immutable payload guards stay strict.
build_storage = P.build_storage


def compile_child(*arguments, **keywords):
    return P.child(*arguments, storage_guard=build_storage, **keywords)


def resolved_pins_match(actual, expected, mode):
    if P.selected_consumer_pins(actual) != P.selected_consumer_pins(expected):
        return False
    if mode == 'local':
        return True  # The local graph and recursive capture bind vmlx separately.
    actual_runtime = [pin for pin in actual if pin['identity'] == 'vmlx-swift']
    expected_runtime = [pin for pin in expected if pin['identity'] == 'vmlx-swift']
    return len(expected_runtime) == 1 and actual_runtime == expected_runtime


def compiled_artifact(bin_path_output, work, product, arch):
    lines = bin_path_output.strip().splitlines()
    if len(lines) != 1 or not Path(lines[0]).is_absolute() or Path(product).name != product:
        raise ValueError('Swift must report exactly one absolute binary directory.')
    directory = Path(lines[0]).resolve(strict=True)
    if not directory.is_relative_to((work / 'scratch').resolve(strict=True)):
        raise ValueError('Swift binary directory escapes the owned scratch root.')
    artifact = directory / product
    info = artifact.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or not info.st_mode & 0o111:
        raise ValueError('Swift helper artifact is not an owned regular file.')
    with artifact.open('rb') as stream:
        header = stream.read(20)
    if (len(header) != 20 or header[:7] != b'\x7fELF\x02\x01\x01'
            or int.from_bytes(header[16:18], 'little') not in (2, 3)
            or int.from_bytes(header[18:20], 'little') != {'amd64': 62, 'arm64': 183}[arch]):
        raise ValueError('Swift helper artifact is not the selected target ELF.')
    return artifact



def build_arguments(swift, common, arch, product, build_os=B.DEBIAN_BUILD_OS, *, doclang_v2_private=False):
    """Pinned native backend preserves release WMO and honors the CPU budget.

    Swift6.4.1's default Swift Build backend appends its host-visible thread
    count after forwarded flags. The pinned native backend was checked with
    an actual four-thread frontend and a complete two-object static archive.
    Discovery must append --show-bin-path to this same command.
    """
    isa = '-march=' + B.ARCH[arch][2]
    B.global_isa_flags([isa, '-target-cpu', 'generic'], arch)
    baseline = ['-Xswiftc', B.KALI_SWIFT_DEFINE] if build_os == B.PRIMARY_BUILD_OS else []
    candidate = ['-Xswiftc', '-DTRACTANDA_DOCLING_V2_LINUX_CANDIDATE'] if doclang_v2_private else []
    return [swift, 'build', *common, '--build-system', 'native',
            '--force-resolved-versions', '--skip-update', '--disable-dependency-cache',
            '--disable-build-manifest-caching', '--manifest-cache', 'local',
            '--disable-index-store', '-c', 'release', '-debug-info-format', 'none', '-j', '1',
            '-Xcc', isa, '-Xcxx', isa, '-Xswiftc', '-target-cpu', '-Xswiftc', 'generic',
            '-Xswiftc', '-num-threads', '-Xswiftc', '4', *baseline, *candidate, '--product', product]


def stop(signum, frame):
    raise InterruptedError('Signal ' + str(signum))


def retain_compiler_cache(work, retained, role, arch, baseline, toolchain, flags, maximum):
    """Keep the SwiftPM cache at its original path and preserve the reviewed prior build."""
    retained = retained.absolute()
    if (retained.parent != work.parent or retained.exists() or retained.is_symlink()
            or work.is_symlink() or not work.is_dir()):
        raise ValueError('Cache reuse requires an owned completed build and a fresh sibling receipt directory.')
    build_storage(work, maximum)
    receipt = B.read_json(work / 'result.json', 16 * 1024**2)
    previous_source = work / 'source-inputs.json'
    source_sha = B.digest(previous_source)
    if (receipt.get('status') != 'NATIVE_HELPER_COMPILED_NOT_RUNTIME_ADMITTED_NOT_MODEL_EXECUTED'
            or receipt.get('sourceInputsSHA256') != source_sha
            or (receipt['component'], receipt['arch'], receipt['baseline'], receipt['toolchain'], receipt['buildFlags'])
            != (role, arch, baseline, toolchain, flags)
            or receipt['runtimeSource']['mode'] != 'public'):
        raise ValueError('The prior public compiler receipt does not match the selected native build.')
    artifact = Path(receipt['artifact']['path'])
    if (artifact != compiled_artifact(str(artifact.parent), work, ROLES[role][1], arch)
            or artifact.stat().st_size != receipt['artifact']['size']
            or B.digest(artifact) != receipt['artifact']['sha256']):
        raise ValueError('The prior compiled artifact differs from its receipt.')
    resources = receipt['artifact']['resources']
    resource_roots = sorted({row['path'].split('/')[0] for row in resources})
    if P.rows(artifact.parent, roots=resource_roots) != resources:
        raise ValueError('The prior compiler resources differ from their receipt.')
    rows = [P.rows(artifact.parent, roots=[artifact.name])[0], *resources]
    P.merge_files(artifact.parent, work / 'retained-compiler-output', rows, maximum)
    work.rename(retained)
    work.mkdir(mode=0o700)
    for folder in ('cache', 'config', 'modules', 'scratch', 'security'):
        (retained / folder).rename(work / folder)
    return source_sha


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--component', choices=ROLES, required=True)
    parser.add_argument('--arch', choices=B.ARCH, required=True)
    parser.add_argument('--build-os', choices=B.GLIBC_LIMITS, default=B.PRIMARY_BUILD_OS)
    parser.add_argument('--build-timeout-seconds', type=P.timeout_seconds, default=P.DEFAULT_BUILD_TIMEOUT_SECONDS)
    parser.add_argument('--swift', type=Path, required=True)
    parser.add_argument('--expected-toolchain', type=Path, required=True)
    parser.add_argument('--mirrors', type=Path, required=True)
    parser.add_argument('--git-config', type=Path, required=True)
    parser.add_argument('--native-prefix', type=Path)
    parser.add_argument('--native-inputs', type=Path)
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--runtime-source', choices=('local', 'public', 'upstream'), default='local')
    parser.add_argument('--runtime-snapshot', type=Path,
                        help='Exact recursive archive made under the canonical shared lock (local mode).')
    parser.add_argument('--retain-compiler-cache', type=Path,
                        help='Reuse the completed public DocLang cache at --work and preserve its receipts in this fresh sibling directory.')
    parser.add_argument('--max-work-bytes', type=int, required=True)
    documents = parser.add_mutually_exclusive_group()
    documents.add_argument('--doclang-v2-private', action='store_true',
                           help='Compile isolated Docling V2 qualification helper, never a package component.')
    documents.add_argument('--doclang-v2-qualified', action='store_true',
                           help='Compile Docling V2 without the private qualification build flag.')
    args = parser.parse_args()
    doclang_v2 = args.doclang_v2_private or args.doclang_v2_qualified
    if doclang_v2 and (args.component, args.build_os) != ('documents', B.PRIMARY_BUILD_OS):
        raise ValueError('Docling V2 requires the Kali documents build.')
    if args.doclang_v2_private and args.runtime_source != 'local':
        raise ValueError('Private Docling V2 qualification requires the selected local snapshot.')
    if args.doclang_v2_qualified and args.runtime_source != 'public':
        raise ValueError('The release Docling V2 build requires the resolved public runtime.')
    baseline = B.native_baseline(args.arch, args.build_os)
    swift, tools = P.toolchain(args.swift)
    if tools != B.read_json(args.expected_toolchain) or not P.SWIFT_6_4.match(tools['version']):
        raise ValueError('Concrete Swift toolchain differs from the frozen build input.')
    work = args.work.absolute()
    if work.is_symlink() or work.is_relative_to(ROOT) or args.max_work_bytes > 8 * 1024**3:
        raise ValueError('Use an isolated work root and the admitted at-most8GiB cap.')
    if args.retain_compiler_cache is not None and not args.doclang_v2_qualified:
        raise ValueError('Cache reuse is available only for the public DocLang release helper.')
    original = P.rows(ROOT, roots=SOURCE_ROOTS, skip=P.SKIP)
    B.capacity(work.parent, 512 * 1024**2, args.max_work_bytes)
    build_flags = build_arguments('swift', [], args.arch, ROLES[args.component][1], args.build_os,
                                  doclang_v2_private=args.doclang_v2_private)
    retained_source = None
    if args.retain_compiler_cache is None:
        work.mkdir(mode=0o700)
    else:
        retained_source = retain_compiler_cache(work, args.retain_compiler_cache, args.component, args.arch,
                                                baseline, tools, build_flags, args.max_work_bytes)
    for name in ('source', 'home', 'tmp', 'modules', 'cache', 'config', 'security'):
        (work / name).mkdir(mode=0o700, exist_ok=True)
    P.merge_files(ROOT, work / 'source', original, args.max_work_bytes)
    P.write_json(work / 'source-inputs.json', {'status': 'COMPILE_ONLY_UNADMITTED', 'files': original,
                 'component': args.component, 'arch': args.arch, 'toolchain': tools, 'baseline': baseline,
                 'buildFlags': build_flags, 'buildTimeoutSeconds': args.build_timeout_seconds})
    package_name, product = ROLES[args.component]
    package = work / 'source/Packages' / package_name
    expected_pins = B.read_json(package / 'Package.resolved')['pins']
    if args.runtime_source == 'local':
        V.prepare_local_lock(package)
    P.write_json(package / '.swiftpm/configuration/mirrors.json', P.mirrored_pins(package, args.mirrors))
    environment = P.controlled_environment(work, swift.parent)
    environment['TRACTANDA_VMLX_SOURCE'] = args.runtime_source
    snapshot_source = None
    if args.runtime_source == 'local':
        if args.runtime_snapshot is None:
            raise ValueError('Local Linux build requires snapshot-vmlx-source.py recursive capture.')
        snapshot_source = V.load_snapshot(args.runtime_snapshot)
        snapshot_copy = work / 'scratch/runtime-snapshot'
        shutil.copytree(args.runtime_snapshot, snapshot_copy, symlinks=True)
        if V.load_snapshot(snapshot_copy) != snapshot_source:
            raise ValueError('Recursive runtime snapshot changed during transfer.')
        environment['TRACTANDA_VMLX_PATH'] = str(snapshot_copy / 'vmlx-swift')
        environment['TRACTANDA_VMLX_SNAPSHOT'] = '1'
    elif args.runtime_snapshot is not None:
        raise ValueError('URL mode cannot silently consume a local runtime snapshot.')
    if args.git_config.is_symlink() or not args.git_config.is_file():
        raise ValueError('Use the frozen isolated file-only submodule Git configuration.')
    environment['GIT_CONFIG_GLOBAL'] = str(args.git_config.resolve())
    if args.component == 'documents':
        if args.native_prefix is None or args.native_inputs is None or not args.native_prefix.is_absolute():
            raise ValueError('Documents require their reviewed private native prefix and receipt.')
        entries = B.read_json(args.native_inputs)['outputs'][args.arch]
        if {Path(x['path']).name for x in entries} != {'libtractanda_docling_pdf.so.1', 'libtractanda_docling_images.so.1'}:
            raise ValueError('Unexpected native raster library set.')
        for entry in entries:
            library = args.native_prefix / 'lib' / Path(entry['path']).name
            if library.is_symlink() or B.digest(library) != entry['sha256'] or library.stat().st_size != entry['size']:
                raise ValueError('Reviewed native raster bytes differ.')
        environment['TRACTANDA_DOCLING_NATIVE_PREFIX'] = str(args.native_prefix)
    common = ['--package-path', package, '--scratch-path', work / 'scratch', '--cache-path', work / 'cache',
              '--config-path', work / 'config', '--security-path', work / 'security', '--disable-sandbox']
    # Resolve the ordinary selected URL graph; the lockfile is never invented
    # or relabelled. A different source needs its own reviewed resolved graph.
    environment['VMLX_LINUX_PROFILE'] = '0'
    resolution = [] if args.runtime_source == 'local' else ['--force-resolved-versions']
    compile_child([swift, 'package', *common, *resolution, '--skip-update', 'resolve'],
            work, environment, args.max_work_bytes, timeout=args.build_timeout_seconds)
    actual_pins = B.read_json(package / 'Package.resolved')['pins']
    if not resolved_pins_match(actual_pins, expected_pins, args.runtime_source):
        raise ValueError('SwiftPM changed a selected source revision/version.')
    runtime_checkout = work / 'scratch/checkouts/vmlx-swift'
    runtime_source = (snapshot_source['runtimeSource'] if snapshot_source else
                      V.capture(runtime_checkout, args.runtime_source, package / 'Package.resolved'))
    if args.doclang_v2_qualified:
        B.MAC.runtime_source_payload(runtime_source, 'documents', 'linux', B.ARCH[args.arch][0])
    selected_checkout = snapshot_copy / 'vmlx-swift' if snapshot_source else runtime_checkout
    graph = json.loads(compile_child([swift, 'package', *common, 'show-dependencies', '--format', 'json'],
                       work, environment, args.max_work_bytes, timeout=args.build_timeout_seconds, capture=True))
    selected_graph = V.verify_dependency_graph(graph, selected_checkout)
    P.write_json(work / 'dependency-graph.json', graph)
    expected_pins = B.read_json(package / 'Package.resolved')['pins']
    V.stamp(package, runtime_source)
    P.write_json(work / 'runtime-source.json', runtime_source)
    execution_source = P.execution_source(work / 'source', args.component, compiled_files=original,
                                          runtime_source=runtime_source)
    source_inputs = B.read_json(work / 'source-inputs.json')
    consumer_resolved = {'sha256': B.digest(package / 'Package.resolved'),
                         'lock': B.read_json(package / 'Package.resolved')}
    source_inputs.update(runtimeSource=runtime_source, executionSource=execution_source,
                         consumerResolved=consumer_resolved)
    if retained_source is not None:
        source_inputs['priorCompilerSourceInputsSHA256'] = retained_source
    P.write_json(work / 'source-inputs.json', source_inputs)
    environment['VMLX_LINUX_PROFILE'] = '1'
    V.configure_document_features(environment, args.component, selected_checkout)
    if doclang_v2 and environment.get('TRACTANDA_DOCLING_V2') != '1':
        raise ValueError('The selected source does not contain the pinned Docling V2 runtime.')
    command = build_arguments(swift, common, args.arch, product, args.build_os,
                              doclang_v2_private=args.doclang_v2_private)
    compile_child(command, work, environment, args.max_work_bytes, timeout=args.build_timeout_seconds)
    bin_path = compile_child([*command, '--show-bin-path'], work, environment,
                             args.max_work_bytes, timeout=args.build_timeout_seconds, capture=True)
    artifact = compiled_artifact(bin_path, work, product, args.arch)
    B.elf(artifact, args.arch, args.build_os)
    if (P.toolchain(args.swift)[1] != tools or P.rows(ROOT, roots=SOURCE_ROOTS, skip=P.SKIP) != original
            or B.native_baseline(args.arch, args.build_os) != baseline):
        raise ValueError('Compiler, native baseline or original source changed during compilation.')
    if B.read_json(package / 'Package.resolved')['pins'] != expected_pins:
        raise ValueError('Selected dependency graph changed during compilation.')
    if B.digest(package / 'Package.resolved') != consumer_resolved['sha256']:
        raise ValueError('Concrete selected dependency lock changed during compilation.')
    if P.execution_source(work / 'source', args.component, compiled_files=original,
                          runtime_source=runtime_source) != execution_source:
        raise ValueError('Frozen helper execution source changed during compilation.')
    observed = (V.load_snapshot(snapshot_copy)['runtimeSource'] if snapshot_source else
                V.capture(runtime_checkout, args.runtime_source, package / 'Package.resolved'))
    if observed != runtime_source:
        raise ValueError('Selected runtime changed during compilation.')
    artifact_receipt = {'path': str(artifact), 'sha256': B.digest(artifact), 'size': artifact.stat().st_size}
    if doclang_v2:
        bundles = sorted(path.name for path in artifact.parent.glob('*.resources'))
        if not bundles or any((artifact.parent / path).is_symlink() or not (artifact.parent / path).is_dir()
                              for path in bundles):
            raise ValueError('Private DocLang compiler resource output is missing or symbolic.')
        artifact_receipt['resources'] = P.rows(artifact.parent, roots=bundles)
    P.write_json(work / 'result.json', {'status': 'NATIVE_HELPER_COMPILED_NOT_RUNTIME_ADMITTED_NOT_MODEL_EXECUTED',
                 'component': args.component, 'arch': args.arch, 'toolchain': tools, 'baseline': baseline,
                 'sourceInputsSHA256': B.digest(work / 'source-inputs.json'), 'buildFlags': build_flags,
                 'executionSource': execution_source, 'consumerResolved': consumer_resolved,
                 'selectedDependencyGraph': selected_graph,
                 'artifact': artifact_receipt,
                 'runtimeSource': runtime_source, 'registryUpdated': False, 'documentIdentityAdmitted': False})
    print(json.dumps({'component': args.component, 'result': str(work / 'result.json'), 'runtimeAdmitted': False}))


if __name__ == '__main__':
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, stop)
    main()
