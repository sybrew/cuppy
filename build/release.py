# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

"""Build and verify Cuppy's unsigned Windows downloads. No network or Git access."""

import argparse
import hashlib
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


ROOT = Path(__file__).resolve().parents[1]


def version_number(value):
    if not re.fullmatch(r'(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,4})', value):
        raise ValueError('Specify a numeric version, for example 1.0.0.')

    if any(n > limit for n, limit in zip(map(int, value.split('.')), (255, 255, 65535))):
        raise ValueError('Windows Installer versions are limited to 255.255.65535.')

    return value


def payload_members():
    names = (ROOT / 'build/package-files.txt').read_text(encoding='ascii').splitlines()

    if not names or len(names) != len({name.casefold() for name in names}):
        raise ValueError('Package manifest is empty or contains duplicate paths.')

    for name in names:
        if not re.fullmatch(r'(?:\.github/assets/|(?:app|assets|docs|windows)/)?[A-Za-z0-9][A-Za-z0-9_.-]*', name):
            raise ValueError(f'Unexpected runtime path: {name}')
        path = ROOT

        for segment in name.split('/'):
            path = path / segment

            if path.is_symlink() or getattr(path.lstat(), 'st_reparse_tag', 0) & 0x20000000:
                raise ValueError(f'Runtime path redirects to another location: {name}')

        if not path.is_file():
            raise ValueError(f'Missing runtime file: {name}')

    return names


def check_launcher():
    source = (ROOT / 'windows/Cuppy.Launcher.cs').read_text(encoding='utf-8')
    description = 'Cuppy launcher ' + hashlib.sha256(source.encode('utf-8')).hexdigest()

    if description.encode('utf-16le') not in (ROOT / 'Cuppy.exe').read_bytes():
        raise ValueError('Rebuild Cuppy.exe with build/Build-CuppyLauncher.ps1 after editing its source.')


def digest(path):
    hash_value = hashlib.sha256()

    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            hash_value.update(chunk)

    return hash_value.hexdigest()


def verify_downloads(version, directory):
    names = [f'Cuppy-{version}-windows-x64{suffix}' for suffix in ('-setup.exe', '.msi', '-portable.zip')]
    manifest = directory / 'SHA256SUMS.txt'
    checks = ''.join(f'{digest(directory / name)}  {name}\n' for name in names).encode('ascii')

    if manifest.read_bytes() != checks:
        raise ValueError('The downloads do not match SHA256SUMS.txt.')

    print(f'PASS all three Cuppy {version} downloads')


