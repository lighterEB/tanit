"""Verify native local editing with a disposable text file and isolated sessions."""
from contextlib import closing
import json
import os
from pathlib import Path
import subprocess
import select
import threading
import tempfile

with tempfile.TemporaryDirectory() as home:
    env = dict(os.environ, HOME=home)
    for key in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(key, None)
    folder = Path(home) / 'Library/Application Support/Tanit'
    folder.mkdir(parents=True)
    root = Path(home) / '项目'
    root.mkdir()
    source = root / '说明.txt'
    source.write_text('原文')
    source.chmod(0o750)
    session = folder / 'sessions.json'
    session.write_text(json.dumps({'active': 0, 'follow': True, 'threads': [
        {'project': str(root), 'draft': '聊天草稿', 'messages': [], 'interrupted': False}]}))
    steps = ('click:文件;live:0.3;click:说明.txt;live:0.3;click:编辑;key:enter;type:新增行;'
             'click:保存文件;live:0.5;click:编辑;type:丢弃;click:返回文件;click:放弃修改;'
             'click:编辑;type:继续;click:保存文件;live:0.5')
    subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/editor.png', '--nanoui-script=' + steps],
                   env=env, check=True, timeout=15)
    assert source.read_text() == '原文\n新增行继续', repr(source.read_text())
    assert source.stat().st_mode & 0o777 == 0o750
    saved = json.loads(session.read_text())['threads'][0]
    assert saved['draft'] == '聊天草稿' and not saved['messages'] and '新增行' not in session.read_text()

    # NanoUI writes an accessibility dump after typing. Use that filesystem
    # event to change the baseline before the separate Save action.
    ready = Path(home) / 'ready'
    ready.touch()
    conflict = Path(home) / 'conflict'
    with ready.open('rb') as handle, closing(select.kqueue()) as queue:
        event = select.kevent(handle.fileno(), filter=select.KQ_FILTER_VNODE,
                              flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT,
                              fflags=select.KQ_NOTE_WRITE | select.KQ_NOTE_RENAME | select.KQ_NOTE_DELETE)
        queue.control([event], 0)

        def external_change():
            if queue.control(None, 1, 12):
                source.write_text('其他程序写入')

        writer = threading.Thread(target=external_change)
        writer.start()
        steps = (f'wait:0.5;tap:文件;wait:0.5;tap:说明.txt;wait:0.5;tap:编辑;wait:0.4;type:保留修改;ax:{ready};'
                 f'tap:保存文件;wait:0.6;ax:{conflict};tap:返回文件;tap:放弃修改;wait:0.4;menukey:q')
        try:
            subprocess.run(['zig-out/bin/tanit-desktop', '--nanoui-play=' + steps], env=env, check=True, timeout=20)
        finally:
            writer.join()
    assert source.read_text() == '其他程序写入'
    assert '未覆盖' in conflict.read_text() and '保留修改' in conflict.read_text(), conflict.read_text()[-900:]
    print('PASS: multiline editing, repeat save, discard, mode preservation, chat isolation and conflict protection')
