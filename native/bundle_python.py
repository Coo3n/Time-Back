#!/usr/bin/env python3
"""Build-time only: unpack a pinned standalone CPython and audit its native links."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile

MACHO = {b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xfe\xed\xfa\xce', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'}

def audit(root, sign=False, sign_identity='-'):
    binaries = []
    for file in root.rglob('*'):
        if not file.is_file() or file.is_symlink():
            continue
        with file.open('rb') as stream:
            if stream.read(4) not in MACHO:
                continue
        binaries.append(file)
        links = subprocess.check_output(['/usr/bin/otool', '-L', str(file)], text=True)
        ids = subprocess.check_output(['/usr/bin/otool', '-D', str(file)], text=True).splitlines()[1:]
        for line in links.splitlines()[1:]:
            link = line.strip().split(' (')[0]
            if link in ids:  # LC_ID_DYLIB names this file; it is not a load dependency.
                continue
            if not link.startswith(('/usr/lib/', '/System/Library/', '@loader_path/', '@executable_path/', '@rpath/')):
                raise RuntimeError(f'External dependency: {file}: {link}')
        commands = subprocess.check_output(['/usr/bin/otool', '-l', str(file)], text=True)
        lines = commands.splitlines()
        for i, line in enumerate(lines):
            if line.strip() == 'cmd LC_RPATH':
                rpath = lines[i + 2].strip().split(' (')[0].removeprefix('path ')
                if not rpath.startswith(('@loader_path', '@executable_path', '/usr/lib/', '/System/Library/')):
                    raise RuntimeError(f'Non-relocatable rpath: {file}: {rpath}')
        if sign:
            subprocess.run(['/usr/bin/codesign', '--force', '--sign', sign_identity, str(file)], check=True, stdout=subprocess.DEVNULL)
    if not binaries:
        raise RuntimeError('No Mach-O runtime found')
    print(f'Audited {len(binaries)} Mach-O files: system/relative dependencies only')

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--archive', type=Path, required=True)
    parser.add_argument('--arch', choices=['arm64', 'x86_64'], required=True)
    parser.add_argument('--resources', type=Path, required=True)
    parser.add_argument('--sign-identity', default='-')
    args = parser.parse_args()
    lock = json.loads(Path(__file__).with_name('python-runtime.json').read_text())[args.arch]
    actual = hashlib.sha256(args.archive.read_bytes()).hexdigest()
    if actual != lock['sha256']:
        raise RuntimeError('Python archive checksum does not match pinned release')
    destination = args.resources / 'python'
    if destination.exists():
        raise RuntimeError('Python destination already exists')
    args.resources.mkdir(parents=True, exist_ok=True)
    # macOS ships an older build-time Python; bsdtar supports this pinned archive
    # without depending on the newer tarfile.extractall(filter=...) API.
    with tarfile.open(args.archive) as archive:
        for member in archive.getmembers():
            if not member.name.startswith('python/') or '..' in Path(member.name).parts:
                raise RuntimeError(f'Unexpected archive member: {member.name}')
    subprocess.run(['/usr/bin/tar', '-xzf', str(args.archive.resolve()), '-C', str(args.resources)], check=True)
    executable = destination / 'bin/python3'
    if not executable.is_file():
        raise RuntimeError('Archive has no Python executable')
    # Packaging tools are unnecessary at runtime; retain stdlib and all license texts.
    for pattern in ['lib/python*/site-packages/pip*', 'lib/python*/site-packages/setuptools*']:
        for path in destination.glob(pattern):
            shutil.rmtree(path) if path.is_dir() else path.unlink()
    (destination / 'TIMEBACK-RUNTIME.json').write_text(json.dumps(lock, indent=2) + '\n')
    audit(destination, sign=True, sign_identity=args.sign_identity)

if __name__ == '__main__':
    main()
