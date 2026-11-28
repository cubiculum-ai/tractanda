#!/usr/bin/env python3
"""Build and verify a signed, bounded APT repository from admitted release packages.

The signing key stays in the caller's private GNUPGHOME or existing GPG agent.
Only the exported public key, signed metadata and package bytes enter the site.
"""
import argparse
import bz2
from contextlib import nullcontext
from datetime import datetime, timedelta, timezone
import email.utils
import gzip
import hashlib
import json
import lzma
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import tarfile

ARCHES = ('amd64', 'arm64')
SIGNED_METADATA = ('Release', 'InRelease', 'Release.gpg')
SITE_LIMIT = 950 * 1024**2  # Includes manual, signatures and metadata below Pages' 1 GB cap.
CONTROL_METADATA_LIMIT = 4 * 1024**2
CONTROL_INSPECTOR_LIMIT = 128 * 1024**2
CONTROL_XZ_MEMORY_LIMIT = 128 * 1024**2
CONTROL_STREAM_LIMIT = CONTROL_METADATA_LIMIT + CONTROL_INSPECTOR_LIMIT + 1024**2


def run(args, **kwargs):
    return subprocess.check_output(list(map(str, args)), **kwargs)


def sha(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def require(value, message):
    if not value:
        raise ValueError(message)


def paragraphs(raw):
    result = []
    for block in raw.strip().split('\n\n'):
        row = {}
        for line in block.splitlines():
            if line.startswith((' ', '\t')):
                require(bool(row), 'Malformed continuation')
                row[next(reversed(row))] += '\n' + line
            else:
                key, value = line.split(':', 1)
                require(key not in row, 'Duplicate control field')
                row[key] = value.strip()
        result.append(row)
    return result


def safe_relative(name):
    path = Path(name)
    require(not path.is_absolute() and '..' not in path.parts and '\\' not in name
            and bool(re.fullmatch(r'[A-Za-z0-9._~+/-]+', name)), 'Unsafe repository path')
    return path


class _ControlInput:
    def __init__(self, stream, limit, *, exact=False):
        self.stream = stream
        self.remaining = limit
        self.exact = exact

    def read(self, size=-1):
        if size == 0:
            return b""
        if self.remaining == 0:
            if not self.exact:
                require(not self.stream.read(1), "Expanded Debian control archive exceeds its bound")
            return b""
        amount = self.remaining if size < 0 else min(self.remaining, size)
        data = self.stream.read(amount)
        require(not self.exact or len(data) == amount, "Truncated Debian control archive")
        self.remaining -= len(data)
        return data


class _XZControlInput:
    def __init__(self, frame):
        self.frame = frame
        self.decoder = lzma.LZMADecompressor(format=lzma.FORMAT_XZ, memlimit=CONTROL_XZ_MEMORY_LIMIT)

    def read(self, size):
        chunks = []
        while size > 0 and not self.decoder.eof:
            if self.decoder.needs_input:
                compressed = self.frame.read(64 * 1024)
                require(bool(compressed), "Truncated Debian XZ control archive")
            else:
                compressed = b""
            chunk = self.decoder.decompress(compressed, max_length=size)
            chunks.append(chunk)
            size -= len(chunk)
        if self.decoder.eof:
            require(not self.decoder.unused_data and self.frame.remaining == 0,
                    "Unexpected bytes after Debian XZ control archive")
        return b"".join(chunks)


def _control_text(stream, archive_name, size):
    require(0 < size <= CONTROL_STREAM_LIMIT, "Unbounded Debian control archive")
    frame = _ControlInput(stream, size, exact=True)
    readers = {
        "control.tar": lambda: nullcontext(frame),
        "control.tar.xz": lambda: nullcontext(_XZControlInput(frame)),
        "control.tar.gz": lambda: gzip.GzipFile(fileobj=frame),
        "control.tar.bz2": lambda: bz2.BZ2File(frame),
    }
    require(archive_name in readers, "Unsupported Debian control archive")
    control = None
    inspector = False
    metadata_size = 0
    seen = set()
    with readers[archive_name]() as decoded:
        bounded = _ControlInput(decoded, CONTROL_STREAM_LIMIT)
        with tarfile.open(fileobj=bounded, mode="r|") as archive:
            for count, member in enumerate(archive, 1):
                require(count <= 64, "Too many Debian control archive entries")
                name = member.name.removeprefix("./")
                if member.isdir() and member.name in (".", "./"):
                    require(member.size == 0, "Invalid Debian control directory")
                    continue
                require(safe_relative(name).as_posix() == name and name not in seen,
                        "Duplicate or noncanonical Debian control path")
                seen.add(name)
                if member.isdir():
                    require(member.size == 0, "Invalid Debian control directory")
                    continue
                require(member.isfile() and member.size >= 0, "Invalid Debian control archive member")
                if name == "layout17-inspector.tar":
                    require(not inspector and 0 < member.size <= CONTROL_INSPECTOR_LIMIT,
                            "Invalid Debian layout inspector member")
                    inspector = True
                    continue
                metadata_size += member.size
                require(metadata_size <= CONTROL_METADATA_LIMIT, "Unbounded ordinary Debian control metadata")
                if name == "control":
                    require(control is None and 0 < member.size < 1024**2, "Invalid Debian control member")
                    control = archive.extractfile(member).read().decode()
        while bounded.read(64 * 1024):
            pass
    require(control is not None, "Missing Debian control member")
    require(inspector or size <= CONTROL_METADATA_LIMIT, "Unbounded Debian control archive")
    return control, inspector


def package(path):
    path = Path(path).resolve(strict=True)
    require(path.is_file() and not path.is_symlink(), 'Regular Debian package required')
    # Debian's ar envelope and xz/gzip control archives are portable on macOS too.
    # Do not decompress the potentially large data archive just to read metadata.
    control = None
    with path.open('rb') as stream:
        require(stream.read(8) == b'!<arch>\n', 'Invalid Debian ar envelope')
        while header := stream.read(60):
            require(len(header) == 60 and header[58:] == b'`\n', 'Invalid ar member')
            name, size = header[:16].decode().strip().rstrip('/'), int(header[48:58])
            require(0 <= size < 2**31, 'Unbounded ar member')
            if name.startswith('control.tar'):
                require(size <= os.fstat(stream.fileno()).st_size - stream.tell(), 'Truncated Debian control archive')
                control, inspector = _control_text(stream, name, size)
                break
            stream.seek(size + size % 2, 1)
    require(control is not None, 'Missing Debian control archive')
    fields = paragraphs(control)[0]
    require(fields.get('Package') == 'tractanda' and fields.get('Architecture') in ARCHES,
            'Only Tractanda amd64/arm64 packages are admitted')
    require(re.fullmatch(r'[0-9][A-Za-z0-9.+~:-]*', fields.get('Version', '')), 'Invalid Debian version')
    require(not inspector or re.fullmatch(r"0\.1\.0~poc\.17(?:\.1)?-[1-9][0-9A-Za-z.+]*", fields["Version"]),
            "The large layout inspector belongs only to the poc.17 bridge family")
    name = f"tractanda_{fields['Version'].replace(':', '%3a')}_{fields['Architecture']}.deb"
    require('%' not in name, 'Epoch versions require an explicit repository naming policy')
    return path, fields, 'pool/main/t/tractanda/' + name


def validity_fields(valid_until_days):
    stamp = datetime.now(timezone.utc)
    fields = f'Date: {email.utils.format_datetime(stamp, usegmt=True)}\n'
    if valid_until_days is not None:
        require(type(valid_until_days) is int and 0 < valid_until_days <= (datetime.max.replace(tzinfo=timezone.utc) - stamp).days,
                'Validity period must be a positive, representable number of days')
        expires = stamp + timedelta(days=valid_until_days)
        fields += f'Valid-Until: {email.utils.format_datetime(expires, usegmt=True)}\n'
    return fields


def sign_metadata(dist, release, fingerprint, gpg):
    (dist / 'Release').write_text(release)
    for mode, destination in (('--clearsign', 'InRelease'), ('--detach-sign', 'Release.gpg')):
        run([gpg, '--batch', '--yes', '--local-user', fingerprint, '--digest-algo', 'SHA256',
             '--output', dist / destination, mode, dist / 'Release'])


def build(output, packages, fingerprint, gpg='gpg', previous=(), limit=SITE_LIMIT, *, valid_until_days=None):
    require(re.fullmatch(r'[A-Fa-f0-9]{40,64}', fingerprint), 'Full signing-key fingerprint required')
    dates = validity_fields(valid_until_days)
    output = Path(output)
    require(not output.exists(), 'Build into a new directory; publish as one complete site')
    current = [package(p) for p in packages]
    require(len(current) == 2 and {r[1]['Architecture'] for r in current} == set(ARCHES)
            and len({r[1]['Version'] for r in current}) == 1, 'One current version, both architectures required')
    rows = current
    retained = False
    if previous:
        old = [package(p) for p in previous]
        require(len(old) == 2 and {r[1]['Architecture'] for r in old} == set(ARCHES)
                and len({r[1]['Version'] for r in old}) == 1
                and old[0][1]['Version'] != current[0][1]['Version'], 'One previous version, both architectures required')
        if sum(r[0].stat().st_size for r in current + old) + 8 * 1024**2 < limit:
            rows += old
            retained = True
    require(sum(r[0].stat().st_size for r in rows) + 8 * 1024**2 < limit, 'Current packages exceed bounded site capacity')
    output.mkdir(parents=True)
    key = run([gpg, '--batch', '--armor', '--export', fingerprint])
    require(b'BEGIN PGP PUBLIC KEY BLOCK' in key, 'Signing public key unavailable')
    (output / 'tractanda-archive-keyring.asc').write_bytes(key)
    for source, fields, name in rows:
        target = output / safe_relative(name)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        require(sha(target) == sha(source), 'Package changed during copy')
    dist = output / 'dists/preview'
    metadata = []
    for arch in ARCHES:
        directory = dist / f'main/binary-{arch}'
        directory.mkdir(parents=True)
        blocks = []
        for source, fields, name in rows:
            if fields['Architecture'] != arch:
                continue
            fields = {k: v for k, v in fields.items() if k not in ('Filename', 'Size', 'SHA256', 'MD5sum', 'SHA1')}
            fields.update(Filename=name, Size=str(source.stat().st_size), SHA256=sha(source))
            blocks.append(''.join(f'{k}: {v}\n' for k, v in fields.items()))
        raw = ('\n'.join(blocks) + '\n').encode()
        (directory / 'Packages').write_bytes(raw)
        (directory / 'Packages.xz').write_bytes(lzma.compress(raw))
        for path in (directory / 'Packages', directory / 'Packages.xz'):
            hashed = directory / 'by-hash/SHA256' / sha(path)
            hashed.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, hashed)
            metadata.append(path)
    release = ('Origin: Tractanda\nLabel: Tractanda preview\nSuite: preview\nCodename: preview\n'
               'Architectures: amd64 arm64\nComponents: main\nAcquire-By-Hash: yes\n'
               'Description: Signed Tractanda preview packages\n' + dates + 'SHA256:\n')
    release += ''.join(f' {sha(p)} {p.stat().st_size:16d} {p.relative_to(dist).as_posix()}\n' for p in metadata)
    sign_metadata(dist, release, fingerprint, gpg)
    receipt = verify(output, output / 'tractanda-archive-keyring.asc', fingerprint, gpg=gpg)
    receipt.update(retainedPrevious=retained, bytes=sum(p.stat().st_size for p in output.rglob('*') if p.is_file()))
    require(receipt['bytes'] < limit, 'Complete site exceeds capacity')
    (output / 'repository.json').write_text(json.dumps(receipt, indent=2) + '\n')
    return receipt


