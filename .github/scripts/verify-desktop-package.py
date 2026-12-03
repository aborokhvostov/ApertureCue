from pathlib import Path, PurePosixPath
import hashlib
import re
import subprocess
import sys
import tarfile
import zipfile

folder, revision = Path(sys.argv[1]), sys.argv[2]

def print_checksum(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    print(f'{digest.hexdigest()}  {path.name}', flush=True)


source = subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', revision, '--', 'Sources', 'Tests', 'desktop/src', 'desktop/scripts', 'desktop/test'], text=True).splitlines()
source += ['Package.swift', 'LICENSE', 'THIRD_PARTY_NOTICES.md', 'desktop/package.json', 'desktop/package-lock.json', 'docs/desktop-port.md']
for target, archive, executable in [('windows-x64', 'zip', b'MZ'), ('linux-x64', 'tar.gz', b'\x7fELF')]:
    path = folder / f'ApertureCue-{target}.{archive}'
    packed = zipfile.ZipFile(path) if archive == 'zip' else tarfile.open(path, 'r:gz')
    with packed:
        names = packed.namelist() if archive == 'zip' else packed.getnames()
        actual = {name.replace('\\', '/').rstrip('/'): name for name in names}
        prefix = f'ApertureCue-{target}/'
        for name in actual:
            assert name.startswith(prefix) or name == prefix[:-1], name
            assert '..' not in PurePosixPath(name).parts, name
            assert not re.search(r'/(\.git(?:/|$)|\.env[^/]*|node_modules(?:/|$)|[^/]*\.(p12|pem|key|mobileprovision))$', name), name
        ext = '.exe' if archive == 'zip' else ''
        binaries = {f'ApertureCue{ext}', f'resources/bridge/ApertureCueBridge{ext}'}
        notices = {'LICENSE', 'LICENSES.chromium.html', 'LICENSE-ApertureCue.txt', 'THIRD_PARTY_NOTICES.md', 'START-HERE.md'}
        tracked = {'source/' + name: name for name in source}
        tracked.update({name.replace('desktop/', 'resources/app/'): name for name in source if name.startswith('desktop/src/')})
        selected = binaries | notices | set(tracked)
        if archive == 'zip':
            ordered = sorted(selected)
        else:
            ordered = sorted(selected, key=lambda name: packed.getmember(actual[prefix + name]).offset_data)
        for name in ordered:
            value = actual[prefix + name]
            reader = packed.open(value) if archive == 'zip' else packed.extractfile(value)
            with reader:
                content = reader.read(len(executable)) if name in binaries else reader.read()
            if name in binaries:
                assert content == executable, name
            elif name in notices:
                assert content.strip(), name
            else:
                original = subprocess.check_output(['git', 'show', f'{revision}:{tracked[name]}'])
                assert content.replace(b'\r\n', b'\n') == original, name
        assert not any(x.endswith(('/Verified.acshow', '/video.mp4')) for x in actual)
        if target == 'windows-x64' and '--app-local-swift' in sys.argv[3:]:
            runtimes = {name for name in actual if name.startswith(prefix + 'resources/bridge/') and name.lower().endswith('.dll')}
            assert prefix + 'resources/bridge/swiftCore.dll' in runtimes
            for name in runtimes:
                with packed.open(actual[name]) as library:
                    assert library.read(2) == b'MZ', name
            for name in ['Swift.txt', 'Foundation.txt', 'Corelibs-Foundation.txt', 'Corelibs-Dispatch.txt', 'ICU.txt', 'Sources.txt']:
                assert packed.read(actual[prefix + 'swift-runtime-licenses/' + name]).strip(), name
    print_checksum(path)

if '--installers' in sys.argv[3:]:
    deb = folder / 'ApertureCue-linux-x64.deb'
    assert subprocess.check_output(['dpkg-deb', '-f', deb, 'Package'], text=True).strip() == 'aperturecue'
    assert subprocess.check_output(['dpkg-deb', '-f', deb, 'Architecture'], text=True).strip() == 'amd64'
    with subprocess.Popen(['dpkg-deb', '--fsys-tarfile', deb], stdout=subprocess.PIPE) as process:
        with tarfile.open(fileobj=process.stdout, mode='r|') as data:
            launchers = set()
            for member in data:
                name = PurePosixPath(member.name)
                assert not name.is_absolute() and '..' not in name.parts, name
                assert name.name not in {'ffmpeg', 'ffmpeg.exe', 'ffprobe', 'ffprobe.exe'}, name
                if str(name) == 'opt/aperturecue/chrome-sandbox':
                    assert member.uid == 0 and member.gid == 0 and member.mode == 0o4755
                    launchers.add('sandbox')
                if str(name) == 'usr/bin/aperturecue':
                    assert member.issym() and member.linkname == '/opt/aperturecue/ApertureCue'
                    launchers.add('aperturecue')
            assert launchers == {'sandbox', 'aperturecue'}
        process.stdout.read()
        assert process.wait() == 0
    print_checksum(deb)

    setup = folder / 'ApertureCue-windows-x64-setup.exe'
    with setup.open('rb') as executable:
        assert executable.read(2) == b'MZ'
    print_checksum(setup)

if '--spout' in sys.argv[3:]:
    path = folder / 'ApertureCue-Spout-windows-x64.zip'
    prefix = 'ApertureCue-Spout-windows-x64/'
    with zipfile.ZipFile(path) as package:
        entries = {name.replace('\\', '/').rstrip('/'): name for name in package.namelist()}
        for name in entries:
            assert name == prefix[:-1] or name.startswith(prefix), name
            assert '..' not in PurePosixPath(name).parts, name
        with package.open(entries[prefix + 'aperturecue-spout.exe']) as executable:
            assert executable.read(2) == b'MZ'
        for name in ['LICENSE-ApertureCue.txt', 'LICENSE-Spout2.txt', 'START-HERE.md', 'UPSTREAM.txt']:
            assert package.read(entries[prefix + name]).strip(), name
        assert b'6b68a5b4fdeca6130b851e5f9366467a844860e5' in package.read(entries[prefix + 'UPSTREAM.txt'])
        for name in ['CMakeLists.txt', 'Receiver.cpp', 'Probe.cpp']:
            expected = subprocess.check_output(['git', 'show', f'{revision}:optional/spout/{name}'])
            assert package.read(entries[prefix + 'source/' + name]).replace(b'\r\n', b'\n') == expected, name
    print_checksum(path)
