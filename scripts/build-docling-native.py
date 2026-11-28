#!/usr/bin/env python3
"""Compatibility entry point for the shared-source native Docling build driver.

The build result is unadmitted until behavior qualification. No private runtime
patch is applied, and the selected source never silently falls back upstream.
"""
import subprocess
import sys
from pathlib import Path

if __name__ == '__main__':
    driver = Path(__file__).with_name('build-vmlx-helper.py')
    sys.exit(subprocess.call([sys.executable, str(driver), '--component', 'documents', *sys.argv[1:]]))
