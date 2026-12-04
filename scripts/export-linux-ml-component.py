#!/usr/bin/env python3
"""Project verified native component artifacts into the existing D4 contract.

This is an offline export recipe, not the compiler recipe that built its inputs.
It never admits a manifest, rewrites a library, executes a helper or copies models.
The fixed D4 registry must already approve the exact normalized wrapper bytes.
"""
import argparse
import importlib.util
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def producer(root):
    spec = importlib.util.spec_from_file_location('supplier_producer', root / 'scripts/produce-linux-payload.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def projection(P, value, source, role, arch, expected):
    """Validate the entire immutable input tree against its approved manifest."""
    B = P.B
    if not isinstance(value, dict) or P.sha(B.canonical(value)) != expected or (
            value.get('component'), value.get('arch')) != (role, arch):
        raise ValueError('Supplier wrapper differs from its fixed reviewed registry commitment.')
    if value.get('runtimeSource') is None:
        raise ValueError('Historical Debian component needs its original byte-bound exporter and source checkout. '
                         'New admission requires a selected runtime compiler receipt.')
    declared = [P.selected_component_file_entry(row) for row in value['files']]
    if declared != sorted(declared, key=lambda row: row['path']) or len({r['path'] for r in declared}) != len(declared):
        raise ValueError('Supplier inventory must be sorted and unique.')
    actual = P.rows(source, maximum=8 * 1024**3)
    if actual != declared:
        raise ValueError('Supplier artifact tree differs from its entire reviewed file inventory.')
    return actual


def export(P, manifest, source, output, role, arch, expected, maximum, *, build_os):
    value = P.B.read_json(manifest, 16 * 1024**2)
    before = projection(P, value, source, role, arch, expected)
    if output.exists() or output.is_symlink() or not output.parent.is_dir() or output.parent.is_symlink():
        raise ValueError('Exporter requires a fresh output under a real existing parent.')
    if source.resolve() == output.resolve() or output.resolve().is_relative_to(source.resolve()):
        raise ValueError('Supplier output must be separate from immutable input.')
    estimate = sum(row['size'] for row in before) + len(before) * 8192 + 1024**2
    P.B.capacity(output.parent, estimate, maximum)
    output.mkdir(mode=0o755)
    # An interrupted export remains a partial tree, never a success manifest.
    for row in before:
        P.B.owned_storage(output, maximum, row['size'] + 8192)
        P.B.copy_verified(source / row['path'], output / row['path'], row, maximum)
    if P.rows(source, maximum=8 * 1024**3) != before:
        raise ValueError('Supplier source changed during export.')
    # Reuse D4's complete wrapper/recipe/toolchain/runtime/notices validation;
    # successful export grants no production admission on its own.
    result = P.component(manifest, output, role, arch, expected, build_os=build_os)
    P.B.owned_storage(output, maximum)
    return result


def main():
    P = producer(ROOT)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--arch', required=True, choices=('amd64', 'arm64'))
    parser.add_argument('--component', required=True, choices=('documents', 'embeddings'))
    parser.add_argument('--build-os', choices=P.B.GLIBC_LIMITS, default=P.B.PRIMARY_BUILD_OS,
                        help='Reviewed build baseline (default: %(default)s).')
    parser.add_argument('--manifest', required=True, type=Path)
    parser.add_argument('--component-root', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    approved = P.require_admitted(args.arch, args.build_os)[args.component]
    export(P, args.manifest, args.component_root, args.output, args.component, args.arch, approved,
           8 * 1024**3, build_os=args.build_os)


if __name__ == '__main__':
    main()