def require_current_signature(status, fingerprint):
    records = [line.split() for line in status.splitlines() if line.startswith('[GNUPG:] ')]
    fingerprint = fingerprint.upper()
    require(any(row[1:3] == ['VALIDSIG', fingerprint] for row in records)
            and any(len(row) > 2 and row[1] == 'GOODSIG' and row[2] in (fingerprint[-16:], fingerprint)
                    for row in records)
            and not any(len(row) > 1 and row[1] in {'EXPKEYSIG', 'EXPSIG', 'REVKEYSIG', 'BADSIG', 'ERRSIG'}
                        for row in records),
            'Release signature requires a current, valid signature from the trusted key')


def verify_signature(dist, public_key, fingerprint, gpg):
    require(re.fullmatch(r'[A-Fa-f0-9]{40,64}', fingerprint), 'Full trusted fingerprint required')
    with tempfile.TemporaryDirectory(prefix='trac-apt-v-', dir='/tmp') as temporary:
        os.chmod(temporary, 0o700)
        base = [gpg, '--batch', '--homedir', temporary]
        run([*base, '--import', public_key], stderr=subprocess.PIPE)
        keys = run([*base, '--with-colons', '--fingerprint']).decode()
        require(f':{fingerprint.upper()}:' in keys, 'Trusted public-key fingerprint differs')
        status = run([*base, '--status-fd', '1', '--verify', dist / 'Release.gpg',
                      dist / 'Release'], stderr=subprocess.PIPE).decode()
        require_current_signature(status, fingerprint)
        status = run([*base, '--status-fd', '1', '--verify', dist / 'InRelease'], stderr=subprocess.PIPE).decode()
        require_current_signature(status, fingerprint)
        clear = run([*base, '--decrypt', dist / 'InRelease'], stderr=subprocess.PIPE)
        require(clear == (dist / 'Release').read_bytes(), 'Inline/detached Release content differs')
    return paragraphs(clear.decode())[0]


