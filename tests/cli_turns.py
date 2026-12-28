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
        if last['content'] == '故障':
            self.send_response(429)
            self.end_headers()
            return
        if last['content'] == '读取':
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
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def run(*args, stdin='', code=0):
        calls.clear()
        r = subprocess.run([cli, *args], cwd=root, env=env, input=stdin, encoding='utf-8',
                           capture_output=True, timeout=8)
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
                run('--session', session, '重启')
                assert calls[0]['messages'][:-1] == saved['messages']
            finally:
                os.close(master)
                os.close(slave)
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
        assert len(json.dumps(calls[1]['messages'], ensure_ascii=False, separators=(',', ':')).encode()) <= 32768
        assert json.loads(json.loads((root / 'large.json').read_text())['messages'][2]['content'])['text'] == data
        print('PASS: short command, stdin, turn boundaries, recovery, zero budget and opt-in compaction')
    finally:
        server.shutdown()
