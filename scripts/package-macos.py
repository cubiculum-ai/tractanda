#!/usr/bin/env python3
"""Assemble a self-contained, signed macOS preview. Does not install, notarize, or publish.

Requires built first-party executables and Apple's command-line tools. Optional Granite
weights/runtime are explicit inputs; this script never downloads or chooses a model.
"""
import argparse
import importlib.util
import os
import stat
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess


ROOT = Path(__file__).resolve().parents[1]
DOCUMENT_RESOURCES = Path('Packages/TractandaDocuments/Sources/TractandaDocumentConverter/Resources')
MODEL_MANIFEST = str(DOCUMENT_RESOURCES / 'ModelAssets.json')
MAX_CMLX_METALLIB_BYTES = 64 * 1024 * 1024
MODEL_MANIFEST_SHA = "64894c93726b0b76d2eb5c20f001c61d6fc2eea1ef848b23773ba60cae9e00ef"
DOCUMENT_PROTOCOLS = {'workerProtocol': 'tractanda.native-document-worker.v1',
                      'workerPoolProtocol': 'tractanda.native-document-pool.v1'}
DOCLANG_RUNTIME_SHA = '59aaa96c65aef345f30fbba2e36278f7e51baf8fbb48cb4e1fd7f71fd78f3c20'
DOCLANG_CONVERTER_PATH = 'libexec/tractanda/documents/tractanda-document-converter'
DOCLANG_PROFILES = {
    'v2-500m': ('granite-docling-v2-500m-mlx', 'DocLang500MAssets.json',
                '9437643053b1706fae1c787144da6fd6a18a7632d445578f1917d7551914ab6e'),
    'v2-2b': ('granite-docling-v2-2b', 'DocLang2BAssets.json',
              '513de0692055fe75a49237a1853123bebec507fb565176d08c7b8bd0dc0eabcc'),
}
MODEL_ARTIFACT_MANIFEST = 'config/model-artifacts.json'
MODEL_ARTIFACT_MANIFEST_SHA = 'b070ab3d50367319a24f99256f3b65d5926d912a2c851965c5a3c83ac9e6e17d'
MODEL_ARTIFACT_EXTENSIONS = {'.json', '.safetensors', '.txt', '.model', '.tiktoken', '.md', '.jinja'}

def run(*args):
    try:
        return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)
    except subprocess.CalledProcessError as error:
        # Keep the actual tool reason bounded and available in durable operator logs.
        output = (error.output or '')[:4096]
        raise RuntimeError(f'{Path(args[0]).name} failed ({error.returncode}): {output.strip()}') from error


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def copy_tree(source, target):
    if source.is_symlink():
        raise ValueError(f'Input must not be a symbolic link: {source}')
    for path in source.rglob('*'):
        if path.is_symlink():
            raise ValueError(f'Input contains a symbolic link: {path}')
    shutil.copytree(source, target, dirs_exist_ok=True)


