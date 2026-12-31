"""Local role editing with no provider settings or project access required."""
import json
import os
from pathlib import Path
import subprocess
import tempfile


cli = Path('zig-out/bin/tanit.exe' if os.name == 'nt' else 'zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as home:
    root = Path(home)
    roles = root / '.config/tanit/agents'

    def run(*args, data='', ok=True):
        result = subprocess.run([cli, 'agents', *args], input=data, text=True, encoding='utf-8',
                                cwd=root, capture_output=True, timeout=10,
                                env=dict(HOME=home, USERPROFILE=home, PATH=os.environ['PATH']))
        assert (result.returncode == 0) == ok, (args, result.stderr)
        assert result.returncode >= 0 and 'panic:' not in result.stderr, result.stderr
        return result.stdout

    original = dict(instructions='检查代码', tools=['read'], model='M')
    replacement = dict(original, skills=['user:检查', 'project:审阅'], mcp=True,
                       limits=dict(operations=1, requests=3, output=200, seconds=60))
    run('create', '审阅', data=json.dumps(original))
    run('create', '审阅', data=json.dumps(replacement), ok=False)
    run('copy', '审阅', '副本')
    run('update', '审阅', data=json.dumps(replacement))
    run('copy', '审阅', '副本', ok=False)
    assert json.loads(run('show', '副本')) == original
    run('disable', '审阅')
    assert json.loads(run('show', '审阅')) == dict(replacement, enabled=False)
    run('enable', '审阅')
    assert json.loads(run('show', '审阅')) == dict(replacement, enabled=True)

    for changes in [dict(skills=s) for s in (None, ['x'], ['user:../x'], ['project:'], ['user:x'] * 2)] + [
        dict(instructions=[65]), dict(tools=['read_file']), dict(tools=['read'] * 2),
        dict(grants=[]), dict(network=True), dict(destination='other'), dict(enabled=1),
        dict(limits={'unknown': 1}), dict(limits={'seconds': '1'}), dict(limits={'requests': 0}),
        dict(limits={'output': 2**32}), dict(limits={'operations': 1.5}),
    ]:
        run('update', '副本', data=json.dumps(dict(original, **changes)), ok=False)
    for bad in ['{"instructions":"","tools":[],"tools":[]}', json.dumps(original) + ' ' * 65536]:
        run('update', '副本', data=bad, ok=False)
    assert json.loads(run('show', '副本')) == original
    run('update', '副本', data=json.dumps(dict(original, skills=[])))
    assert json.loads(run('show', '副本'))['skills'] == []
    run('copy', '审阅', '../escape', ok=False)
    run('update', 'missing', data=json.dumps(original), ok=False)
    assert not (roles / 'missing.json').exists()
    if os.name != 'nt':
        (roles / 'link.json').symlink_to('审阅.json')
        run('show', 'link', ok=False)
        run('update', 'link', data=json.dumps(original), ok=False)
        roles.rename(root / 'outside')
        roles.symlink_to(root / 'outside', target_is_directory=True)
        run('create', 'escape', data=json.dumps(original), ok=False)
        assert not (root / 'outside/escape.json').exists()
