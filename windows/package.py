"""Build a portable, unsigned Windows x64 package from a verified Electron archive."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile
import urllib.request
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
ELECTRON = '45.8.1'
DIGEST = '79952d052efe63056a11e868b1261585222a2bad42591d92ee90e7c0e10d1178'
URL = f'https://github.com/electron/electron/releases/download/v{ELECTRON}/electron-v{ELECTRON}-win32-x64.zip'
FILES = ('main.cjs', 'preload.cjs', 'client.js', 'style.css', 'index.html', 'package.json',
         'model.cjs', 'service.cjs', 'sync.cjs', 'github.cjs')


def sha(file):
    h = hashlib.sha256()
    with file.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def package():
    version = json.loads((HERE / 'app/package.json').read_text())['version']
    if not re.fullmatch(r'\d+\.\d+\.\d+', version):
        raise ValueError('Invalid Windows version')
    client = plistlib.loads((ROOT / 'macos/Info.plist').read_bytes())['DaypickGitHubClientID']
    if not re.fullmatch('[A-Za-z0-9]{12,32}', client):
        raise ValueError('Missing public OAuth Client ID')
    folder = ROOT / 'dist/windows' / ('v' + version)
    folder.mkdir(exist_ok=True, parents=True)
    base = f'Daypick-{version}-Windows-x64'
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        work = Path(tmp)
        source = Path(os.environ.get('DAYPICK_ELECTRON_ZIP', work / 'electron.zip'))
        if not source.exists() and 'DAYPICK_ELECTRON_ZIP' not in os.environ:
            with urllib.request.urlopen(URL, timeout=120) as remote, source.open('wb') as stream:
                shutil.copyfileobj(remote, stream)
        if sha(source) != DIGEST:
            raise ValueError('Incorrect Electron SHA-256')
        runtime = work / 'Daypick'
        with zipfile.ZipFile(source) as archive:
            archive.extractall(runtime)
        (runtime / 'resources/default_app.asar').unlink()
        app = runtime / 'resources/app'
        app.mkdir()
        for name in FILES:
            shutil.copyfile(HERE / 'app' / name, app / name)
        (app / 'config.json').write_text(json.dumps({'clientId': client}), encoding='utf8')
        png = (ROOT / 'docs/daypick.png').read_bytes()
        (app / 'icon.png').write_bytes(png)
        ico = work / 'Daypick.ico'
        ico.write_bytes(struct.pack('<HHHBBBBHHII', 0, 1, 1, 0, 0, 0, 0, 1, 32, len(png), 22) + png)
        subprocess.run(['node', HERE / 'brand.mjs', runtime / 'electron.exe',
                        runtime / 'Daypick.exe', ico, version], check=True)
        (runtime / 'electron.exe').unlink()
        with (runtime / 'Daypick.exe').open('rb') as stream:
            stream.seek(60)
            stream.seek(int.from_bytes(stream.read(4), 'little'))
            if stream.read(6) != b'PE\0\0\x64\x86':
                raise ValueError('Windows x64 executable expected')
        shutil.copyfile(HERE / 'README.md', runtime / 'README.txt')
        output = work / (base + '.zip')
        with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
            for file in sorted(runtime.rglob('*')):
                if file.is_file():
                    archive.write(file, file.relative_to(work))
        with zipfile.ZipFile(output) as archive:
            if archive.testzip() is not None:
                raise ValueError('Invalid package')
        checksum = work / (base + '.sha256')
        checksum.write_text(sha(output) + '  ' + output.name + '\n', encoding='ascii')
        i = 1
        while (folder / ('build' + str(i))).exists():
            i += 1
        final = folder / ('build' + str(i))
        assets = work / 'verified'
        assets.mkdir()
        for file in [output, checksum]:
            file.rename(assets / file.name)
        assets.rename(final)
        print(final / output.name)


if __name__ == '__main__':
    package()
