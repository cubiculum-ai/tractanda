#!/usr/bin/env python3
"""Selected runtime capture. Never patches, updates or resets a runtime checkout.

Local callers must re-exec under shared-lock before calling capture(). URL callers
use their ordinary Package.resolved and SwiftPM checkout, with no local fallback.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import stat
import tarfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = {'public': ('https://github.com/cubiculum-ai/vmlx-swift.git', 'shared'),
           'upstream': ('https://github.com/osaurus-ai/vmlx-swift.git', 'main')}
SCHEMA = 'tractanda.vmlx-source.v1'
RESERVE = 10 * 1024**3
MANIFEST_RUNTIME_DECLARATION = '// Source policy is shared by both optional helpers. Local builds are run by\n// scripts/build-vmlx-helper.py, which holds the shared lock for the whole build.\nlet runtimeDependency: Package.Dependency = {\n    switch Context.environment["TRACTANDA_VMLX_SOURCE"] ?? "local" {\n    case "local":\n        guard\n            Context.environment["TRACTANDA_VMLX_LOCK_HELD"] == "1"\n                || Context.environment["TRACTANDA_VMLX_SNAPSHOT"] == "1"\n        else {\n            fatalError("Local vmlx requires scripts/build-vmlx-helper.py under the shared lock")\n        }\n        guard let path = Context.environment["TRACTANDA_VMLX_PATH"], path.hasPrefix("/") else {\n            fatalError("Local vmlx requires an injected absolute TRACTANDA_VMLX_PATH")\n        }\n        return .package(path: path)\n    case "public":\n        return .package(url: "https://github.com/cubiculum-ai/vmlx-swift.git", branch: "shared")\n    case "upstream":\n        return .package(url: "https://github.com/osaurus-ai/vmlx-swift.git", branch: "main")\n    default:\n        fatalError("Unknown TRACTANDA_VMLX_SOURCE; choose local, public or upstream explicitly")\n    }\n}()\n'
TEMPLATE_DECLARATIONS = {'TractandaDocuments': 'import TractandaClient\n\n// Unstamped source is deliberately unusable for model execution.\n// scripts/build-vmlx-helper.py replaces this only in a disposable consumer snapshot.\nenum RuntimeBuildIdentity {\n    static let vmlxRevision = "unqualified"\n    static let mlxRevision = "unqualified"\n    static let receiptSHA256 = "unqualified"\n    static let runtimeCodeSHA256 = "unqualified"\n    static let qualified = false\n}\n\nfunc selectedDocumentIdentity(_ profile: DocumentModelProfile = .granite258M) -> DocumentConverterIdentity {\n    DocumentConverterIdentity(profile: profile, runtimeRevision: RuntimeBuildIdentity.runtimeCodeSHA256)\n}\n', 'TractandaEmbeddings': '// Unstamped source is deliberately unusable for model execution.\n// scripts/build-vmlx-helper.py replaces this only in a disposable consumer snapshot.\nenum RuntimeBuildIdentity {\n    static let vmlxRevision = "unqualified"\n    static let mlxRevision = "unqualified"\n    static let receiptSHA256 = "unqualified"\n    static let runtimeCodeSHA256 = "unqualified"\n    static let qualified = false\n}\n'}


def run(*command, cwd=None):
    return subprocess.check_output([str(x) for x in command], cwd=cwd, text=True).strip()


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':')).encode()


def shared_home(explicit=None):
    if explicit is not None:
        return Path(explicit).resolve(strict=True)
    selected = os.environ.get('TRACTANDA_VMLX_HOME')
    if selected is None:
        config = ROOT / '.swiftpm/tractanda-vmlx-source.json'
        if config.is_file():
            selected = json.loads(config.read_text())['sharedRoot']
    if not selected or not Path(selected).is_absolute():
        raise ValueError('Local runtime requires --shared-root, TRACTANDA_VMLX_HOME or ignored .swiftpm/tractanda-vmlx-source.json.')
    return Path(selected).resolve(strict=True)


def lock_command(arguments, home=None):
    home = shared_home(home)
    return [str(home / 'stack/shared-lock'), 'shared', '--what', 'Tractanda: selected runtime build',
            '--', *arguments]


def storage(path):
    path = Path(path)
    parent = path
    while not parent.exists():
        parent = parent.parent
    if shutil.disk_usage(parent).free < RESERVE:
        raise ValueError('Selected runtime build requires at least10GiB free reserve.')


def scratch(home=None):
    home = shared_home(home)
    path = Path(run(home / 'work/bin/scratch-root.sh', 'build/Tractanda'))
    storage(path)
    return path


def git_identity(checkout):
    checkout = Path(checkout).resolve(strict=True)
    if run('git', 'status', '--porcelain', '--untracked-files=all', cwd=checkout):
        raise ValueError('Selected runtime checkout is dirty; consumers never repair it.')
    revision = run('git', 'rev-parse', 'HEAD', cwd=checkout)
    if not re.fullmatch('[0-9a-f]{40}', revision):
        raise ValueError('Invalid selected runtime revision.')
    submodules = []
    status = subprocess.check_output(['git', 'submodule', 'status', '--recursive'], cwd=checkout, text=True)
    for line in status.splitlines():
        if not line.startswith(' '):
            raise ValueError('Selected recursive submodule is missing, changed or conflicted.')
        fields = line.split()
        path, expected = fields[1], fields[0]
        child = checkout / path
        if run('git', 'rev-parse', 'HEAD', cwd=child) != expected:
            raise ValueError('Selected recursive submodule differs from its recorded gitlink.')
        if run('git', 'status', '--porcelain', '--untracked-files=all', cwd=child):
            raise ValueError('Selected recursive submodule is dirty.')
        submodules.append({'path': path, 'revision': expected})
    if not any(x['path'] == 'Source/Cmlx/mlx' for x in submodules):
        raise ValueError('Selected runtime has no recorded recursive MLX source.')
    return {'revision': revision, 'tree': run('git', 'rev-parse', 'HEAD^{tree}', cwd=checkout),
            'submodules': submodules}


def code_inventory(checkout, identity):
    """Complete tracked recursive compiler input bytes; exclude only .gitmodules."""
    checkout = Path(checkout)
    files, metadata = [], []
    repositories = [{'path': '', 'revision': identity['revision']}, *identity['submodules']]
    for repository in repositories:
        prefix = repository['path']
        root = checkout / prefix
        raw = subprocess.check_output(['git', 'ls-files', '--stage', '-z'], cwd=root)
        for entry in raw.split(b'\0'):
            if not entry:
                continue
            header, encoded_path = entry.split(b'\t', 1)
            mode, blob, stage = header.decode().split()
            path = os.fsdecode(encoded_path)
            if stage != '0':
                raise ValueError('Runtime inventory contains unresolved index stages.')
            if mode == '160000':
                # Its complete contents appear through the recorded recursive list.
                full = (Path(prefix) / path).as_posix()
                if not any(row['path'] == full and row['revision'] == blob for row in identity['submodules']):
                    raise ValueError('Runtime inventory has an uncaptured recursive gitlink.')
                continue
            source = root / path
            full = (Path(prefix) / path).as_posix()
            if mode == '120000':
                if not source.is_symlink():
                    raise ValueError('Runtime source symlink mode differs.')
                target = os.readlink(source)
                if Path(target).is_absolute() or not source.resolve().is_relative_to(checkout.resolve()):
                    raise ValueError('Runtime source contains an escaping symbolic link.')
                row = {'path': full, 'mode': mode, 'symlink': target}
            elif mode in ('100644', '100755') and source.is_file() and not source.is_symlink():
                if bool(source.stat().st_mode & 0o111) != (mode == '100755'):
                    raise ValueError('Runtime source executable mode differs from Git.')
                row = {'path': full, 'mode': mode, 'sha256': digest(source), 'size': source.stat().st_size}
            else:
                raise ValueError('Runtime source file mode/type differs.')
            (metadata if path == '.gitmodules' else files).append(row)
    return {'files': sorted(files, key=lambda row: row['path']),
            'gitmodules': sorted(metadata, key=lambda row: row['path'])}


def capture(checkout, mode, lockfile=None, home=None):
    if mode not in ('local', *SOURCES):
        raise ValueError('Select local, public or upstream explicitly.')
    if mode == 'local':
        home = shared_home(home)
    checkout = Path(checkout).resolve(strict=True)
    result = {'schema': SCHEMA, 'mode': mode, **git_identity(checkout)}
    inventory = code_inventory(checkout, result)
    result['runtimeCodeSHA256'] = hashlib.sha256(canonical(inventory['files'])).hexdigest()
    result['gitmodules'] = inventory['gitmodules']
    if mode == 'local':
        if os.environ.get('TRACTANDA_VMLX_LOCK_HELD') != '1':
            raise ValueError('Local runtime capture requires the shared-lock wrapper.')
        if checkout != (home / 'vmlx-swift').resolve(strict=True):
            raise ValueError('Local runtime must be the canonical shared checkout.')
        if run('git', 'branch', '--show-current', cwd=checkout) != 'shared':
            raise ValueError('Canonical runtime is not on shared.')
        result['repository'] = 'local-shared'
        result['path'] = str(checkout)
        result['stacks'] = []
        for name in ('vmlx-swift', 'mlx'):
            path = home / 'stack' / (name + '.tsv')
            rows = [line.split('\t') for line in path.read_text().splitlines()
                    if line and not line.startswith('#')]
            result['stacks'].append({'repository': name, 'sha256': digest(path),
                                     'held': [row for row in rows if len(row) > 5 and row[5]]})
    else:
        repository, branch = SOURCES[mode]
        raw = Path(lockfile).read_bytes()
        pins = json.loads(raw)['pins']
        pins = [pin for pin in pins if pin['identity'] == 'vmlx-swift']
        if (len(pins) != 1 or pins[0]['location'] != repository
                or pins[0]['state'] != {'branch': branch, 'revision': result['revision']}):
            raise ValueError('Selected URL source differs from ordinary Package.resolved.')
        result.update(repository=repository, branch=branch,
                      packageResolvedSHA256=hashlib.sha256(raw).hexdigest())
    # Bind the behavior seam instead of adding a marker to someone else's code.
    files = ['Libraries/MLXVLM/Models/Idefics3.swift', 'Libraries/MLXLMCommon/SwitchLayers.swift']
    result['behaviorSources'] = [{'path': p, 'sha256': digest(checkout / p)} for p in files]
    text = (checkout / files[0]).read_text()
    if 'let activation = SafeGELU()' not in text:
        raise ValueError('Selected Idefics3 lacks SafeGELU; qualification needs an explicit compatibility review.')
    result['receiptSHA256'] = hashlib.sha256(canonical(result)).hexdigest()
    return result


def validate_receipt(receipt):
    value = dict(receipt)
    expected = value.pop('receiptSHA256', None)
    if (value.get('schema') != SCHEMA or value.get('mode') not in ('local', *SOURCES)
            or not re.fullmatch('[0-9a-f]{40}', value.get('revision', ''))
            or not re.fullmatch('[0-9a-f]{40}', value.get('tree', ''))
            or not re.fullmatch('[0-9a-f]{64}', value.get('runtimeCodeSHA256', ''))
            or hashlib.sha256(canonical(value)).hexdigest() != expected):
        raise ValueError('Runtime source receipt is invalid or changed.')
    modules = value.get('submodules')
    if (not isinstance(modules, list) or not modules
            or any(not isinstance(row, dict) or set(row) != {'path', 'revision'}
                   or not re.fullmatch('[0-9a-f]{40}', row['revision'])
                   or Path(row['path']).is_absolute() or '..' in Path(row['path']).parts for row in modules)
            or len({row['path'] for row in modules}) != len(modules)
            or 'Source/Cmlx/mlx' not in {row['path'] for row in modules}):
        raise ValueError('Runtime recursive source receipt is invalid.')
    behavior = value.get('behaviorSources')
    expected_paths = {'Libraries/MLXVLM/Models/Idefics3.swift', 'Libraries/MLXLMCommon/SwitchLayers.swift'}
    if (not isinstance(behavior, list) or len(behavior) != len(expected_paths)
            or any(not isinstance(row, dict) or set(row) != {'path', 'sha256'}
                   or not re.fullmatch('[0-9a-f]{64}', row['sha256']) for row in behavior)
            or {row['path'] for row in behavior} != expected_paths):
        raise ValueError('Runtime behavior source commitments are invalid.')
    if value['mode'] == 'local':
        if value.get('repository') != 'local-shared' or not Path(value.get('path', '')).is_absolute():
            raise ValueError('Local runtime source binding is invalid.')
    else:
        repository, branch = SOURCES[value['mode']]
        if (value.get('repository') != repository or value.get('branch') != branch
                or not re.fullmatch('[0-9a-f]{64}', value.get('packageResolvedSHA256', ''))):
            raise ValueError('URL runtime source binding is invalid.')
    return receipt


def execution_identity(receipt):
    """Stable compiler identity; excludes storage location and source selection mode."""
    validate_receipt(receipt)
    return {'runtimeCodeSHA256': receipt['runtimeCodeSHA256'],
            'behaviorSources': sorted(receipt['behaviorSources'], key=lambda row: row['path'])}


def execution_sha256(receipt):
    return hashlib.sha256(canonical(execution_identity(receipt))).hexdigest()


def configure_document_features(environment, role, checkout):
    """Compile the V2 adapter when the captured dependency provides both APIs.
    Exact runtime identity and behavior qualification are checked separately.
    """
    environment.pop('TRACTANDA_DOCLING_V2', None)
    if role == 'documents':
        models = Path(checkout) / 'Libraries/MLXVLM/Models'
        if all((models / name).is_file() for name in ('GraniteDocling.swift', 'GraniteDoclingProcessor.swift')):
            environment['TRACTANDA_DOCLING_V2'] = '1'


def expected_stamp(package, receipt):
    validate_receipt(receipt)
    package = Path(package)
    mlx = next(x['revision'] for x in receipt['submodules'] if x['path'] == 'Source/Cmlx/mlx')
    value = ('// Generated in the disposable build snapshot from exact selected source.\n'
             'enum RuntimeBuildIdentity {\n'
             f'    static let vmlxRevision = "{receipt["revision"]}"\n'
             f'    static let mlxRevision = "{mlx}"\n'
             f'    static let receiptSHA256 = "{receipt["receiptSHA256"]}"\n'
             f'    static let runtimeCodeSHA256 = "{receipt["runtimeCodeSHA256"]}"\n'
             '    static let qualified = false // Behavior qualification is a separate gate.\n}\n')
    if package.name == 'TractandaDocuments':
        value = ('import TractandaClient\n\n' + value + '\n'
                 'func selectedDocumentIdentity(_ profile: DocumentModelProfile = .granite258M) -> DocumentConverterIdentity {\n'
                 '    DocumentConverterIdentity(profile: profile, runtimeRevision: RuntimeBuildIdentity.runtimeCodeSHA256)\n}\n')
    return value


def stamp(package, receipt):
    """Only call on the disposable consumer snapshot, never on canonical runtime."""
    package = Path(package)
    target = 'TractandaDocumentConverter' if package.name == 'TractandaDocuments' else 'TractandaEmbeddingsHost'
    (package / 'Sources' / target / 'RuntimeBuildIdentity.swift').write_text(expected_stamp(package, receipt))


def stamp_bytes(package, receipt):
    return expected_stamp(package, receipt).encode()


def template_bytes(package):
    return TEMPLATE_DECLARATIONS[Path(package).name].encode()



def consumer_manifest(text):
    """Remove only the reviewed selector block before scanning local dependencies."""
    block = MANIFEST_RUNTIME_DECLARATION
    if text.count(block) != 1 or text.count('runtimeDependency,') != 1:
        raise ValueError('Runtime dependency selector differs from its reviewed declaration.')
    return text.replace(block, '')


def prepare_local_lock(package):
    """Drop only the unused URL runtime pin from a disposable local consumer copy."""
    path = Path(package) / 'Package.resolved'
    if not path.exists():
        return
    value = json.loads(path.read_text())
    value.pop('originHash', None)
    value['pins'] = [pin for pin in value['pins'] if pin['identity'] != 'vmlx-swift']
    write(path, value)


def verify_dependency_graph(graph, checkout):
    found = []
    def visit(node):
        if node.get('identity') == 'vmlx-swift':
            found.append(node)
        for dependency in node.get('dependencies', []):
            visit(dependency)
    visit(graph)
    expected = Path(checkout).resolve(strict=True)
    if len(found) != 1 or Path(found[0]['path']).resolve(strict=True) != expected:
        raise ValueError('Actual SwiftPM runtime path differs from the selected captured source.')
    return {'runtimePath': str(expected), 'graphSHA256': hashlib.sha256(canonical(graph)).hexdigest()}


def write(path, value):
    Path(path).write_text(json.dumps(value, indent=2, sort_keys=True) + '\n')


def snapshot_files(root):
    """Exact archive bytes/modes, including symlink targets, without following links."""
    root = Path(root).resolve(strict=True)
    result = []
    for directory, folders, files in os.walk(root, followlinks=False):
        for name in sorted(folders + files):
            path = Path(directory) / name
            info = path.lstat()
            relative = path.relative_to(root).as_posix()
            if stat.S_ISDIR(info.st_mode):
                continue
            if stat.S_ISLNK(info.st_mode):
                target = os.readlink(path)
                if Path(target).is_absolute() or not path.resolve().is_relative_to(root):
                    raise ValueError('Runtime snapshot has an escaping symbolic link.')
                result.append({'path': relative, 'symlink': target})
            elif stat.S_ISREG(info.st_mode):
                result.append({'path': relative, 'sha256': digest(path), 'size': info.st_size,
                               'mode': stat.S_IMODE(info.st_mode)})
            else:
                raise ValueError('Runtime snapshot contains unsupported filesystem objects.')
    return sorted(result, key=lambda row: row['path'])


def export_snapshot(output, home=None):
    """Archive recorded recursive commits while caller holds the shared lock."""
    output = Path(output)
    if output.exists() or output.is_symlink():
        raise ValueError('Use a new disposable runtime snapshot path.')
    storage(output)
    home = shared_home(home)
    checkout = home / 'vmlx-swift'
    receipt = capture(checkout, 'local', home=home)
    output.mkdir(parents=True, mode=0o700)
    runtime = output / 'vmlx-swift'
    runtime.mkdir()
    repositories = [{'path': '', 'revision': receipt['revision']}, *receipt['submodules']]
    for repository in repositories:
        source = checkout / repository['path']
        destination = runtime / repository['path']
        destination.mkdir(parents=True, exist_ok=True)
        archive = output / 'source.tar'
        with archive.open('wb') as stream:
            subprocess.run(['git', '-C', str(source), 'archive', repository['revision']], stdout=stream, check=True)
        with tarfile.open(archive) as stream:
            stream.extractall(destination, filter='data')
        archive.unlink()
        storage(output)
    if capture(checkout, 'local', home=home) != receipt:
        raise ValueError('Selected source changed during recursive archive capture.')
    value = {'schema': 'tractanda.vmlx-snapshot.v1', 'runtimeSource': receipt,
             'files': snapshot_files(runtime), 'codeInventory': code_inventory(checkout, receipt)}
    value['filesSHA256'] = hashlib.sha256(canonical(value['files'])).hexdigest()
    write(output / 'snapshot.json', value)
    return value


def load_snapshot(root):
    root = Path(root).resolve(strict=True)
    value = json.loads((root / 'snapshot.json').read_text())
    if (set(value) != {'schema', 'runtimeSource', 'files', 'filesSHA256', 'codeInventory'}
            or value['schema'] != 'tractanda.vmlx-snapshot.v1'
            or hashlib.sha256(canonical(value['files'])).hexdigest() != value['filesSHA256']
            or snapshot_files(root / 'vmlx-swift') != value['files']):
        raise ValueError('Recorded recursive runtime snapshot changed or is incomplete.')
    validate_receipt(value['runtimeSource'])
    if hashlib.sha256(canonical(value['codeInventory']['files'])).hexdigest() != value['runtimeSource']['runtimeCodeSHA256']:
        raise ValueError('Recursive runtime code inventory differs from its source receipt.')
    archived = {row['path']: row for row in value['files']}
    inventory = value['codeInventory']
    if {row['path'] for row in inventory['files'] + inventory['gitmodules']} != set(archived):
        raise ValueError('Runtime code inventory does not cover the complete archived source.')
    for row in inventory['files'] + inventory['gitmodules']:
        actual = archived[row['path']]
        if row['mode'] == '120000':
            matches = actual.get('symlink') == row.get('symlink')
        else:
            matches = (actual.get('sha256') == row.get('sha256') and actual.get('size') == row.get('size')
                       and bool(actual.get('mode', 0) & 0o111) == (row['mode'] == '100755'))
        if not matches:
            raise ValueError('Archived runtime source differs from its exact code inventory.')
    if value['runtimeSource']['mode'] != 'local':
        raise ValueError('Recursive snapshot must originate from the locked shared checkout.')
    return value
