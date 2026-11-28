#!/usr/bin/env python3
"""Create an immutable recursive shared-runtime archive for a Linux compiler."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

spec = importlib.util.spec_from_file_location('snapshot_vmlx_source', Path(__file__).with_name('vmlx-source.py'))
V = importlib.util.module_from_spec(spec)
spec.loader.exec_module(V)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--shared-root', type=Path)
    args = parser.parse_args()
    home = V.shared_home(args.shared_root)
    if os.environ.get('TRACTANDA_VMLX_LOCK_HELD') != '1':
        return subprocess.call(V.lock_command([sys.executable, __file__, *sys.argv[1:]], home),
                               env=dict(os.environ, TRACTANDA_VMLX_LOCK_HELD='1'))
    output = args.output
    if output is None:
        parent = Path(tempfile.mkdtemp(prefix='recursive-', dir=V.scratch(home)))
        output = parent / 'snapshot'
    result = V.export_snapshot(output, home)
    print(json.dumps({'snapshot': str(output), 'runtimeSource': result['runtimeSource'],
                      'filesSHA256': result['filesSHA256']}))
    return 0


if __name__ == '__main__':
    sys.exit(main())
