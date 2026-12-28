"""Exercise local file navigation without granting any model access."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as home:
    env = dict(os.environ, HOME=home)
    for key in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(key, None)
    folder = Path(home) / 'Library/Application Support/Tanit'
    folder.mkdir(parents=True)
    root = Path(home) / 'example'
    source = root / 'src/说明.txt'
    source.parent.mkdir(parents=True)
    git = ['git', '-C', str(root)]
    subprocess.run(git + ['init', '-q'], check=True)
    source.write_text('第一行\n暂存内容\n第三行')
    subprocess.run(git + ['add', '--', 'src/说明.txt'], check=True)
    source.write_text('第一行\n目标内容\n第三行')
    (source.parent / 'other.txt').write_text('other')
    (root / '.hidden').write_text('目标内容 不应出现')
    (root / 'binary.bin').write_bytes(b'a\0b')
    (root / 'link').symlink_to(source)
    session = folder / 'sessions.json'
    session.write_text(json.dumps({'active': 0, 'follow': True, 'threads': [
        {'project': str(root), 'draft': '已有内容', 'messages': [], 'interrupted': False}]}))
    binary, listing, preview = [Path(home) / name for name in ('binary', 'listing', 'preview')]
    status, unstaged, staged = [Path(home) / name for name in ('status', 'unstaged', 'staged')]
    names, hits = [Path(home) / name for name in ('names', 'hits')]
    steps = (f'wait:0.4;tap:文件;wait:0.4;tap:Git 状态;wait:0.5;ax:{status};tap:未暂存;wait:0.5;ax:{unstaged};'
             f'tap:已暂存;wait:0.5;ax:{staged};tap:目录;wait:0.4;tap:binary.bin;wait:0.4;ax:{binary};tap:上一级;wait:0.4;'
             f'tap:src;wait:0.4;tap:筛选当前目录;type:说明;ax:{listing};tap:搜文件名;wait:0.5;ax:{names};'
             f'tap:目录;wait:0.4;tap:筛选当前目录;type:目标;tap:搜内容;wait:0.5;ax:{hits};'
             f'tap:src/说明.txt:2;wait:0.5;ax:{preview};tap:引用路径;wait:0.4;menukey:q')
    subprocess.run(['zig-out/bin/tanit-desktop', '--nanoui-play=' + steps], env=env, check=True, timeout=40)
    assert '不是 UTF-8 文本' in binary.read_text()
    assert '说明.txt' in listing.read_text() and 'other.txt' not in listing.read_text()
    assert 'src/说明.txt' in names.read_text() and '目标内容' not in names.read_text()
    assert 'src/说明.txt:2' in hits.read_text() and '不应出现' not in hits.read_text()
    assert '目标内容' in preview.read_text() and '第三行' not in preview.read_text()
    assert 'AM src/说明.txt' in status.read_text(), status.read_text()[-1200:]
    assert '-暂存内容' in unstaged.read_text() and '+目标内容' in unstaged.read_text()
    assert '+暂存内容' in staged.read_text() and '+目标内容' not in staged.read_text()
    saved = json.loads(session.read_text())['threads'][0]
    assert saved['draft'] == '已有内容 @src/说明.txt ' and not saved['messages'], saved
    assert source.read_text() == '第一行\n目标内容\n第三行'
    print('PASS: local directory navigation, text filtering, preview and path-only draft reference')