def verify(root, public_key, fingerprint, gpg='gpg', *, for_retention=False, refreshed_metadata=None):
    root = Path(root)
    dist = root / 'dists/preview'
    release = verify_signature(dist, public_key, fingerprint, gpg)
    if refreshed_metadata is not None:
        refreshed = verify_signature(Path(refreshed_metadata), public_key, fingerprint, gpg)
        require({k: v for k, v in release.items() if k not in ('Date', 'Valid-Until')}
                == {k: v for k, v in refreshed.items() if k not in ('Date', 'Valid-Until')},
                'Refreshed metadata may only change Date and Valid-Until')
        require(email.utils.parsedate_to_datetime(refreshed['Date']) > email.utils.parsedate_to_datetime(release['Date']),
                'Refreshed metadata requires a newer Date')
        release = refreshed
    require(release.get('Architectures') == 'amd64 arm64' and release.get('Acquire-By-Hash') == 'yes', 'Release architecture/by-hash contract differs')
    if 'Valid-Until' in release:
        expires = email.utils.parsedate_to_datetime(release['Valid-Until'])
        require(expires.tzinfo is not None, 'Repository expiration requires a time zone')
        require(for_retention or expires > datetime.now(timezone.utc), 'Expired repository metadata')
    signed_paths = set()
    for line in release['SHA256'].splitlines():
        if not line.strip(): continue
        digest, size, relative = line.split()
        require(relative not in signed_paths, 'Duplicate signed index')
        signed_paths.add(relative)
        path = dist / safe_relative(relative)
        require(path.stat().st_size == int(size) and sha(path) == digest, 'Signed index size/hash differs')
        require(sha(path.parent / 'by-hash/SHA256' / digest) == digest, 'Missing/inconsistent by-hash index')
    require(signed_paths == {f'main/binary-{a}/Packages{s}' for a in ARCHES for s in ('', '.xz')},
            'Signed Release must bind every published architecture index')
    found = []
    for arch in ARCHES:
        directory = dist / f'main/binary-{arch}'
        raw = (directory / 'Packages').read_bytes()
        require(lzma.decompress((directory / 'Packages.xz').read_bytes()) == raw, 'Compressed index differs')
        for row in paragraphs(raw.decode()):
            require(row['Package'] == 'tractanda' and row['Architecture'] == arch, 'Package architecture differs')
            path = root / safe_relative(row['Filename'])
            require(row['Filename'].startswith('pool/main/t/tractanda/'), 'Package outside repository pool')
            require(path.stat().st_size == int(row['Size']) and sha(path) == row['SHA256'], 'Package size/hash differs')
            found.append({k: row[k] for k in ('Architecture', 'Version', 'Filename', 'SHA256')})
    require({r['Architecture'] for r in found} == set(ARCHES) and len(found) <= 4, 'Bounded multiarch inventory required')
    require(len({(r['Architecture'], r['Version']) for r in found}) == len(found), 'Duplicate indexed package version')
    return {'profile': 'tractanda.apt-repository.v1', 'fingerprint': fingerprint.upper(), 'packages': found}


