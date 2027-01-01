"""Local-only brief editing, explicit one-turn disclosure and budget isolation on POSIX."""
import json
import os
from pathlib import Path
import pty
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append(body)
        if body.get('tools'):
            call = dict(index=0, id='read-1', type='function',
                        function=dict(name='read_file', arguments=json.dumps({'path': 'sample.txt'})))
            choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
        else:
            choice = dict(delta=dict(content='完成'), finish_reason='stop')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(('data: ' + json.dumps(dict(choices=[choice])) + '\n\n').encode())


cli = Path('zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    root = Path(home)
    session = root / 'brief.json'
    (root / 'sample.txt').write_text('fixture')
    env = dict(HOME=home, PATH='/usr/bin:/bin', TANIT_MODEL='fixture',
               TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions')
    args = [cli, '--project', '.', '--session', session, '--context-kib', '32']
    calls = []
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def terminal(lines):
        calls.clear()
        master, slave = pty.openpty()
        try:
            with subprocess.Popen(args, cwd=root, env=env, stdin=slave, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE) as p:
                os.write(master, (lines + '\n/exit\n').encode())
                out, err = p.communicate(timeout=8)
                assert p.returncode == 0 and b'leaked' not in err, (out, err)
                return err.decode()
        finally:
            os.close(master)
            os.close(slave)

    def send(*flags, prompt='继续', code=0):
        calls.clear()
        r = subprocess.run([*args, '--jsonl', *flags, prompt], env=env, cwd=root, capture_output=True, timeout=8)
        assert r.returncode == code and b'leaked' not in r.stderr, r.stderr
        assert '保留约束' not in r.stdout.decode()
        return [json.loads(line) for line in r.stdout.splitlines()]

    try:
        preview = terminal('/pin 保留约束\n/summary 旧摘要\n/summary 新摘要\n/task 补测试\n/done 3\n/brief')
        assert not calls and '已完成：补测试' in preview and '新摘要' in preview and '旧摘要' not in preview
        data = json.loads(session.read_text())
        assert not data['messages'] and len(data['brief']) == 3
        assert '待办：补测试' in terminal('/reopen 3\n/brief') and not calls
        status = terminal('/status')
        assert '待办 1 项' in status and '保留约束' not in status and not calls
        endpoint = env['TANIT_ENDPOINT']
        env['TANIT_ENDPOINT'] = endpoint.replace('127.0.0.1', 'localhost')
        send('--with-brief', code=1)
        assert not calls
        env['TANIT_ENDPOINT'] = endpoint
        send()
        assert calls[0]['messages'] == [{'role': 'user', 'content': '继续'}]
        data = json.loads(session.read_text())
        data['messages'][1]['content'] = '旧历史' * 12000
        session.write_text(json.dumps(data, ensure_ascii=False))
        events = send('--with-brief', '--allow-read', 'sample.txt')
        assert len(calls) == 2 and events[1]['first'] == 2 and events[0]['brief_bytes'] > 0
        for body in calls:
            text = next(m for m in body['messages'] if m['role'] == 'user')['content']
            assert text.count('保留约束') == 1 and '新摘要' in text and '待办：补测试' in text
            assert '旧历史' not in text and text.endswith('继续')
        saved = json.loads(session.read_text())
        assert saved['messages'][1] == data['messages'][1] and saved['messages'][2]['content'] == '继续'
        assert '保留约束' not in str(saved['messages'])
        terminal('/send 复核\n普通消息')
        assert len(calls) == 2 and '保留约束' in str(calls[0]) and '保留约束' not in str(calls[1])
        assert all('tools' not in body for body in calls)
        recap = terminal('/recap 1\n/pin-turn 1\n/brief')
        assert not calls and '第 1 轮：继续' in recap and '事实：第 1 轮：继续' in recap
        assert '旧历史' not in recap and 'fixture' not in recap
        terminal('/forget 4')
        history = json.loads(session.read_text())
        prefix = '汉🙂' * 48
        history['messages'][0]['content'] = prefix + '截断尾部\n第二行'
        history['messages'][2]['content'] = '短句\n第二行'
        session.write_text(json.dumps(history))
        recap = terminal('/recap\n/pin-turn 1\n/brief')
        assert not calls and prefix + '…' in recap and '短句…' in recap
        assert '截断尾部' not in recap and '第二行' not in recap
        assert json.loads(session.read_text())['brief'][-1]['text'] == '第 1 轮：' + prefix + '…'
        terminal('/forget 4')
        before = session.read_bytes()
        assert 'InvalidBrief' in terminal('/recap 0\n/pin-turn 999') and not calls
        assert session.read_bytes() == before
        assert send('--with-brief', prompt='x' * 32700, code=1)[-1]['code'] == 'ContextTooLarge'
        assert not calls and session.read_bytes() == before
        assert 'InvalidBrief' in terminal('/done 1\n/forget 99') and session.read_bytes() == before
        terminal('/forget 3\n/forget 2\n/forget 1')
        assert not calls and not json.loads(session.read_text()).get('brief')
        send('--with-brief', code=1)
        assert not calls
        bad = json.dumps(dict(data, messages=[], outcomes=[], merged=[0] * 16))
        session.write_text(bad)
        send(code=1)
        assert not calls and session.read_text() == bad
        for invalid in ([dict(kind='fact', text='a'*8193)], [dict(kind='todo', text='x')]*25,
                        [dict(kind='summary', text='x')]*2, [dict(kind='fact', text='\x1b[2J')]):
            bad = json.dumps(dict(saved, brief=invalid))
            session.write_text(bad)
            send(code=1)
            assert not calls and session.read_text() == bad
        print('PASS: private brief, task state, explicit disclosure, pruning, tool continuation and malformed snapshots')
    finally:
        server.shutdown()
