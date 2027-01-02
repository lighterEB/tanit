"""Check a local macOS package, plus an optional cross-built Windows folder."""
import json
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile


def licenses(root):
    for name in ('Tanit.txt', 'Brands.md', 'NanoUI/LICENSE', 'NanoUI/THIRD_PARTY_NOTICES.md',
                 'NanoUI/third_party/licenses/Unicode-3.0.txt'):
        assert (root / 'Licenses' / name).stat().st_size > 0, name


def check_windows(folder):
    licenses(folder)
    assert (folder / 'Licenses/http-zig.txt').stat().st_size > 0
    data = (folder / 'Tanit.exe').read_bytes()

    def word(i):
        return struct.unpack_from('<H', data, i)[0]

    def dword(i):
        return struct.unpack_from('<I', data, i)[0]

    pe = dword(60)
    optional = pe + 24
    assert data[pe:pe+4] == b'PE\0\0' and word(pe + 4) == 0x8664
    assert word(optional + 68) == 2, 'not a GUI executable'
    table = optional + word(pe + 20)
    sections = [table + 40 * i for i in range(word(pe + 6))]
    resource = next(s for s in sections if data[s:s+5] == b'.rsrc')
    start = dword(resource + 20)
    types = {dword(start + 16 + i * 8) for i in range(word(start + 12) + word(start + 14))}
    assert {3, 14, 24} <= types, types  # RT_ICON, RT_GROUP_ICON, RT_MANIFEST
    resources = data[start:start+dword(resource + 16)]
    assert b'asInvoker' in resources and b'PerMonitorV2' in resources
    print('PASS: Windows x64 GUI subsystem, icon group, manifest and notices (static only)')


def check_draft(binary, packaged):
    with tempfile.TemporaryDirectory() as home:
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith(('TANIT_', 'NANOUI_'))}
        env.update(APPDATA=home, HOME=home)
        session = Path(home) / ('Tanit' if os.name == 'nt' else 'Library/Application Support/Tanit') / 'sessions.json'
        # Reopen the saved draft by title. New chat starts a separate blank thread.
        for app, steps, expected in [
            (binary, 'chord:cmd+n;type:打包验证', '打包验证'),
            (packaged, 'click:打包验证;key:end;type:OK', '打包验证OK'),
        ]:
            subprocess.run([app, f'--nanoui-snapshot={home}/package.png', '--nanoui-script=' + steps],
                           env=env, check=True, timeout=12)
            saved = json.loads(session.read_text(encoding='utf-8'))
            thread, = saved['threads']
            assert thread['draft'] == expected and not thread['messages']
            assert saved['language'] == 'auto' and not session.with_name('settings.json').exists()
            if app == binary:
                # The packaged app must recover an unknown preference without losing the draft.
                saved['language'] = 'future-locale'
                session.write_text(json.dumps(saved), encoding='utf-8')


if os.name == 'nt':
    folder = Path(sys.argv[1] if len(sys.argv) == 2 else 'zig-out/Tanit')
    check_windows(folder)
    assert not any(p.name in ('settings.json', 'sessions.json', 'credentials.json', '.env') for p in folder.rglob('*'))
    check_draft(Path('zig-out/bin/tanit-desktop.exe'), folder / 'Tanit.exe')
    print('PASS: local Windows package integrity, launch and retained draft')
else:
    bundle = Path('zig-out/Tanit.app')
    contents = bundle / 'Contents'
    subprocess.run(['codesign', '--verify', '--strict', str(bundle)], check=True)
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    assert info['CFBundleExecutable'] == 'Tanit'
    exe = contents / 'MacOS' / info['CFBundleExecutable']
    assert os.access(exe, os.X_OK)
    assert (contents / 'Resources' / info['CFBundleIconFile']).read_bytes() == Path('assets/icons/light/Tanit.icns').read_bytes()
    licenses(contents / 'Resources')
    assert not any(p.name in ('settings.json', 'sessions.json', 'credentials.json', '.env') for p in bundle.rglob('*'))
    check_draft(Path('zig-out/bin/tanit-desktop'), exe)
    print('PASS: local macOS bundle integrity, icon, licenses, launch and retained draft')
    if len(sys.argv) == 2:
        check_windows(Path(sys.argv[1]))