def refresh_metadata(root, output, public_key, fingerprint, gpg, valid_until_days=None):
    require(not output.exists(), 'Write refreshed metadata into a new directory')
    dates = validity_fields(valid_until_days)
    verify(root, public_key, fingerprint, gpg, for_retention=True)
    previous = (root / 'dists/preview/Release').read_text().splitlines(keepends=True)
    require(email.utils.parsedate_to_datetime(paragraphs(dates)[0]['Date'])
            > email.utils.parsedate_to_datetime(paragraphs(''.join(previous))[0]['Date']),
            'Refreshed metadata requires a newer Date')
    release = ''.join(dates if line.startswith('Date:') else line
                      for line in previous if not line.startswith('Valid-Until:'))
    output.mkdir(parents=True)
    sign_metadata(output, release, fingerprint, gpg)
    return verify(root, public_key, fingerprint, gpg, refreshed_metadata=output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('build', 'verify', 'refresh-metadata'))
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--output', type=Path, help='New directory for the three refreshed metadata files')
    parser.add_argument('--fingerprint', required=True)
    parser.add_argument('--gpg', default='gpg')
    parser.add_argument('--package', action='append', default=[])
    parser.add_argument('--previous-package', action='append', default=[])
    parser.add_argument('--public-key', type=Path)
    parser.add_argument('--valid-until-days', type=int, help='Optional lifetime for newly signed metadata')
    parser.add_argument('--for-retention', action='store_true', help='Verify an old snapshot solely to retain its package bytes')
    args = parser.parse_args()
    if args.for_retention and args.action != 'verify':
        parser.error('--for-retention is for verification')
    if (args.output is not None) != (args.action == 'refresh-metadata'):
        parser.error('--output is required for refreshing metadata and only applies to that action')
    key = args.public_key or args.root / 'tractanda-archive-keyring.asc'
    if args.action == 'build':
        result = build(args.root, args.package, args.fingerprint, args.gpg, args.previous_package,
                       valid_until_days=args.valid_until_days)
    elif args.action == 'refresh-metadata':
        result = refresh_metadata(args.root, args.output, key, args.fingerprint, args.gpg, args.valid_until_days)
    else:
        if args.valid_until_days is not None:
            parser.error('--valid-until-days is for signing metadata')
        result = verify(args.root, key, args.fingerprint,
                        args.gpg, for_retention=args.for_retention)
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
