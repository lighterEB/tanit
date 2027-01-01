"""Exercise real terminal turns and bounded continuations with a loopback model."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Model(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append(body)
        last = body['messages'][-1]
        if last['content'] in ('故障', '服务异常', '未授权'):
            self.send_response({'故障': 429, '服务异常': 503, '未授权': 403}[last['content']])
            self.end_headers()
            return
        if last['role'] == 'tool' and body['messages'][-3]['content'] == '中断续推':
            continuation.set()
            self.connection.settimeout(6)
            self.connection.recv(1)
            return
        if last['content'] == '保存冲突':
            (root / 'conflict.json').write_text('external')
        if last['content'] in ('读取', '中断续推', '保存冲突'):
            call = dict(index=0, id='read-1', type='function',
                        function=dict(name='read_file', arguments=json.dumps({'path': 'large.txt'})))
            choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
        else:
            choice = dict(delta=dict(content='完成' + str(len(calls))), finish_reason='stop')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(('data: ' + json.dumps(dict(choices=[choice])) + '\n\n').encode())


cli = Path('zig-out/bin/tanit.exe' if os.name == 'nt' else 'zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Model) as server:
    root = Path(home)
    env = {k: v for k, v in os.environ.items() if not k.startswith('TANIT_')}
    env.update(HOME=home, APPDATA=home, TANIT_MODEL='fixture',
               TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions')
    calls = []
    continuation = threading.Event()
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def run(*args, stdin='', code=0):
        calls.clear()
        r = subprocess.run([cli, *args], cwd=root, env=env, input=stdin.encode('utf-8'),
                           capture_output=True, timeout=8)
        r.stdout, r.stderr = r.stdout.decode(), r.stderr.decode()
        assert r.returncode == code, (r.returncode, r.stderr)
        return r.stdout

    try:
        assert run('直接提问') == '完成1\n' and calls[0]['messages'][0]['content'] == '直接提问'
        assert run('--', '--help') == '完成1\n' and calls[0]['messages'][0]['content'] == '--help'
        assert run(stdin='管道\n多行') == '完成1\n' and calls[0]['messages'][0]['content'] == '管道\n多行'
        run('--max-tool-calls', '17', '超限', code=2)
        assert not calls
        (root / '依赖.txt').write_text('依赖内容', encoding='utf-8')
        (root / 'second.txt').write_text('second-file')
        attach = ['--project', '.', '--attach', '依赖.txt', '--attach']
        run(*attach, 'second.txt', '--reasoning-effort', 'low', '--max-output-tokens', '128', '说明')
        content = calls[0]['messages'][0]['content']
        assert content.index('依赖内容') < content.index('second-file') < content.index('说明')
        assert 'tools' not in calls[0] and calls[0]['reasoning_effort'] == 'low'
        assert calls[0]['max_completion_tokens'] == 128 and 'max_tokens' not in calls[0]
        for path, code in [('missing.txt', 1), ('../outside', 1), ('依赖.txt', 2)]:
            run(*attach, path, '说明', code=code)
            assert not calls
        for flags in [('--require-check', 'true'), ('--turn-output-tokens', '0'), ('--reasoning-effort', 'unknown')]:
            run(*flags, '说明', code=2)
            assert not calls
        if os.name == 'posix':
            (root / 'link').symlink_to(root / 'second.txt')
            run(*attach, 'link', '说明', code=1)
            assert not calls
            import pty
            session = root / 'history.json'
            master, slave = pty.openpty()
            try:
                proc = subprocess.Popen([cli, '--session', session], stdin=slave, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, cwd=root, env=env)
                os.write(master, '/help\n/status\n你好\n故障\n//继续\n/status\n/exit\n'.encode())
                stdout, stderr = proc.communicate(timeout=10)
                assert proc.returncode == 0 and stdout.decode() == '完成1\n完成3\n', (stdout, stderr)
                assert '历史 3 轮' in stderr.decode() and b'HTTP 429' in stderr
                assert len(calls) == 3 and calls[-1]['messages'][-1]['content'] == '/继续'
                assert calls[-1]['messages'][1]['content'] == '完成1'
                saved = json.loads(session.read_text())
                assert [t['kind'] for t in saved['outcomes']] == ['complete', 'failed', 'complete']
                assert saved['outcomes'][-1]['tool_failures'] == 0
                for prior in saved['outcomes']:
                    del prior['tool_failures']
                legacy = json.dumps(saved)
                session.write_text(legacy)
                with subprocess.Popen([cli, '--session', session], stdin=slave, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE, cwd=root, env=env) as resumed:
                    os.write(master, b'/status\n/exit\n')
                    stdout, stderr = resumed.communicate(timeout=5)
                    assert resumed.returncode == 0 and not stdout and '未记录' in stderr.decode()
                    assert len(calls) == 3 and session.read_text() == legacy
                run('--session', session, '重启')
                assert calls[0]['messages'][:-1] == saved['messages']
                for failure in ('故障', '服务异常', '未授权'):
                    failed = root / (failure + '.json')
                    run('--session', failed, failure, code=1)
                    assert len(calls) == 1
                    original = failed.read_bytes()
                    os.write(master, b'/status\n/continue\n/exit\n')
                    retry = subprocess.run([cli, '--session', failed], stdin=slave, cwd=root, env=env,
                                           capture_output=True, timeout=5, check=True)
                    if failure == '未授权':
                        assert not retry.stdout and len(calls) == 1 and failed.read_bytes() == original
                    else:
                        assert len(calls) == 2 and retry.stdout.decode().strip() == '完成2'
                        assert calls[-1]['messages'][0]['content'] == failure and 'tools' not in calls[-1]
            finally:
                os.close(master)
                os.close(slave)
        (root / 'large.txt').write_text('original')
        grant = ['--project', '.', '--allow-read', 'large.txt', '--session']
        calls.clear()
        with subprocess.Popen([cli, *grant, 'interrupted.json', '中断续推'], cwd=root, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as active:
            try:
                assert continuation.wait(5) and len(calls) == 2
            finally:
                active.kill()
                active.wait(timeout=4)
        interrupted = json.loads((root / 'interrupted.json').read_text())
        assert interrupted['outcomes'][0]['kind'] == 'stopped'
        guidance, *transcript = calls[1]['messages']
        assert guidance['role'] == 'system' and 'No further tools' in guidance['content']
        assert 'tools' not in calls[1] and interrupted['messages'] == transcript
        if os.name == 'posix':
            master, slave = pty.openpty()
            try:
                # The latest continuation alone fits, but its original goal must not be dropped.
                chained = json.loads(json.dumps(interrupted))
                chained['messages'][0]['content'] = 'A' * 33000
                chained['messages'].append(dict(role='user', content='继续'))
                chained['outcomes'].append(dict(end=len(chained['messages']), kind='stopped', continued=True))
                chain = root / 'chain.json'
                chain.write_text(json.dumps(chained))
                os.write(master, b'/continue\n/exit\n')
                blocked = subprocess.run([cli, '--project', '.', '--session', chain, '--context-kib', '32'],
                                         stdin=slave, cwd=root, env=env, capture_output=True, timeout=5, check=True)
                assert b'ResumeContextMissing' in blocked.stderr and not blocked.stdout and len(calls) == 2
                assert json.loads(chain.read_text()) == chained
            finally:
                os.close(master)
                os.close(slave)
        (root / 'large.txt').write_text('changed')
        run('--project', '.', '--session', 'interrupted.json', '恢复')
        assert len(calls) == 1 and 'tools' not in calls[0]
        assert calls[0]['messages'][:-1] == interrupted['messages']
        assert json.loads(calls[0]['messages'][-2]['content'])['text'] == 'original'
        # A long legacy snapshot stays intact while interrupted turns accumulate in its suffix.
        main = root / 'long.json'
        pending = root / 'long.json.pending'
        base = dict(interrupted, messages=[dict(role='user', content='旧'), dict(role='assistant', content='x' * 1100000)],
                    outcomes=[dict(end=2, kind='complete')], brief=[dict(kind='todo', text='本地待办')])
        original = json.dumps(base).encode()
        main.write_bytes(original)
        for n in (1, 2):
            continuation.clear()
            calls.clear()
            (root / 'large.txt').write_text(f'result-{n}')
            with subprocess.Popen([cli, *grant, main, '--track-changes', '中断续推'], cwd=root, env=env,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) as active:
                try:
                    assert continuation.wait(5) and len(calls) == 2
                finally:
                    active.kill()
                    active.wait(timeout=4)
            assert main.read_bytes() == original and pending.stat().st_size < 4096
            if os.name == 'posix':
                assert pending.stat().st_mode & 0o077 == 0
            delta = json.loads(pending.read_bytes())
            assert delta['changes']['source'] == 'files' and 'result-' not in str(delta['changes'])
            assert 'brief' not in delta and '本地待办' not in str((delta, calls))
            assert delta['from'] == 2 and len(delta['messages']) == 3*n
            assert [o['end'] for o in delta['outcomes']] == [2 + 3*i for i in range(1, n+1)]
            assert all(o['kind'] == 'stopped' for o in delta['outcomes'])
        suffix = pending.read_bytes()
        for bad in (b'{', json.dumps(dict(delta, **{'from': 99})).encode()):
            pending.write_bytes(bad)
            run('--project', '.', '--session', main, '拒绝损坏内容', code=1)
            assert not calls and pending.read_bytes() == bad and main.read_bytes() == original
        pending.write_bytes(suffix)
        run('--project', '.', '--session', main, '--with-brief', '继续')
        assert str(calls).count('本地待办') == 1
        assert len(calls) == 1 and calls[0]['messages'][:-1] == delta['messages'] and 'tools' not in calls[0]
        merged = json.loads(main.read_bytes())
        assert merged['brief'] == base['brief'] and '本地待办' not in str(merged['messages'])
        assert merged['messages'][:8] == base['messages'] + delta['messages'] and not pending.exists()
        # Crash after main publication but before unlink: do not append the same suffix twice.
        pending.write_bytes(suffix)
        run('--project', '.', '--session', main, '再次继续')
        assert len(calls) == 1 and not pending.exists()
        assert json.loads(main.read_bytes())['messages'][:-2] == merged['messages']
        pending.write_bytes(suffix)
        main.write_bytes(original + b' ')
        run('--project', '.', '--session', main, '拒绝错配文件', code=1)
        assert not calls and pending.read_bytes() == suffix and main.read_bytes() == original + b' '
        conflict = run(*grant, 'conflict.json', '保存冲突', '--jsonl', code=1)
        assert json.loads(conflict.splitlines()[-1])['code'] == 'SessionConflict'
        assert len(calls) == 1 and (root / 'conflict.json').read_text() == 'external'
        data = '开头' + '中文"\\\n' * 4600 + '结尾'
        (root / 'large.txt').write_text(data, encoding='utf-8')
        args = ['--jsonl', '--project', '.', '--allow-read', 'large.txt', '--context-kib', '32', '读取']
        denied = run(*args, '--max-tool-calls', '0', code=1)
        assert 'tools' not in calls[0] and len(calls) == 1 and 'ToolsDisabled' in denied
        assert 'ContextTooLarge' in run(*args, code=1) and len(calls) == 1
        trace = run(*args, '--compact-results', '--session', 'large.json')
        assert len(calls) == 2 and json.loads(trace.splitlines()[-1])['ok']
        assert [e['compacted_results'] for e in map(json.loads, trace.splitlines()) if e['type'] == 'request'] == [0, 1]
        excerpt = json.loads(calls[1]['messages'][-1]['content'])['text']
        assert excerpt.startswith('开头') and excerpt.endswith('结尾') and '省略' in excerpt
        # The byte budget applies to the canonical transcript before protocol guidance.
        assert calls[1]['messages'][0] == guidance
        assert len(json.dumps(calls[1]['messages'][1:], ensure_ascii=False, separators=(',', ':')).encode()) <= 32768
        assert json.loads(json.loads((root / 'large.json').read_text())['messages'][2]['content'])['text'] == data
        print('PASS: short command, stdin, turn boundaries, recovery, zero budget and opt-in compaction')
    finally:
        server.shutdown()
