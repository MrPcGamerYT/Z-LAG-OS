#!/usr/bin/env python3
"""Place the pinned third-party effect binaries inside the playbook before packaging.

The URLs and SHA-256 values are read from zlag_theme.ps1, so there is one pin.
"""
import hashlib
import io
from pathlib import Path
import re
import sys
import time
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[2]
EXECUTABLES = ROOT / 'src' / 'Executables'
REQUIRED = {'ExplorerBlurMica': 'ExplorerBlurMica.dll', 'TranslucentTB': 'TranslucentTB.exe',
            'TaskbarX': 'TaskbarX.exe'}


def download(url):
    for attempt in range(4):
        try:
            with urllib.request.urlopen(url, timeout=60) as response:
                return response.read()
        except OSError:
            if attempt == 3:
                raise
            time.sleep(2 ** attempt)


def main():
    script = (EXECUTABLES / 'zlag_theme.ps1').read_text(encoding='utf-8-sig')
    pins = re.findall(r"Install-ZLagEffect '(\w+)' '(https://[^']+)' '([0-9a-f]{64})'", script)
    if sorted(name for name, _, _ in pins) != sorted(REQUIRED):
        sys.exit('::error::zlag_theme.ps1 must pin exactly: ' + ', '.join(REQUIRED))
    for name, url, expected in pins:
        data = download(url)
        if hashlib.sha256(data).hexdigest() != expected:
            sys.exit(f'::error::SHA-256 mismatch for {name}')
        target = EXECUTABLES / 'Z_LAG_Effects' / name
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            archive.extractall(target)
        found = list(target.rglob(REQUIRED[name]))
        if not found:
            sys.exit(f'::error::{REQUIRED[name]} is missing from the {name} archive')
        runtimes = sorted({dll for path in target.rglob('*') if path.suffix.lower() in ('.dll', '.exe')
                           for dll in ('VCRUNTIME140', 'MSVCP140')
                           if dll.encode() in path.read_bytes().upper()})
        print(f'::notice::{name} files: ' + ', '.join(sorted(p.name for p in target.rglob('*') if p.suffix.lower() in ('.dll', '.exe'))))
        print(f'::notice::{name}: verified, {found[0].relative_to(EXECUTABLES)}; '
              f'VC++ runtime references: {", ".join(runtimes) or "none"}')


if __name__ == '__main__':
    main()
