#!/usr/bin/env python3
"""Build a reviewable component from actual native Kali compiler and loader facts.

The isolated compiler, independently sourced runtime tree and behavior validation
are separate inputs. This recipe never updates the finite runtime slots or registry.
The component manifest preserves the actual compiler execution-source binding;
old unbound compiler results require a new build, never receipt relabelling.
"""
import argparse
import importlib.util
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'scripts' / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


C = load('kali_component_compile', 'build-linux-ml-component.py')
G = load('kali_component_provenance', 'generate-linux-docling-binding.py')
P, B, N = C.P, C.B, G.N
BASELINE = B.PRIMARY_BUILD_OS
CAP = 8 * 1024**3
NATIVE = 'lib/tractanda/document-native/'
SUPPLIERS = {NATIVE + f'libtractanda_docling_{role}.so.1' for role in ('images', 'pdf')}
TEXT_PDF = NATIVE + 'libtractanda_docling_pdf.so.1'
# Exact outputs of the reviewed f5127969 PDFium AGG recipe with the tdr_read_text export.
REVIEWED_TEXT_PDF = {
    'amd64': ('165131083946af706c04998e6a497cbb85e918dedc92621c6e16478e43904aba', 5117112),
    'arm64': ('e3e8358212caa76ce8cedf2c03ea43e464485254bd60389e66b8d837080061c5', 5090768),
}
TEXT_PDF_RECIPE = 'scripts/build-docling-linux-native.py'
TEXT_PDF_RECIPE_SHA256 = '185d237a9582162e87454e394135ec10ca3ed9567f089c1be21451effdabd214'
TEXT_PDF_LINK_RECEIPT_SHA256 = '34b8ed3767dcd35a0c7fe628a33f68c1d41d64dd30a08d2dd1794f999586710c'
DESCRIPTOR = 'lib/tractanda/document-native-closure.json'
PROVENANCE = 'licenses/Docling/linux-build-provenance.json'
HELPERS = {'embeddings': 'tractanda-embeddings', 'documents': 'tractanda-document-converter'}
PROFILE = 'tractanda.kali-component-review.v1'
PRIVATE_SLOT = 'Packages/TractandaClient/Sources/TractandaClient/LinuxDocLangClosureCommitments.swift'
RESOURCE_SOURCE = 'Packages/TractandaDocuments/Sources/TractandaDocumentConverter/Resources'
PRIVATE_PREFIX = Path('/opt/tractanda/current')
PRIVATE_RESOURCES = 'TractandaDocuments_TractandaDocumentConverter.resources'
PRIVATE_MODELS = {
    '258m': ('ModelAssets.json', 'ibm-granite/granite-docling-258M-mlx'),
    'v2-500m': ('DocLang500MAssets.json', 'ibm-granite/granite-docling-v2-500m-mlx'),
    'v2-2b': ('DocLang2BAssets.json', 'ibm-granite/granite-docling-v2-2b'),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def contains_digest(path, digest):
    needle = digest.encode()
    tail = b''
    with path.open('rb') as stream:
        while block := stream.read(1024 * 1024):
            data = tail + block
            if needle in data:
                return True
            tail = data[-(len(needle) - 1):]
    return False


def compiler_input(work, role, arch, baseline, *, doclang_v2_private=False):
    source = B.read_json(work / 'source-inputs.json', 16 * 1024**2)
    result = B.read_json(work / 'result.json', 16 * 1024**2)
    flags = C.build_arguments('swift', [], arch, C.ROLES[role][1], BASELINE,
                              doclang_v2_private=doclang_v2_private)
    expected_status = 'NATIVE_HELPER_COMPILED_NOT_RUNTIME_ADMITTED_NOT_MODEL_EXECUTED'
    require(result['status'] == expected_status and source['status'] == 'COMPILE_ONLY_UNADMITTED'
            and result['sourceInputsSHA256'] == B.digest(work / 'source-inputs.json')
            and all(result[key] == source[key] for key in ('component', 'arch', 'baseline', 'toolchain', 'buildFlags'))
            and (result['component'], result['arch'], result['baseline'], result['buildFlags'])
            == (role, arch, baseline, flags), 'Native Kali compiler receipt differs.')
    runtime_source = result.get('runtimeSource')
    require(runtime_source is not None,
            'Actual compiler execution source binding is missing; rebuild with a selected runtime source receipt.')
    require(source['files'] == P.rows(ROOT, roots=C.SOURCE_ROOTS, skip=P.SKIP),
            'The compiler source differs from the current frozen input.')
    P.selected_runtime_module().validate_receipt(runtime_source)
    require(source.get('runtimeSource') == runtime_source
            and B.read_json(work / 'runtime-source.json') == runtime_source,
            'Selected runtime compiler source receipt differs.')
    execution_source = P.execution_source(work / 'source', role, compiled_files=source['files'],
                                          runtime_source=runtime_source)
    require(source.get('executionSource') == execution_source
            and result.get('executionSource') == execution_source
            and execution_source == P.execution_source(ROOT, role, runtime_source=runtime_source),
            'Actual compiler execution source binding is missing or differs; rebuild before admission.')
    artifact = Path(result['artifact']['path'])
    require(artifact == C.compiled_artifact(str(artifact.parent), work, C.ROLES[role][1], arch)
            and artifact.stat().st_size == result['artifact']['size']
            and B.digest(artifact) == result['artifact']['sha256'], 'Native compiler bytes differ.')
    return artifact, source, result


def doclang_normalized_sources(source, arch, expected):
    slot = 'kaliARM64' if arch == 'arm64' else 'kaliAMD64'
    raw = (ROOT / PRIVATE_SLOT).read_bytes()
    normalized = raw
    for name in ('kaliAMD64', 'kaliARM64'):
        prefix = f'static let {name}: String? = '.encode()
        require(raw.count(prefix) == 1, 'Expected exactly one compiled Linux DocLang closure slot.')
        declaration = raw.split(prefix, 1)[1].split(b'\n', 1)[0].decode()
        value = None if declaration == 'nil' else declaration.removeprefix('"').removesuffix('"')
        require(value is None or P.hash_string(value) and declaration == '"' + value + '"',
                'Invalid compiled Linux DocLang closure slot.')
        if name == slot:
            require(value == expected, 'Compiler digest slot differs from the selected build pass.')
        normalized = normalized.replace(prefix + declaration.encode() + b'\n', prefix + b'nil\n', 1)
    # The package registration commits the completed component manifest, which itself
    # contains this descriptor. The compiler receipt still records the registry bytes.
    return [dict(row, size=len(normalized), sha256=P.sha(normalized)) if row['path'] == PRIVATE_SLOT
            else row for row in source['files'] if row['path'] != 'debian/linux-runtime-inputs.json']


def copy_doclang_resources(artifact, output, receipt):
    bundle = artifact.parent / PRIVATE_RESOURCES
    filenames = [filename for filename, _ in PRIVATE_MODELS.values()]
    bundles = sorted(path.name for path in artifact.parent.glob('*.resources'))
    require(PRIVATE_RESOURCES in bundles
            and {path.name for path in bundle.iterdir()} == set(filenames),
            'Private compiler resource bundle differs.')
    for path in bundles:
        require((artifact.parent / path).is_dir() and not (artifact.parent / path).is_symlink(),
                'Private compiler resource output is missing or symbolic.')
    rows = P.rows(artifact.parent, roots=bundles)
    require(rows == receipt, 'Private compiler resource receipt differs.')
    resource_rows = {row['path'].split('/', 1)[1]: row for row in rows
                     if row['path'].startswith(PRIVATE_RESOURCES + '/')}
    for filename in filenames:
        source_asset = ROOT / RESOURCE_SOURCE / filename
        row = resource_rows[filename]
        require(row['sha256'] == B.digest(source_asset), 'Built model manifest differs from compiler input.')
    P.merge_files(artifact.parent, output / 'bin', rows, CAP)
    return resource_rows


def doclang_model_profiles(installed, rows, runtime_source):
    B.MAC.verify_selected_runtime_candidate(installed, runtime_source, lambda *argv: B.run(argv))
    models = {}
    for profile, (filename, repository) in PRIVATE_MODELS.items():
        identity = json.loads(B.run([installed, '--document-profile', profile, '--document-identity-v1']))
        assets = 'bin/' + PRIVATE_RESOURCES + '/' + filename
        manifest = B.read_json(installed.parent / PRIVATE_RESOURCES / filename)
        if profile == '258m':
            require(rows[filename]['sha256'] == '64894c93726b0b76d2eb5c20f001c61d6fc2eea1ef848b23773ba60cae9e00ef',
                    'Shared runtime 258M manifest differs from the original finite model.')
            converter = 'tractanda.docling-native.v4-linux-fp32'
            parser = 'doctags-strict-v1'
            preprocessing = 'opaque-rgb-content-crop-hf4561-pillow123-grid-v2'
        else:
            converter = 'tractanda.docling-native.v5-granite-doclang-linux-fp32'
            parser = 'doclang-v1'
            preprocessing = 'upright-content-raster-doclang512-v1'
        require(identity == {
            'converter': converter,
            'runtimeRevision': runtime_source['runtimeCodeSHA256'],
            'model': repository, 'modelRevision': manifest['revision'],
            'parser': parser, 'preprocessing': preprocessing,
        }, 'Actual compiler identity differs from its selected source or model.')
        models[profile] = {
            'assetsPath': assets, 'assetsSHA256': rows[filename]['sha256'],
            'identity': identity,
        }
    return models


def doclang_package_descriptors(output, original, profiles, runtime_source, source_payload):
    common = {key: value for key, value in original.items() if not key.startswith('runtimePatch')}
    common.update(workerPoolProtocol='tractanda.native-document-pool.v1', runtimeSource=source_payload,
                  runtimeRepository=runtime_source['repository'])
    descriptors = {}
    for profile, row in profiles.items():
        filename = Path(row['assetsPath']).name
        notice_path = f'licenses/Docling/{filename}'
        if profile != '258m':
            B.copy_verified(output / row['assetsPath'], output / notice_path,
                            {'sha256': row['assetsSHA256'], 'size': (output / row['assetsPath']).stat().st_size,
                             'mode': 0o644}, CAP)
        artifact = row['identity']['model'].split('/')[1].lower()
        descriptors[profile] = dict(common, identity=row['identity'], modelDirectory=f'models/{artifact}',
                                    modelManifestPath=notice_path, modelManifestSHA256=row['assetsSHA256'])
    return descriptors


def vendor_facts(arch, manifest_path, descriptor_path, provenance_path, rows, text_pdf=False):
    approved = P.require_admitted(arch, B.DEBIAN_BUILD_OS)['documents']
    manifest = B.read_json(manifest_path, 16 * 1024**2)
    require(P.sha(B.canonical(manifest)) == approved, 'Original vendor supplier component commitment differs.')
    source_entries = {entry['path']: P.file_entry(entry) for entry in manifest['files']}
    current = {row['path']: row for row in rows}
    expected_suppliers = {name: source_entries[name] for name in SUPPLIERS}
    if text_pdf:
        require(B.digest(ROOT / TEXT_PDF_RECIPE) == TEXT_PDF_RECIPE_SHA256,
                'Reviewed text-capable PDF supplier recipe differs.')
        digest, size = REVIEWED_TEXT_PDF[arch]
        expected_suppliers[TEXT_PDF] = dict(expected_suppliers[TEXT_PDF], sha256=digest, size=size)
    require(all(current.get(name) == expected_suppliers[name] for name in SUPPLIERS),
            'Raster supplier bytes differ from the original admitted C ABI.')
    descriptor_sha = B.digest(descriptor_path)
    provenance_sha = B.digest(provenance_path)
    require(descriptor_sha == source_entries[DESCRIPTOR]['sha256']
            and provenance_sha == source_entries[PROVENANCE]['sha256'], 'Vendor descriptor or provenance differs.')
    descriptor = B.read_json(descriptor_path)
    provenance = B.read_json(provenance_path, 16 * 1024**2)
    require(descriptor['architecture'] == arch and descriptor['buildProvenanceSHA256'] == provenance_sha,
            'Original descriptor does not bind this supplier provenance.')
    require(P.hash_string(provenance.get('nativeSourceCommitmentsSHA256'))
            and P.hash_string(provenance.get('nativeRecipeSHA256')),
            'Original provenance does not bind the native C supplier recipe and inputs.')
    result = {
        'originalBaseline': manifest['baseline'],
        'originalComponentManifestSHA256': approved,
        'originalDescriptorSHA256': descriptor_sha,
        'originalBuildProvenanceSHA256': provenance_sha,
        'nativeSourceCommitmentsSHA256': provenance['nativeSourceCommitmentsSHA256'],
        'nativeRecipeSHA256': provenance['nativeRecipeSHA256'],
        'supplierFiles': [current[path] for path in sorted(SUPPLIERS)],
    }
    if text_pdf:
        result['textPDFUpdate'] = {'recipe': TEXT_PDF_RECIPE, 'recipeSHA256': TEXT_PDF_RECIPE_SHA256,
                                   'linkReceiptSHA256': TEXT_PDF_LINK_RECEIPT_SHA256}
    return manifest['documentExtraction'], descriptor, result


def native_closure(root, rows, role, arch):
    dynamic = []
    for row in rows:
        if row['path'].startswith('lib/'):
            with (root / row['path']).open('rb') as stream:
                if stream.read(4) == b'\x7fELF':
                    dynamic.append(row['path'])
    closure = B.runtime_closure(root, rows, arch, dynamic, BASELINE, required_products=(HELPERS[role],))
    required = {}
    paths = [root / name for name in closure['privateELF']]
    paths += [Path(provider['path']) for provider in closure['osLibraries']]
    for path in paths:
        for soname, versions in G.required_versions(path).items():
            required.setdefault(soname, set()).update(versions)
    providers = {item['soname']: Path(item['path']) for item in closure['osLibraries']}
    system = [{'soname': item['soname'], 'provider': item['package'], 'version': item['version'],
               'requiredSymbolVersions': sorted(required.get(item['soname'], ()))}
              for item in closure['osLibraries']]
    private = []
    for name in closure['privateELF']:
        elf = B.elf(root / name, arch, BASELINE)
        private.append({'path': name, 'soname': elf['soname'], 'needed': elf['needed'],
                        'runpath': elf['searchPaths'], 'machine': B.ARCH[arch][1]})
        if elf['soname']:
            providers[elf['soname']] = root / name
    for soname, versions in required.items():
        require(soname in providers and versions <= provided_versions(providers[soname]),
                'Native provider lacks a required symbol version: ' + soname)
    return closure, dynamic, private, system


def provided_versions(path):
    names = set()
    definitions = False
    text = B.run(['/usr/bin/readelf', '--wide', '--version-info', path])
    for line in text.splitlines():
        if line.startswith('Version '):
            definitions = line.startswith('Version definition section')
        if definitions and 'Name:' in line:
            names.add(line.split('Name:', 1)[1].strip().split()[0])
    return names


def prepare(args):
    role, arch = args.component, args.arch
    private = getattr(args, 'doclang_v2_private', False)
    qualified = getattr(args, 'doclang_v2_qualified', False)
    text_pdf = getattr(args, 'text_pdf', False)
    doclang = private or qualified
    require(not text_pdf or qualified, 'The text-capable PDF supplier requires the public DocLang build.')
    if doclang:
        require(role == 'documents', 'DocLang preparation requires the documents component.')
        require(not args.expected_descriptor or P.hash_string(args.expected_descriptor),
                'Invalid expected private descriptor commitment.')
        require((args.output.absolute() == PRIVATE_PREFIX) == (private and bool(args.expected_descriptor)),
                'Only the bound private output can use the compiled execution prefix.')
    baseline = B.native_baseline(arch, BASELINE)
    work, support = args.compile_work.resolve(strict=True), args.runtime_root.resolve(strict=True)
    if private:
        artifact, source, compiler = compiler_input(work, role, arch, baseline, doclang_v2_private=True)
    else:
        artifact, source, compiler = compiler_input(work, role, arch, baseline)
    runtime_source = compiler['runtimeSource']
    source_payload = B.MAC.runtime_source_payload(
        runtime_source, role, 'linux', B.ARCH[arch][0], admitted=qualified)
    qualification_pending = source_payload['qualificationSHA256'] == '0' * 64
    if private:
        require(qualification_pending, 'Private DocLang preparation requires a pending execution tuple.')
    _, toolchain = P.toolchain(args.swift)
    require(toolchain == source['toolchain'], 'The concrete compiler toolchain differs.')
    output, report = args.output.absolute(), args.report.absolute()
    for path in (output, report):
        require(not path.exists() and not path.is_symlink() and not path.is_relative_to(ROOT)
                and not path.is_relative_to(work) and not path.is_relative_to(support),
                'Use new isolated output and report directories.')
    require(not output.is_relative_to(report) and not report.is_relative_to(output),
            'Output and report directories overlap.')
    # A reused raster supplier root may include old vMLX notices and capture records.
    rows = [row for row in P.rows(support, maximum=CAP) if row['path'] not in B.RETIRED_DOCUMENT_RUNTIME_FILES
            and not row['path'].startswith('licenses/RuntimeSources/')]
    if doclang:
        rows = [row for row in rows if not (row['path'].startswith('bin/')
                and row['path'].split('/')[1].endswith('.resources'))]
    helper = 'bin/' + HELPERS[role]
    require(all(row['path'].startswith(('bin/', 'lib/', 'licenses/'))
                and row['path'] not in {helper, DESCRIPTOR, PROVENANCE} for row in rows),
            'Prepared runtime inputs contain an unsupported path.')
    require(0 < sum(row['size'] for row in rows) + artifact.stat().st_size <= CAP,
            'Component input exceeds its fixed bound.')
    if role == 'documents':
        require(all((args.supplier_manifest, args.supplier_descriptor, args.supplier_provenance)),
                'Docling requires all original supplier commitments.')
        document, historical, vendor = vendor_facts(
            arch, args.supplier_manifest, args.supplier_descriptor, args.supplier_provenance, rows,
            text_pdf=text_pdf)
    else:
        require(not any((args.supplier_manifest, args.supplier_descriptor, args.supplier_provenance,
                         args.expected_descriptor)), 'Embedding has no document supplier or descriptor.')
        document, historical, vendor = None, None, None
    B.capacity(output.parent, sum(row['size'] for row in rows) + artifact.stat().st_size, CAP)
    output.mkdir(mode=0o700)
    report.mkdir(mode=0o700)
    P.merge_files(support, output, rows, CAP)
    entry = P.rows(artifact.parent, [artifact.name])[0]
    B.copy_verified(artifact, output / helper, entry, CAP)
    runpath = '$ORIGIN/../lib'
    if role == 'documents':
        runpath += ':$ORIGIN/../lib/tractanda/document-native'
    patcher = Path('/usr/bin/patchelf')
    B.run([patcher, '--set-rpath', runpath, output / helper])
    B.MAC.copy_runtime_source(output, source_payload, runtime_source)
    resources = copy_doclang_resources(artifact, output, compiler['artifact']['resources']) if doclang else None
    rows = P.rows(output, maximum=CAP)
    closure, dynamic, private_elf, system = native_closure(output, rows, role, arch)
    flags = compiler['buildFlags']
    descriptor_digest = None
    document_profiles = {}
    if doclang:
        profiles = doclang_model_profiles(output / helper, resources, runtime_source)
        if qualified:
            document_profiles = doclang_package_descriptors(output, document, profiles, runtime_source, source_payload)
            document = document_profiles.pop('258m')
        provenance = {'schema': 'tractanda.kali-doclang-build.v1', 'baseline': baseline,
                      'sourceFiles': doclang_normalized_sources(source, arch, args.expected_descriptor),
                      'consumerResolved': source['consumerResolved'], 'toolchain': toolchain, 'buildFlags': flags,
                      'vendor': vendor, 'nativeClosure': closure, 'patcherSHA256': B.digest(patcher),
                      'runtimeSource': B.MAC.public_runtime_record(runtime_source)}
        P.write_json(output / PROVENANCE, provenance)
        (output / PROVENANCE).chmod(0o644)
        descriptor = {key: historical[key] for key in ('operatingSystem', 'architecture', 'backend')}
        descriptor.update(
            schema='tractanda.document-native-closure.doclang.v1', modelProfiles=profiles,
            preprocessing='upright-content-raster-doclang512-v1', parser='doclang-v1',
            runtimeBaseRevision=runtime_source['revision'], runtimeSource=source_payload, patchSHA256s={},
            sourceRevisions={'vmlx-swift': runtime_source['revision'], 'mlx': source_payload['mlxRevision']},
            buildProvenanceSHA256=B.digest(output / PROVENANCE),
            files=[row for row in P.rows(output, maximum=CAP) if row['path'] != helper],
            privateDependencies=private_elf, osDependencies=system)
        P.write_json(output / DESCRIPTOR, descriptor)
        (output / DESCRIPTOR).chmod(0o644)
        descriptor_digest = B.digest(output / DESCRIPTOR)
        if args.expected_descriptor:
            require(descriptor_digest == args.expected_descriptor
                    and contains_digest(output / helper, descriptor_digest),
                    'Bound private executable or recomputed descriptor differs.')
            if private:
                for profile in profiles:
                    protocols = json.loads(B.run([output / helper, '--document-profile', profile, 'protocols-v1']))
                    require(protocols == {'workerProtocol': 'tractanda.native-document-worker.v1',
                                          'workerPoolProtocol': 'tractanda.native-document-pool.v1'},
                            'Bound private helper failed exact worker protocol preflight.')
        status = ('PRIVATE_BOUND_READY_FOR_QUALIFICATION' if private else 'QUALIFIED_RUNTIME_BOUND'
                  ) if args.expected_descriptor else ('PRIVATE_UNBOUND' if private else 'QUALIFIED_RUNTIME_UNBOUND')
        candidate = {
            'schema': 'tractanda.kali-doclang-review.v1',
            'status': status, 'qualificationPending': qualification_pending,
            'descriptorSHA256': descriptor_digest, 'profiles': profiles,
            'artifactSHA256': B.digest(output / helper), 'compilerResultSHA256': B.digest(work / 'result.json'),
            'compilerArtifactSHA256': B.digest(artifact), 'executionSource': compiler['executionSource'],
            'files': P.rows(output, maximum=CAP), 'nativeClosure': closure, 'registryUpdated': False,
        }
        P.write_json(report / 'result.json', candidate)
        if private or not args.expected_descriptor:
            return candidate
        source_sha = P.sha(B.canonical(provenance))
    elif role == 'documents':
        normalized, generated = N.normalized_rows(P, ROOT, G.TEMPLATES)
        provenance = {'profile': 'tractanda.kali-docling-normalized-build.v1', 'baseline': baseline,
                      'sourceSelectionProfile': N.SELECTION_PROFILE, 'sourceSelectionRoots': N.SOURCE_ROOTS,
                      'sourceFiles': normalized, 'toolchain': toolchain, 'buildFlags': flags,
                      'vendor': vendor, 'nativeClosure': closure, 'patcherSHA256': B.digest(patcher),
                      'runtimeSource': B.MAC.public_runtime_record(runtime_source),
                      'qualificationPending': qualification_pending}
        P.write_json(output / PROVENANCE, provenance)
        (output / PROVENANCE).chmod(0o644)
        descriptor = {key: historical[key] for key in (
            'operatingSystem', 'architecture', 'backend', 'modelAssetsSHA256', 'preprocessing', 'parser')}
        descriptor.update(schema='tractanda.document-native-closure.v2',
                          runtimeBaseRevision=runtime_source['revision'], runtimeSource=source_payload,
                          # Native raster source commitments, including PDFium, are bound in vendor provenance.
                          patchSHA256s={},
                          sourceRevisions={key: value for key, value in historical['sourceRevisions'].items()
                                           if key not in ('vmlx', 'vmlx-swift', 'mlx', 'mlx-swift')})
        descriptor['sourceRevisions'].update(
            {'vmlx-swift': runtime_source['revision'], 'mlx': source_payload['mlxRevision']})
        descriptor.update(buildProvenanceSHA256=B.digest(output / PROVENANCE),
                          files=[row for row in P.rows(output, maximum=CAP) if row['path'] != helper],
                          privateDependencies=private_elf, osDependencies=system)
        P.write_json(output / DESCRIPTOR, descriptor)
        (output / DESCRIPTOR).chmod(0o644)
        descriptor_digest = B.digest(output / DESCRIPTOR)
        document = {key: value for key, value in document.items() if not key.startswith('runtimePatch')}
        document.update(workerPoolProtocol='tractanda.native-document-pool.v1', runtimeSource=source_payload,
                        runtimeRepository=runtime_source['repository'])
        document['identity'] = dict(document['identity'], converter='tractanda.docling-native.v4-linux-fp32',
                                    runtimeRevision=runtime_source['runtimeCodeSHA256'])
        if args.expected_descriptor:
            require(descriptor_digest == args.expected_descriptor
                    and generated[N.CLIENT]['digests']['kali-' + arch] == descriptor_digest
                    and contains_digest(output / helper, descriptor_digest),
                    'Second-pass executable or stable descriptor differs from the reviewed commitment.')
            B.MAC.verify_document_protocols(output / helper)
            reported = json.loads(B.run([output / helper, '--document-identity-v1']))
            require(reported == document['identity'],
                    'The installed converter execution identity differs from the package declaration.')
        source_sha = P.sha(B.canonical(provenance))
    else:
        source_sha = P.sha(B.canonical({'files': source['files'], 'baseline': baseline,
                                        'toolchain': toolchain, 'flags': flags, 'closure': closure}))
    rows = P.rows(output, maximum=CAP)
    manifest = {'profile': 'tractanda.linux-component-artifacts.v3', 'component': role, 'arch': arch,
                'baseline': {'buildOS': BASELINE, 'minimumCPU': B.ARCH[arch][2], 'swiftABI': '6.4'},
                'modelRevision': P.MODELS[role], 'runtimeRevision': runtime_source['revision'], 'runtimeSource': runtime_source, 'sourceInputsSHA256': source_sha,
                'executionSource': compiler['executionSource'],
                'recipe': {'path': 'scripts/prepare-kali-linux-component.py', 'sha256': B.digest(Path(__file__))},
                'patches': [],
                'toolchain': toolchain, 'files': rows, 'dynamicLoads': dynamic,
                'runtimeNotices': [row['path'] for row in rows if row['path'].startswith('licenses/')],
                'documentExtraction': document}
    if document_profiles:
        manifest['documentProfiles'] = document_profiles
    digest = P.sha(B.canonical(manifest))
    path = report / 'component.json'
    P.write_json(path, manifest)
    if not qualification_pending:
        P.component(path, output, role, arch, digest, BASELINE)
    result = {'profile': PROFILE, 'status': 'PREPARED_CANDIDATE_QUALIFICATION_PENDING' if qualification_pending else 'PREPARED_NOT_ADMITTED_NOT_MODEL_EXECUTED',
              'qualificationPending': qualification_pending,
              'component': role, 'architecture': arch, 'baseline': baseline, 'manifestSHA256': digest,
              'descriptorSHA256': descriptor_digest, 'secondPassBound': bool(args.expected_descriptor),
              'artifactSHA256': B.digest(output / helper), 'originalCompilerSHA256': compiler['artifact']['sha256'],
              'nativeClosure': closure, 'registryUpdated': False}
    P.write_json(report / 'result.json', result)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--component', choices=HELPERS, required=True)
    parser.add_argument('--arch', choices=B.ARCH, required=True)
    for name in ('compile-work', 'runtime-root', 'swift', 'output', 'report'):
        parser.add_argument('--' + name, type=Path, required=True)
    for name in ('supplier-manifest', 'supplier-descriptor', 'supplier-provenance'):
        parser.add_argument('--' + name, type=Path)
    parser.add_argument('--expected-descriptor')
    documents = parser.add_mutually_exclusive_group()
    documents.add_argument('--doclang-v2-private', action='store_true')
    documents.add_argument('--doclang-v2-qualified', action='store_true')
    parser.add_argument('--text-pdf', action='store_true',
                        help='Bind the reviewed text-capable PDFium wrapper to a public DocLang component.')
    print(json.dumps(prepare(parser.parse_args()), indent=2))


if __name__ == '__main__':
    main()