def selected_runtime_receipt(path):
    spec = importlib.util.spec_from_file_location('package_vmlx_source', ROOT / 'scripts/vmlx-source.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    if path.is_symlink() or not path.is_file() or path.stat().st_size > 1024**2:
        raise ValueError('Runtime source receipt must be a bounded regular JSON file.')
    receipt = json.loads(path.read_text())
    if receipt.get('schema') == 'tractanda.vmlx-public-source.v1':
        public_runtime_record(receipt)
    else:
        module.validate_receipt(receipt)
    return receipt


def public_runtime_record(receipt):
    """Publish exact source identity without exposing private paths or held-stack rows."""
    keys = {'schema', 'repository', 'publicRepository', 'revision', 'tree', 'submodules',
            'gitmodules', 'runtimeCodeSHA256', 'behaviorSources', 'captureReceiptSHA256'}
    if receipt.get('schema') == 'tractanda.vmlx-public-source.v1':
        if set(receipt) != keys:
            raise ValueError('Invalid public runtime source fields.')
        result = receipt
    else:
        spec = importlib.util.spec_from_file_location('public_vmlx_source', ROOT / 'scripts/vmlx-source.py')
        module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
        module.validate_receipt(receipt)
        result = {key: receipt[key] for key in ('repository', 'revision', 'tree', 'submodules',
                  'runtimeCodeSHA256', 'behaviorSources')}
        result.update(schema='tractanda.vmlx-public-source.v1',
                      publicRepository=receipt['repository'] if receipt['mode'] != 'local' else
                          'https://github.com/cubiculum-ai/vmlx-swift.git',
                      gitmodules=receipt.get('gitmodules', []), captureReceiptSHA256=receipt['receiptSHA256'])
    if (result['repository'] not in ('local-shared', 'https://github.com/cubiculum-ai/vmlx-swift.git',
                                     'https://github.com/osaurus-ai/vmlx-swift.git')
            or result['publicRepository'] not in ('https://github.com/cubiculum-ai/vmlx-swift.git',
                                                 'https://github.com/osaurus-ai/vmlx-swift.git')
            or not re.fullmatch('[0-9a-f]{40}', result['revision'])
            or not re.fullmatch('[0-9a-f]{40}', result['tree'])
            or any(not re.fullmatch('[0-9a-f]{64}', result[key]) for key in
                   ('runtimeCodeSHA256', 'captureReceiptSHA256'))):
        raise ValueError('Invalid public runtime source identity.')
    for key in ('submodules', 'gitmodules', 'behaviorSources'):
        if not isinstance(result[key], list) or len(result[key]) > 256:
            raise ValueError('Public source provenance inventory exceeds its bound.')
        for row in result[key]:
            path = row.get('path', '')
            if not isinstance(path, str) or path.startswith('/') or '..' in Path(path).parts:
                raise ValueError('Public source provenance paths must be repository-relative.')
    raw = json.dumps(result, sort_keys=True)
    if '/Users/' in raw or 'held' in result or 'stacks' in result:
        raise ValueError('Private runtime capture annotations cannot enter a public payload.')
    return result


def runtime_execution_sha256(record):
    stable = {'runtimeCodeSHA256': record['runtimeCodeSHA256'],
              'behaviorSources': sorted(record['behaviorSources'], key=lambda row: row['path'])}
    return hashlib.sha256(json.dumps(stable, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def verify_selected_runtime_candidate(host, receipt=None, runner=None):
    """Source binding is evidence, never runtime qualification or an admission grant."""
    invoke = run if runner is None else runner
    try:
        raw = invoke(str(host), '--runtime-source-v1')
    except RuntimeError:
        if receipt is not None:
            raise ValueError('Selected helper has no compiled runtime source binding.')
        return None  # Historical helper; finite historical descriptor validation still applies.
    try:
        metadata = json.loads(raw)
    except (TypeError, ValueError) as error:
        raise ValueError('Invalid compiled runtime source binding.') from error
    keys = {'schema', 'vmlxRevision', 'mlxRevision', 'runtimeCodeSHA256', 'receiptSHA256', 'qualified'}
    if (not isinstance(metadata, dict) or set(metadata) != keys
            or metadata['schema'] != 'tractanda.compiled-runtime-source.v1'
            or not re.fullmatch('[0-9a-f]{40}', metadata['vmlxRevision'])
            or not re.fullmatch('[0-9a-f]{40}', metadata['mlxRevision'])
            or not re.fullmatch('[0-9a-f]{64}', metadata['receiptSHA256'])
            or not re.fullmatch('[0-9a-f]{64}', metadata['runtimeCodeSHA256'])
            or type(metadata['qualified']) is not bool):
        raise ValueError('Invalid compiled runtime source binding.')
    if receipt is not None:
        mlx = next(row['revision'] for row in receipt['submodules'] if row['path'] == 'Source/Cmlx/mlx')
        capture_sha = receipt.get('receiptSHA256', receipt.get('captureReceiptSHA256'))
        if (metadata['vmlxRevision'], metadata['mlxRevision'], metadata['runtimeCodeSHA256'], metadata['receiptSHA256']) != (
                receipt['revision'], mlx, receipt['runtimeCodeSHA256'], capture_sha):
            raise ValueError('Compiled helper differs from selected runtime source receipt.')
    return metadata


def runtime_source_payload(receipt, role, platform, arch, admitted=True):
    spec = importlib.util.spec_from_file_location('package_vmlx_binding', ROOT / 'scripts/vmlx-source.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    record = public_runtime_record(receipt)
    mlx = next(row['revision'] for row in record['submodules'] if row['path'] == 'Source/Cmlx/mlx')
    execution = runtime_execution_sha256(record)
    registry = json.loads((ROOT / 'Sources/TractandaSetup/Resources/runtime-source-admissions.json').read_text())
    if registry.get('schema') != 'tractanda.runtime-source-admissions.v1':
        raise ValueError('Invalid selected runtime admission registry.')
    matches = [entry for entry in registry['entries'] if entry['component'] == role
               and entry['platform'] == platform and entry['arch'] == arch
               and entry['runtimeCodeSHA256'] == receipt['runtimeCodeSHA256']
               and entry['executionSHA256'] == execution]
    if len(matches) > 1 or (admitted and (len(matches) != 1 or matches[0]['qualificationSHA256'] == '0' * 64)):
        raise ValueError('Selected runtime requires focused qualification and finite package admission.')
    raw = (json.dumps(record, indent=2, sort_keys=True) + '\n').encode()
    return {'schema': 'tractanda.runtime-source-payload.v1', 'vmlxRevision': receipt['revision'],
            'mlxRevision': mlx, 'runtimeCodeSHA256': receipt['runtimeCodeSHA256'], 'executionSHA256': execution, 'sourceReceiptSHA256': record['captureReceiptSHA256'],
            'sourceManifestPath': 'licenses/RuntimeSources/' + role + '.json',
            'sourceManifestSHA256': hashlib.sha256(raw).hexdigest(),
            'qualificationSHA256': matches[0]['qualificationSHA256'] if matches else '0' * 64}


def embedding_descriptor(host, model_directory, runner=None, runtime_source=None, platform='macos', arch='arm64'):
    """Require the actual helper's pinned profile; weights may be provisioned on demand."""
    profile = json.loads((run if runner is None else runner)(str(host), '--describe'))
    source = None
    runtime_revision = '61a4b20d4ad01b10466e8fc94c50402a9f994430'
    if runtime_source is not None:
        verify_selected_runtime_candidate(host, runtime_source, runner)
        source = runtime_source_payload(runtime_source, 'embeddings', platform, arch)
        runtime_revision = source['vmlxRevision']
    if (profile.get('alias') != 'tractanda-granite-embedding-311m-multilingual-r2-vmlx-fp32-44399559'
            or profile.get('modelRevision') != '44399559930365213510b1ee2eb15ded83374f0e'
            or profile.get('vmlxRevision') != runtime_revision
            or profile.get('dimensions') != 768 or profile.get('pooling') != 'cls'
            or profile.get('normalization') != 'l2'):
        raise ValueError('The embedding helper does not describe the bundled Granite profile.')
    if source is not None:
        expected_revision = ('44399559930365213510b1ee2eb15ded83374f0e:weights-bf16:compute-f32:'
            'dcb6431bfa6e817fe100a2b0521360cec3383963b03fa966b685de18ca310d31:runtime-code-'
            + source['runtimeCodeSHA256'])
        if profile.get('revision') != expected_revision:
            raise ValueError('Embedding semantic recipe differs from the captured runtime code identity.')
    artifact = model_artifacts()['granite-embedding-311m-multilingual-r2']
    assets = profile.get('assets')
    expected_assets = {entry['path']: entry['sha256'] for entry in artifact['files']}
    if not isinstance(assets, dict) or assets != expected_assets or 'model.safetensors' not in assets:
        raise ValueError('The embedding helper has no pinned model asset set.')
    if model_directory is not None:
        validate_artifact_directory(model_directory, artifact)
    result = {
        'backend': 'vmlx-granite-embedding-f32-v1',
        'modelDirectory': 'models/granite-embedding-311m-multilingual-r2',
        'model': profile['alias'], 'modelRevision': profile['revision'],
        'dimensions': profile['dimensions'],
    }
    if source is not None:
        result['runtimeSource'] = source
    return result


def metal_resource_identity(path):
    metadata = path.lstat()
    if (not stat.S_ISREG(metadata.st_mode) or metadata.st_size <= 0
            or metadata.st_size > MAX_CMLX_METALLIB_BYTES
            or metadata.st_mode & 0o777 != 0o644):
        raise ValueError('Metal resource must be a bounded regular file with mode 0644.')
    return digest(path), metadata.st_size, metadata.st_mode & 0o777


def resource_bundle_inventory(root):
    if root.is_symlink() or not root.is_dir():
        raise ValueError('Resource bundle must be a real directory.')
    entries = {'.': ('directory', root.stat().st_mode & 0o777)}
    for path in root.rglob('*'):
        if path.is_symlink() or not (path.is_dir() or path.is_file()):
            raise ValueError('Resource bundle contains a link or special file.')
        entries[path.relative_to(root).as_posix()] = (
            'directory' if path.is_dir() else digest(path), path.stat().st_mode & 0o777)
    if root.name == 'mlx-swift_Cmlx.bundle':
        # Terminal SwiftPM needs the known duplicate loader placement. Both
        # placements derive from the same verified source-bound Contents Metal library.
        metal = root / 'Contents/Resources/default.metallib'
        try:
            contents_identity = metal_resource_identity(metal)
        except (OSError, ValueError) as error:
            raise ValueError('Cmlx needs a validated source-bound Contents Metal resource.') from error
        expected = (contents_identity[0], contents_identity[2])
        if entries.get('Contents/Resources/default.metallib') != expected:
            raise ValueError('Cmlx Contents Metal resource changed during inventory.')
        duplicate = root / 'default.metallib'
        if 'default.metallib' in entries and metal_resource_identity(duplicate) != contents_identity:
            raise ValueError('Existing Cmlx duplicate Metal resource differs.')
        entries['default.metallib'] = expected
    return entries


def selected_resource_bundles(directory):
    return [bundle for bundle in sorted(directory.glob('*.bundle')) if 'Tests' not in bundle.name]


def validate_resource_collisions(bundles):
    """Fail before any large payload copies; only the known duplicate is projected."""
    seen = {}
    for bundle in bundles:
        inventory = resource_bundle_inventory(bundle)
        if bundle.name in seen and seen[bundle.name] != inventory:
            raise ValueError('Conflicting shared runtime resources: ' + bundle.name)
        seen[bundle.name] = inventory


def merge_resource_bundle(source, target):
    """Shared MLX resources must be byte/mode identical; never flatten-overwrite."""
    def prepare_known_duplicate(root):
        if root.name == 'mlx-swift_Cmlx.bundle' and not (root / 'default.metallib').exists():
            shutil.copyfile(root / 'Contents/Resources/default.metallib', root / 'default.metallib')
            (root / 'default.metallib').chmod(0o644)
    source_inventory = resource_bundle_inventory(source)
    if target.exists():
        if resource_bundle_inventory(target) != source_inventory:
            raise ValueError('Conflicting shared runtime resources: ' + target.name)
        prepare_known_duplicate(target)
        return
    copy_tree(source, target)
    prepare_known_duplicate(target)


def prepare_signed_metal_layout(output, relative_directory='bin'):
    """Keep a signable structured bundle and the pinned loader's first lookup path."""
    directory = output / relative_directory
    bundle = directory / 'mlx-swift_Cmlx.bundle'
    if not bundle.exists():
        return
    resource_bundle_inventory(bundle)  # Validate both placements before changing the copy.
    contents = bundle / 'Contents/Resources/default.metallib'
    colocated = directory / 'mlx.metallib'
    contents_identity = metal_resource_identity(contents)
    if colocated.exists() or colocated.is_symlink():
        if metal_resource_identity(colocated) != contents_identity:
            raise ValueError('Colocated source-bound Metal resource collision.')
    else:
        shutil.copyfile(contents, colocated)
        colocated.chmod(0o644)
        if metal_resource_identity(colocated) != contents_identity:
            raise ValueError('Colocated Metal resource copy differs.')
    redundant = bundle / 'default.metallib'
    if redundant.exists():
        # Already verified exact byte/type/mode equality; never remove another root entry.
        redundant.unlink()


def validate_docling_model(directory):
    spec = importlib.util.spec_from_file_location('docling_model_validator', ROOT / 'scripts/validate-docling-model.py')
    validator = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(validator)
    return validator.validate_model_directory(directory)


def model_artifacts():
    path = ROOT / MODEL_ARTIFACT_MANIFEST
    if digest(path) != MODEL_ARTIFACT_MANIFEST_SHA:
        raise ValueError('Pinned model artifact manifest bytes changed.')
    raw = json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(raw, dict) or set(raw) != {'schemaVersion', 'artifacts'} or raw['schemaVersion'] != 1:
        raise ValueError('Pinned model artifact manifest has an unsupported shape.')
    pinned = {
        'granite-embedding-311m-multilingual-r2':
            ('ibm-granite/granite-embedding-311m-multilingual-r2', '44399559930365213510b1ee2eb15ded83374f0e'),
        'granite-docling-258m-mlx':
            ('ibm-granite/granite-docling-258M-mlx', 'a8b999991fe8c521a0cec749973414eaaf823731'),
        'granite-docling-v2-500m-mlx':
            ('ibm-granite/granite-docling-v2-500m-mlx', 'e3039ddaed7428f7ce76cc17b6f55c116fd273fe'),
        'granite-docling-v2-2b':
            ('ibm-granite/granite-docling-v2-2b', '1a542535d21bf6cc423f9b0fa96e94641b65217a'),
    }
    artifacts = {}
    for artifact in raw['artifacts']:
        if not isinstance(artifact, dict) or set(artifact) != {'identifier', 'repository', 'revision', 'files'}:
            raise ValueError('Pinned model artifact entry has an unsupported shape.')
        identifier = artifact['identifier']
        if identifier in artifacts or identifier not in pinned:
            raise ValueError('Pinned model artifact identifier is invalid or duplicated.')
        if (artifact.get('repository'), artifact.get('revision')) != pinned[identifier]:
            raise ValueError('Pinned model artifact repository or revision changed.')
        if (not isinstance(artifact['repository'], str)
                or not re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', artifact['repository'])
                or not isinstance(artifact['revision'], str)
                or not re.fullmatch(r'[0-9a-f]{40}', artifact['revision'])
                or not isinstance(artifact['files'], list) or not artifact['files']):
            raise ValueError('Pinned model artifact revision or file list is invalid.')
        seen = set()
        for entry in artifact['files']:
            if (not isinstance(entry, dict) or set(entry) != {'path', 'size', 'sha256'}
                    or not isinstance(entry['path'], str) or not entry['path']
                    or Path(entry['path']).is_absolute() or Path(entry['path']).as_posix() != entry['path']
                    or '..' in Path(entry['path']).parts or '\\' in entry['path']
                    or Path(entry['path']).suffix.lower() not in MODEL_ARTIFACT_EXTENSIONS
                    or type(entry['size']) is not int or entry['size'] <= 0
                    or not re.fullmatch(r'[0-9a-f]{64}', entry['sha256'])
                    or entry['path'] in seen):
                raise ValueError('Pinned model artifact file metadata is invalid.')
            seen.add(entry['path'])
        artifacts[identifier] = artifact
    if artifacts.keys() != pinned.keys():
        raise ValueError('Pinned model artifact set is incomplete.')
    return artifacts


def validate_artifact_directory(directory, artifact):
    """Verify an optional offline snapshot against the checked-in fixed-revision manifest."""
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError('Model artifact root must be a real directory.')
    expected = {entry['path']: entry for entry in artifact['files']}
    actual = {}
    for path in directory.rglob('*'):
        if path.is_symlink() or not (path.is_file() or path.is_dir()):
            raise ValueError('Model artifact contains a link or special file.')
        if path.is_file():
            relative = path.relative_to(directory).as_posix()
            actual[relative] = {'size': path.stat().st_size, 'sha256': digest(path)}
    if actual != {name: {'size': row['size'], 'sha256': row['sha256']} for name, row in expected.items()}:
        raise ValueError('Offline model snapshot differs from the pinned artifact manifest.')
    return True


def verify_document_protocols(converter):
    try:
        value = json.loads(run(str(converter), 'protocols-v1'))
    except (ValueError, RuntimeError) as error:
        raise ValueError('Document converter capability probe failed.') from error
    if value != DOCUMENT_PROTOCOLS:
        raise ValueError('Document converter lacks the required native pool protocol.')
    return value


def verify_document_identity(converter, expected, profile=None):
    profile_argument = ['--document-profile', profile] if profile is not None else []
    try:
        value = json.loads(run(str(converter), *profile_argument, '--document-identity-v1'))
    except (ValueError, RuntimeError) as error:
        raise ValueError('Document converter identity probe failed.') from error
    if value != expected:
        raise ValueError('The document converter execution identity differs from the package declaration.')
    return value


def document_descriptor(converter, model_directory, runtime_source=None):
    if runtime_source is None:
        raise ValueError('Document packaging requires the exact runtime-source.json from the helper compiler.')
    if converter.is_symlink() or not stat.S_ISREG(converter.stat().st_mode) or not os.access(converter, os.X_OK):
        raise ValueError('Document converter must be a regular executable.')
    if run('/usr/bin/lipo', '-archs', str(converter)).strip() != 'arm64':
        raise ValueError('Document converter must target macOS arm64.')
    verify_document_protocols(converter)
    verify_selected_runtime_candidate(converter, runtime_source)
    source = runtime_source_payload(runtime_source, 'documents', 'macos', 'arm64')
    manifest = ROOT / MODEL_MANIFEST
    if digest(manifest) != MODEL_MANIFEST_SHA:
        raise ValueError('Pinned Docling model manifest differs.')
    artifacts = model_artifacts()
    docling_artifact = artifacts['granite-docling-258m-mlx']
    validate_docling_source_artifact(docling_artifact)
    if model_directory is not None:
        validate_artifact_directory(model_directory, docling_artifact)
        validate_docling_model(model_directory)
    result = {
        'converterPath': (DOCLANG_CONVERTER_PATH if source['runtimeCodeSHA256'] == DOCLANG_RUNTIME_SHA
                          else 'bin/tractanda-document-converter'),
        'identity': {'converter': 'tractanda.docling-native.v3-shared-source',
                     'model': 'ibm-granite/granite-docling-258M-mlx',
                     'modelRevision': docling_artifact['revision'],
                     'runtimeRevision': source['runtimeCodeSHA256'],
                     'preprocessing': 'opaque-rgb-content-crop-hf4561-pillow123-grid-v2',
                     'parser': 'doctags-strict-v1'},
        'workerProtocol': 'tractanda.native-document-worker.v1',
        'workerPoolProtocol': 'tractanda.native-document-pool.v1',
        'modelDirectory': 'models/granite-docling-258m-mlx',
        'modelManifestPath': 'licenses/Docling/ModelAssets.json',
        'modelManifestSHA256': MODEL_MANIFEST_SHA,
        'runtimeRepository': runtime_source['repository'],
        'runtimeSource': source,
        'noticePaths': ['licenses/Docling/Granite-Docling-LICENSE',
                        'licenses/Docling/Granite-Docling-MODEL-NOTICE.md',
                        'licenses/Docling/Pillow-LICENSE',
                        'licenses/optional-embedding-host/vmlx-swift/LICENSE',
                        'licenses/optional-embedding-host/vmlx-swift/ACKNOWLEDGMENTS.md'],
    }
    verify_document_identity(converter, result['identity'])
    return result


def validate_docling_source_artifact(artifact, manifest=MODEL_MANIFEST):
    source = json.loads((ROOT / manifest).read_text(encoding='utf-8'))
    source_files = {row['file']: {'size': row['bytes'], 'sha256': row['sha256']} for row in source['files']}
    artifact_files = {row['path']: {'size': row['size'], 'sha256': row['sha256']} for row in artifact['files']}
    if source.get('revision') != artifact['revision'] or source_files != artifact_files:
        raise ValueError('Docling artifact entries differ from the pinned source model manifest.')


def document_profiles(converter, baseline):
    if baseline['converterPath'] != DOCLANG_CONVERTER_PATH:
        return {}
    artifacts = model_artifacts()
    resources = converter.parent / 'TractandaDocuments_TractandaDocumentConverter.bundle/Contents/Resources'
    profiles = {}
    for profile, (identifier, filename, asset_sha) in DOCLANG_PROFILES.items():
        source_manifest = DOCUMENT_RESOURCES / filename
        if (digest(ROOT / source_manifest) != asset_sha or digest(resources / filename) != asset_sha):
            raise ValueError('Packaged DocLang model manifest differs from the pinned converter resource.')
        artifact = artifacts[identifier]
        validate_docling_source_artifact(artifact, source_manifest)
        identity = {
            'converter': 'tractanda.docling-native.v5-granite-doclang',
            'model': artifact['repository'], 'modelRevision': artifact['revision'],
            'runtimeRevision': DOCLANG_RUNTIME_SHA,
            'preprocessing': 'upright-content-raster-doclang512-v1', 'parser': 'doclang-v1',
        }
        verify_document_identity(converter, identity, profile)
        profiles[profile] = dict(baseline, identity=identity, modelDirectory='models/' + identifier,
                                 modelManifestPath='licenses/Docling/' + filename, modelManifestSHA256=asset_sha)
    return profiles


def copy_runtime_source(output, summary, receipt):
    destination = output / summary['sourceManifestPath']
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(json.dumps(public_runtime_record(receipt), indent=2, sort_keys=True) + '\n')
    if digest(destination) != summary['sourceManifestSHA256']:
        raise ValueError('Selected runtime source manifest changed during copy.')


def copy_docling_payload(converter, model_directory, output, descriptor, runtime_source=None, profiles=None):
    binary = output / descriptor['converterPath']
    binary.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(converter, binary)
    for bundle in selected_resource_bundles(converter.parent):
        merge_resource_bundle(bundle, binary.parent / bundle.name)
    if model_directory is not None:
        copy_tree(model_directory, output / descriptor['modelDirectory'])
        validate_artifact_directory(output / descriptor['modelDirectory'], model_artifacts()['granite-docling-258m-mlx'])
        validate_docling_model(output / descriptor['modelDirectory'])
    notices = ROOT / 'Packages/TractandaDocuments/ThirdPartyNotices'
    destination = output / 'licenses/Docling'
    destination.mkdir(parents=True, exist_ok=True)
    for name in ('Granite-Docling-LICENSE', 'Granite-Docling-MODEL-NOTICE.md', 'Pillow-LICENSE'):
        shutil.copyfile(notices / name, destination / name)
    shutil.copyfile(ROOT / MODEL_MANIFEST, output / descriptor['modelManifestPath'])
    for profile, (_, filename, expected) in DOCLANG_PROFILES.items():
        if profiles and profile in profiles:
            target = output / profiles[profile]['modelManifestPath']
            shutil.copyfile(ROOT / DOCUMENT_RESOURCES / filename, target)
            if digest(target) != expected or digest(binary.parent / (
                    'TractandaDocuments_TractandaDocumentConverter.bundle/Contents/Resources/' + filename)) != expected:
                raise ValueError('DocLang model manifest changed during package copy.')
    copy_runtime_source(output, descriptor['runtimeSource'], runtime_source)
    for path in descriptor['noticePaths']:
        if not (output / path).is_file():
            raise ValueError('Missing document runtime/model notice: ' + path)
    return True


def copy_public_source(root, output):
    """Use the reviewed index, never ignored research files or Python caches."""
    selected = ['templates', 'examples', 'docs', 'plugins', 'LICENSES',
                'LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'README.md', 'install.sh']
    subprocess.run(['git', 'diff', '--exit-code', '--quiet', '--', *selected], cwd=root, check=True)
    raw = subprocess.check_output(['git', 'ls-files', '--stage', '-z', '--', *selected], cwd=root)
    if not raw:
        raise ValueError('Package from a staged, audited Git source checkout.')
    for entry in raw.split(b'\0'):
        if not entry:
            continue
        metadata, relative = entry.decode().split('\t', 1)
        mode, object_id, stage = metadata.split()
        if stage != '0' or mode not in {'100644', '100755'}:
            raise ValueError('Public payload must contain only reviewed regular files.')
        path = Path(relative)
        if path.is_absolute() or '..' in path.parts:
            raise ValueError('Invalid public source path.')
        target = output / ('licenses' if path.parts[0] == 'LICENSES' else path.parts[0])
        target = target.joinpath(*path.parts[1:])
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(subprocess.check_output(['git', 'cat-file', 'blob', object_id], cwd=root))
        target.chmod(int(mode, 8) & 0o777)


def dependencies(binary):
    return [line.strip().split(' (', 1)[0] for line in run('/usr/bin/otool', '-L', str(binary)).splitlines()[1:]]


def rpaths(binary):
    lines = run('/usr/bin/otool', '-l', str(binary)).splitlines()
    paths = []
    for i, line in enumerate(lines):
        if line.strip() == 'cmd LC_RPATH':
            paths.append(lines[i + 2].strip().split('path ', 1)[1].split(' (offset ', 1)[0])
    return paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-products', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--version', default='0.1.0-poc.1')
    parser.add_argument('--sign-identity', default='-', help='Developer ID identity, or - for a local ad-hoc build')
    parser.add_argument('--embeddings-host', type=Path, required=True,
                        help='Built local embedding worker; model weights are optional.')
    parser.add_argument('--model-directory', type=Path)
    parser.add_argument('--document-converter', type=Path, required=True,
                        help='Built local document converter; model weights are optional.')
    parser.add_argument('--document-model-directory', type=Path)
    parser.add_argument('--embedding-runtime-source', type=Path, help='Exact runtime-source.json from the helper compiler.')
    parser.add_argument('--document-runtime-source', type=Path, help='Exact runtime-source.json from the helper compiler.')
    parser.add_argument('--include-model-weights', action='store_true',
                        help='Include both complete pinned model directories for offline operation.')
    args = parser.parse_args()
    root = ROOT
    output = args.output.resolve()
    products = args.build_products.resolve()
    if output.exists():
        parser.error('Output must be a new directory; existing releases are not overwritten.')
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._+-]{0,79}', args.version):
        parser.error('Invalid release version.')
    if args.model_directory and not args.embeddings_host:
        parser.error('Embedding weights require the embedding host.')
    if args.document_model_directory and not args.document_converter:
        parser.error('Document weights require the document converter.')
    if bool(args.model_directory and args.document_model_directory) != args.include_model_weights:
        parser.error('--include-model-weights requires both complete model directories; omit both for a slim package.')
    if bool(args.model_directory) != bool(args.document_model_directory):
        parser.error('Offline packages must include both model directories or neither.')
    embedding_source = selected_runtime_receipt(args.embedding_runtime_source) if args.embedding_runtime_source else None
    document_source = selected_runtime_receipt(args.document_runtime_source) if args.document_runtime_source else None
    preflight_embedding = embedding_descriptor(args.embeddings_host, args.model_directory,
        runtime_source=embedding_source) if args.embeddings_host else None
    document = (document_descriptor(args.document_converter, args.document_model_directory, document_source)
                if args.document_converter else None)
    profiles = document_profiles(args.document_converter, document) if document else {}
    resource_roots = [products]
    if args.embeddings_host:
        resource_roots.append(args.embeddings_host.resolve().parent)
    if args.document_converter and not profiles:
        resource_roots.append(args.document_converter.parent)
    validate_resource_collisions([bundle for resource_root in resource_roots
                                  for bundle in selected_resource_bundles(resource_root)])
    if profiles:
        validate_resource_collisions(selected_resource_bundles(args.document_converter.parent))
    output.mkdir(parents=True)
    (output / 'bin').mkdir()
    (output / 'lib').mkdir()
    identifiers = {
        'tractanda': 'ai.tractanda.server', 'tractanda-tui': 'ai.tractanda.tui',
        'tractanda-mcp': 'ai.tractanda.mcp', 'tractanda-setup': 'ai.tractanda.setup',
    }
    if args.version in ('0.1.0-poc.17', '0.1.0-poc.17.1'):
        identifiers['tractanda-layout17'] = 'ai.tractanda.layout17'
    for name in identifiers:
        if run('/usr/bin/lipo', '-archs', str(products / name)).strip() != 'arm64':
            raise ValueError('The initial downloadable preview targets macOS arm64.')
        shutil.copy2(products / name, output / 'bin' / name)
    identifiers = {'bin/' + name: identifier for name, identifier in identifiers.items()}
    for bundle in selected_resource_bundles(products):
        merge_resource_bundle(bundle, output / 'bin' / bundle.name)
    copy_public_source(root, output)
    artifacts_path = output / 'models/manifest.json'
    artifacts_path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(root / MODEL_ARTIFACT_MANIFEST, artifacts_path)
    embedding = None
    if args.embeddings_host:
        host = args.embeddings_host.resolve()
        embedding = preflight_embedding
        if embedding_source is not None:
            copy_runtime_source(output, embedding['runtimeSource'], embedding_source)
        shutil.copy2(host, output / 'bin/tractanda-embeddings')
        identifiers['bin/tractanda-embeddings'] = 'ai.tractanda.embeddings'
        for bundle in selected_resource_bundles(host.parent):
            destination = output / 'bin' / bundle.name
            merge_resource_bundle(bundle, destination)
        if args.model_directory:
            copy_tree(args.model_directory.resolve(), output / embedding['modelDirectory'])
            validate_artifact_directory(output / embedding['modelDirectory'], model_artifacts()['granite-embedding-311m-multilingual-r2'])
        # Model/runtime notices come from the same audited source snapshot.
        for name in ('LICENSE', 'README.md', 'NOTICE', 'Gemma-Terms.html', 'Gemma-Prohibited-Use-Policy.html'):
            if not (output / 'licenses/Granite' / name).is_file():
                raise ValueError('Missing bundled Granite/tokenizer notice: ' + name)
    if document:
        copy_docling_payload(args.document_converter, args.document_model_directory, output, document,
                             document_source, profiles)
        identifiers[document['converterPath']] = 'ai.tractanda.document-converter'
    prepare_signed_metal_layout(output)
    runtime_directories = [output / 'bin']
    if profiles:
        document_directory = Path(document['converterPath']).parent
        prepare_signed_metal_layout(output, document_directory)
        runtime_directories.append(output / document_directory)
    executables = {output / path: identifier for path, identifier in identifiers.items()}
    scan = []
    for binary in executables:
        scan += ['--scan-executable', str(binary)]
    run('/usr/bin/xcrun', 'swift-stdlib-tool', '--copy', '--platform', 'macosx',
        '--destination', str(output / 'lib'), *scan)
    (output / 'lib/README.txt').write_text('Runtime libraries required beyond the supported macOS system libraries are retained here.\n')
    binaries = list(executables) + list((output / 'lib').glob('*.dylib'))
    for binary in binaries:
        for dependency in dependencies(binary):
            if dependency.startswith(('/System/', '/usr/lib/')):
                continue
            if dependency.startswith('@rpath/') and (output / 'lib' / dependency.removeprefix('@rpath/')).is_file():
                continue
            if dependency.startswith('@loader_path/') and (binary.parent / dependency.removeprefix('@loader_path/')).is_file():
                continue
            raise ValueError(f'Unbundled dependency in {binary.name}: {dependency}')
        if binary in executables:
            for path in dict.fromkeys(rpaths(binary)):
                run('/usr/bin/install_name_tool', '-delete_rpath', path, str(binary))
            lib = os.path.relpath(output / 'lib', binary.parent)
            run('/usr/bin/install_name_tool', '-add_rpath', '@executable_path/' + lib, str(binary))
        elif any(path.startswith('/') and not path.startswith('/usr/lib/') for path in rpaths(binary)):
            raise ValueError(f'Unexpected absolute library search path in {binary.name}')
    # Stable, non-writable payload modes. No extended attributes or development data go into the manifest.
    for path in output.rglob('*'):
        if path.is_symlink():
            raise ValueError(f'Unexpected payload symlink: {path}')
        executable = path in executables or path == output / 'install.sh'
        path.chmod(0o755 if path.is_dir() or executable else 0o644)
    signing = ['--force', '--sign', args.sign_identity, '--options', 'runtime']
    if args.sign_identity != '-':
        signing += ['--timestamp']
    for directory in runtime_directories:
        for bundle in selected_resource_bundles(directory):
            run('/usr/bin/codesign', *signing, str(bundle))
    for binary in [p for p in binaries if p.suffix == '.dylib']:
        run('/usr/bin/codesign', *signing, str(binary))
    for binary, identifier in executables.items():
        run('/usr/bin/codesign', *signing, '--identifier', identifier, str(binary))
        run('/usr/bin/codesign', '--verify', '--strict', str(binary))
    files = []
    for path in sorted(output.rglob('*')):
        if path.is_file():
            files.append({'path': path.relative_to(output).as_posix(), 'sha256': digest(path),
                          'size': path.stat().st_size, 'mode': path.stat().st_mode & 0o777})
    manifest = {'profile': 'tractanda.bundle.v1', 'version': args.version,
                'sourceCommit': run('git', '-C', str(root), 'rev-parse', 'HEAD').strip(), 'platform': 'macos',
                'arch': 'arm64', 'files': files,
                'canonicalFormats': json.loads(run(str(output / 'bin/tractanda-setup'), '--canonical-format-support'))}
    manifest['modelProvisioningManifestPath'] = 'models/manifest.json'
    manifest['modelProvisioningManifestSHA256'] = digest(artifacts_path)
    if embedding:
        manifest['embedding'] = embedding
    if document:
        manifest['documentExtraction'] = document
    if profiles:
        manifest['documentProfiles'] = profiles
    (output / 'bundle-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    (output / 'bundle-manifest.json').chmod(0o644)
    # The shipped installer validates its own finished payload without root or installation.
    run(str(output / 'bin/tractanda-setup'), 'plan', '--bundle', str(output))
    print(json.dumps({'bundle': str(output), 'manifestSHA256': digest(output / 'bundle-manifest.json'),
                      'files': len(files), 'embeddedModel': embedding and embedding['model'],
                      'documentModel': document and document['identity']['model'],
                      'signed': args.sign_identity != '-', 'notarized': False, 'published': False}, indent=2))


if __name__ == '__main__':
    main()
