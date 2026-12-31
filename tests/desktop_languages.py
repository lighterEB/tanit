"""Run the packaged desktop in isolated profiles; no model or real user data."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


windows = os.name == 'nt'
exe = Path('zig-out/Tanit/Tanit.exe' if windows else 'zig-out/Tanit.app/Contents/MacOS/Tanit')
prefix = 'win-x64' if windows else 'mac-arm64'
output = Path(sys.argv[1])
output.mkdir(parents=True, exist_ok=True)


def capture(home, lang, script, path, dark=False):
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith(('TANIT_', 'NANOUI_'))}
    env.update(HOME=home, APPDATA=home, TANIT_UI_LANGUAGE=lang)
    cmd = [exe, f'--nanoui-snapshot={path}', '--nanoui-script=' + script]
    if dark:
        cmd.append('--nanoui-dark')
    subprocess.run(cmd, env=env, timeout=15, check=True)
    assert path.stat().st_size > 0


# NanoUI matches the entire placeholder, including the leading en space.
zh = '\u2002输入消息，点击 + 或键入 / @ 调用命令、技能、MCP 与文件…'
en = '\u2002Type a message, use + or type / or @ for actions, skills, MCP and files…'
for lang, placeholder in [('zh-CN', zh), ('en', en)]:
    for theme in ('light', 'dark'):
        with tempfile.TemporaryDirectory() as home:
            capture(home, lang, 'click:' + placeholder, output / f'{prefix}-{theme}-{lang}.png', theme == 'dark')

with tempfile.TemporaryDirectory() as home:
    settings = Path(home) / ('Tanit' if windows else 'Library/Application Support/Tanit')
    session = settings / 'sessions.json'
    shot = Path(home) / 'result.png'
    for script, expected in [
        (f'click:{zh};type:草稿;chord:cmd+,;click:常规;click:跟随系统;click:English;key:escape', 'en'),
        ('click:草稿;chord:cmd+,;click:General;click:English;click:简体中文;key:escape', 'zh-CN'),
        ('click:草稿;chord:cmd+,;click:常规;click:简体中文;click:跟随系统;key:escape', 'auto'),
    ]:
        capture(home, 'zh-CN', script, shot)
        data = json.loads(session.read_text(encoding='utf-8'))
        assert data['language'] == expected and data['threads'][0]['draft'] == '草稿'
        assert not data['threads'][0]['messages'] and not (settings / 'settings.json').exists()
    data['language'] = 'future-locale'
    session.write_text(json.dumps(data), encoding='utf-8')
    capture(home, 'en', 'click:草稿;chord:cmd+,;click:General;key:escape', shot)
    assert json.loads(session.read_text(encoding='utf-8'))['threads'][0]['draft'] == '草稿'
print('PASS: both locales and themes, language changes, restart, draft and system preference')
