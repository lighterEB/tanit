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


# Visual placeholder is inset with U+2002; keep the script on the drawn text.
COMPOSE_HINT = '\u2002输入消息，点击 + 或键入 / @ 调用命令、技能、MCP 与文件…'


def desktop_env(base):
    env = dict(base, TANIT_UI_LANGUAGE='zh-CN')
    for key in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(key, None)
    return env


if os.name == 'nt':
    folder = Path(sys.argv[1] if len(sys.argv) == 2 else 'zig-out/Tanit')
    check_windows(folder)
    assert not any(p.name in ('settings.json', 'sessions.json', '.env') for p in folder.rglob('*'))
    with tempfile.TemporaryDirectory() as home:
        env = desktop_env(dict(os.environ, APPDATA=home))
        session = Path(home) / 'Tanit/sessions.json'
        exe = folder / 'Tanit.exe'
        for binary, script in [(Path('zig-out/bin/tanit-desktop.exe'), f'click:{COMPOSE_HINT};type:打包验证'),
                               (exe, 'click:打包验证'), (exe, 'click:打包验证;chord:ctrl+,;key:escape')]:
            subprocess.run([str(binary), f'--nanoui-snapshot={home}/package.png', '--nanoui-script=' + script],
                           env=env, check=True, timeout=12)
            assert json.loads(session.read_text(encoding='utf-8'))['threads'][0]['draft'] == '打包验证'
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
    assert not any(p.name in ('settings.json', 'sessions.json', '.env') for p in bundle.rglob('*'))
    with tempfile.TemporaryDirectory() as home:
        env = desktop_env(dict(os.environ, HOME=home))
        session = Path(home) / 'Library/Application Support/Tanit/sessions.json'
        for binary, script in [('zig-out/bin/tanit-desktop', f'click:{COMPOSE_HINT};type:打包验证'),
                               (exe, 'click:打包验证'), (exe, 'click:打包验证;chord:cmd+,;key:escape')]:
            subprocess.run([binary, f'--nanoui-snapshot={home}/package.png', '--nanoui-script=' + script],
                           env=env, check=True, timeout=12)
            assert json.loads(session.read_text())['threads'][0]['draft'] == '打包验证'
    print('PASS: local macOS bundle integrity, icon, licenses, launch and retained draft')
    if len(sys.argv) == 2:
        check_windows(Path(sys.argv[1]))