def build(version, destination):
    version_number(version)

    if os.name != 'nt':
        raise OSError('Use a Windows x64 build host.')
    destination = destination.resolve()

    if destination.exists():
        raise FileExistsError(f'Choose a new output directory: {destination}')
    names = payload_members()
    check_launcher()
    system = Path(os.environ['SystemRoot'])
    compiler = system / 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    powershell = [
        system / 'System32/WindowsPowerShell/v1.0/powershell.exe',
        '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File',
    ]
    environment = {k: v for k, v in os.environ.items() if k.upper() != 'PSMODULEPATH'}

    with tempfile.TemporaryDirectory(prefix='cuppy-release-') as scratch:
        stage = Path(scratch)
        stem = f'Cuppy-{version}-windows-x64'
        portable = stage / f'{stem}-portable.zip'
        msi = stage / f'{stem}.msi'
        exe = stage / f'{stem}-setup.exe'
        payload = stage / 'payload'

        with ZipFile(portable, 'x', ZIP_DEFLATED, compresslevel=9) as archive:
            for name in names:
                archive.write(ROOT / name, name)

        with ZipFile(portable) as archive:
            if archive.testzip() is not None or archive.namelist() != names:
                raise ValueError('Portable ZIP failed verification.')
            archive.extractall(payload)

        subprocess.run(
            [*powershell, ROOT / 'build/New-ReleaseMsi.ps1', '-Version', version,
             '-PayloadDirectory', payload, '-OutputPath', msi],
            check=True, env=environment,
        )
        metadata = stage / 'Version.cs'
        metadata.write_text(
            'using System.Reflection;\n'
            f'[assembly: AssemblyVersion( "{version}.0" )]\n'
            f'[assembly: AssemblyFileVersion( "{version}.0" )]\n'
            f'[assembly: AssemblyInformationalVersion( "{version}" )]\n',
            encoding='ascii',
        )
        manifest = stage / 'SetupLauncher.manifest'
        template = (ROOT / 'build/SetupLauncher.manifest').read_text(encoding='utf-8')
        manifest.write_text(template.replace('@VERSION@', version), encoding='utf-8')
        subprocess.run(
            [
                compiler, '/nologo', '/target:winexe', '/platform:x64', '/optimize+', '/debug-',
                '/reference:System.Windows.Forms.dll', f'/win32icon:{ROOT / "assets/Cuppy.ico"}',
                f'/win32manifest:{manifest}',
                f'/resource:{msi.name},{msi.name}',
                f'/resource:{ROOT / "build/Install-CuppyPayload.ps1"},Install-CuppyPayload.ps1',
                f'/out:{exe.name}', metadata, ROOT / 'build/SetupLauncher.cs',
            ],
            cwd=stage, check=True,
        )
        subprocess.run(
            [*powershell, ROOT / 'tests/Test-CuppyInteractiveSetup.ps1', '-ExePath', exe],
            check=True, env=environment,
        )
        subprocess.run(
            [*powershell, ROOT / 'tests/Test-CuppyRelease.ps1', '-Directory', stage,
             '-Version', version, '-PayloadDirectory', payload],
            check=True, env=environment,
        )

        for launcher in (exe, payload / 'Cuppy.exe'):
            subprocess.run(
                [*powershell, ROOT / 'tests/Test-CuppyInstallerIcons.ps1',
                 '-SetupExe', launcher, '-MsiPath', msi, '-IconPath', ROOT / 'assets/Cuppy.ico'],
                check=True, env=environment,
            )

        artifacts = [exe, msi, portable]
        checksums = stage / 'SHA256SUMS.txt'
        checksums.write_bytes(''.join(f'{digest(path)}  {path.name}\n' for path in artifacts).encode('ascii'))
        destination.mkdir(parents=True, exist_ok=False)

        # Export the manifest last so an incomplete copy has no checksum file.
        for path in artifacts + [checksums]:
            output = destination / path.name

            with path.open('rb') as source, output.open('xb') as target:
                shutil.copyfileobj(source, target)

            if digest(output) != digest(path):
                raise OSError(f'Copied file failed verification: {path.name}')

    return destination


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    pinned = version_number((ROOT / 'VERSION').read_text(encoding='ascii').strip())
    parser.add_argument('version', type=version_number, nargs='?', default=pinned)
    parser.add_argument('--output', type=Path, help='New directory (default dist/VERSION)')
    parser.add_argument(
        '--verify', type=Path, metavar='DIRECTORY',
        help='Check all three downloads against SHA256SUMS.txt in the same directory',
    )
    parser.add_argument(
        '--upgrade-fixture', action='store_true',
        help='Build the 0.0.0 MSI lifecycle test fixture in a separate directory',
    )
    args = parser.parse_args()

    if args.upgrade_fixture:
        if (
            args.version != '0.0.0' or not args.output or args.verify
            or (ROOT / 'dist').resolve() in args.output.resolve().parents
        ):
            parser.error('Use 0.0.0 --upgrade-fixture --output <test-directory> outside dist.')
    elif args.version != pinned:
        parser.error(f'This source tree is version {pinned}.')

    if args.verify:
        if args.output:
            parser.error('--verify does not create an output directory.')
        verify_downloads(pinned, args.verify)
    else:
        default = ROOT / 'dist' / args.version
        destination = args.output or default

        if destination.resolve() == default.resolve() and destination.is_dir():
            verify_downloads(args.version, destination)
        else:
            print(build(args.version, destination))
