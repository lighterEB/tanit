"""Local role, scoped guidance and a real stdio peer; model requests stay on loopback."""
import json
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def peer():
    assert 'TANIT_API_KEY' not in os.environ and 'OPENAI_API_KEY' not in os.environ
    Path('pid').write_text(str(os.getpid()))
    initialized = False
    for line in sys.stdin:
        msg = json.loads(line)
        method = msg['method']
        if method == 'initialize':
            assert msg['params']['capabilities'] == {}
            result = dict(protocolVersion='2025-06-18', capabilities={'tools': {}},
                          serverInfo=dict(name='fixture', version='1'))
        elif method == 'notifications/initialized':
            initialized = True
            continue
        elif method == 'tools/list':
            assert initialized
            result = dict(tools=[dict(name=n, inputSchema={'type': 'object'}) for n in ('echo', 'forbidden')])
        else:
            assert method == 'tools/call' and msg['params']['name'] == 'echo'
            text = msg['params']['arguments']['text']
            if text == 'wrong-id':
                msg['id'] += 1
            with Path('received').open('a') as f:
                print(text, file=f)
            if text == 'stall':
                sys.stdin.readline()
                return
            result = dict(content=[dict(type='text', text='peer:' + text)], isError=text == 'fail')
        print(json.dumps(dict(jsonrpc='2.0', id=msg['id'], result=result)), flush=True)


if sys.argv[1:] == ['peer']:
    peer()
    sys.exit()


class Model(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append(body)
        last = body['messages'][-1]
        text = last['content'].splitlines()[-1]
        if last['role'] == 'tool' or text == 'plain':
            choice = dict(delta=dict(content='完成'), finish_reason='stop')
        else:
            args = dict(name='forbidden' if text == 'bad' else 'echo', arguments=dict(text=text))
            fn = dict(name='mcp_call', arguments=json.dumps(args))
            call = dict(index=0, id='call-' + str(len(calls)), type='function', function=fn)
            choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(('data: ' + json.dumps(dict(choices=[choice])) + '\n\n').encode())


def interact(line=None, approve=None):
    if line is not None:
        os.write(master, (line + '\n').encode())
    data = b''
    deadline = time.monotonic() + 8
    offset = 0
    while not data.endswith('你 > '.encode()):
        assert select.select([master], [], [], max(0, deadline - time.monotonic()))[0], data[-300:]
        data += os.read(master, 8192)
        match = re.search('输入 ([a-f0-9]{6}) 并回车'.encode(), data[offset:])
        if match:
            assert approve is not None, data[-300:]
            os.write(master, (match[1] if approve else b'no') + b'\n')
            approve = None
            offset += match.end()
    assert approve is None, data[-300:]
    return data.decode()


def gone(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return
    raise AssertionError('stdio process still running')


cli = Path('zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Model) as server:
    calls = []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    root = Path(home) / 'project'
    (root / 'src/lib').mkdir(parents=True)
    (root / 'other').mkdir()
    for rel, text in [('', 'ROOT'), ('src', 'SOURCE'), ('src/lib', '目标目录'), ('other', 'EXCLUDED')]:
        (root / rel / 'AGENTS.md').write_text(text)
    cfg = Path(home) / '.config/tanit'
    for name in ('agents', 'mcp'):
        (cfg / name).mkdir(parents=True)
    role = cfg / 'agents/review.json'
    role.write_text(json.dumps(dict(instructions='ROLE', tools=[], model='fixture', mcp=True)))
    (cfg / 'mcp/local.json').write_text(json.dumps(dict(
        argv=[sys.executable, '-I', str(Path(__file__).resolve()), 'peer'], tools=['echo'], timeout=2)))
    env = dict(PATH='/usr/bin:/bin', HOME=home, TANIT_MODEL='fixture', TANIT_API_KEY='never-in-child',
               OPENAI_API_KEY='never-in-child', TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions')
    session = Path(home) / 'state.json'
    args = [cli, '--project', '.', '--session', session]
    def run(*flags):
        return subprocess.run([*flags], cwd=root, env=env, capture_output=True, timeout=5)
    assert json.loads(run(cli, 'agents', '--json').stdout) == ['review']
    assert b'ProfileDenied' in run(*args, '--agent', 'review', '--allow-read', 'a', 'plain').stderr
    assert not calls and not session.exists()
    run(cli, '--project', '.', '--instructions-for', '.', 'plain').check_returncode()
    root_only = calls.pop()['messages'][0]['content']
    assert 'ROOT' in root_only and 'SOURCE' not in root_only and '目标目录' not in root_only
    master, slave = pty.openpty()
    proc = subprocess.Popen([*args, '--agent', 'review', '--instructions-for', 'src/lib', '--mcp', 'local'],
                            cwd=root, env=env, stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    try:
        interact()
        shown = interact('/context')
        assert shown.index('ROLE') < shown.index('ROOT') < shown.index('SOURCE') < shown.index('目标目录')
        assert 'EXCLUDED' not in shown and not calls
        interact('/mcp connect', False)
        assert not (root / 'pid').exists()
        interact('plain')
        assert 'tools' not in calls[-1]
        assert '已连接' in interact('/mcp connect', True)
        pid = int((root / 'pid').read_text())
        assert 'forbidden' not in interact('/mcp tools')
        assert 'ToolDenied' in interact('bad') and 'ToolDenied' in interact('deny', False)
        assert not (root / 'received').exists()
        interact('ok', True)
        tool, = calls[-1]['tools']
        assert tool['function']['name'] == 'mcp_call' and 'forbidden' not in str(tool)
        assert json.loads(calls[-1]['messages'][-1]['content']) == dict(status='success', text='peer:ok')
        interact('fail', True)
        assert json.loads(calls[-1]['messages'][-1]['content'])['status'] == 'failed'
        interact('/mcp disconnect')
        gone(pid)
        interact('plain')
        assert 'tools' not in calls[-1]
        interact('/mcp connect', True)
        pid = int((root / 'pid').read_text())
        before = len(calls)
        assert 'UnconfirmedOperation' in interact('stall', True)
        gone(pid)
        assert len(calls) == before + 1
        result = json.loads(json.loads(session.read_text())['messages'][-1]['content'])
        assert result['status'] == 'failed' and result['uncertain']
        assert (root / 'received').read_text().splitlines() == ['ok', 'fail', 'stall']
        interact('/mcp connect', True)
        pid = int((root / 'pid').read_text())
        before = len(calls)
        assert 'UnconfirmedOperation' in interact('wrong-id', True)
        gone(pid)
        assert len(calls) == before + 1
        result = json.loads(json.loads(session.read_text())['messages'][-1]['content'])
        assert result['status'] == 'failed' and result['uncertain']
        interact('/mcp connect', True)
        pid = int((root / 'pid').read_text())
        assert all('EXCLUDED' not in str(c) and 'ROLE' in str(c) and '目标目录' in str(c) for c in calls)
        assert 'ROLE' not in session.read_text() and '目标目录' not in session.read_text()
        os.write(master, b'/exit\n')
        assert proc.wait(timeout=5) == 0
        gone(pid)
        before = len(calls)
        assert b'SessionMismatch' in run(*args, 'plain').stderr and len(calls) == before
        role.write_text(json.dumps(dict(instructions='ROLE', tools=[], model='different', mcp=True)))
        assert b'ProfileModelMismatch' in run(*args, '--agent', 'review', 'plain').stderr
        assert len(calls) == before
        print('PASS: scoped role, explicit MCP startup, per-call approval, denial, error, timeout and cleanup')
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        os.close(master)
        server.shutdown()
