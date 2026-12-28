"""Exercise endpoint isolation and restart in the native macOS application."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append((self.path, [m['content'] for m in payload['messages']]))
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        if calls[-1][1][-1] == '中断测试':
            self.wfile.write(b'data: {"choices":[{"delta":{"content":"partial"}}]}\n\n')
            self.connection.settimeout(5)
            if self.connection.recv(1) == b'':
                closed.set()
            return
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"OK"},"finish_reason":"stop"}],'
                         b'"usage":{"prompt_tokens":13,"completion_tokens":0,"total_tokens":13}}\n\n')


closed = threading.Event()
calls = []
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    env = dict(os.environ, HOME=home)
    for name in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(name, None)
    folder = Path(home) / 'Library/Application Support/Tanit'
    folder.mkdir(parents=True)
    first = f'http://127.0.0.1:{server.server_port}/first/chat/completions'
    other = first.replace('/first/', '/other/')
    (folder / 'settings.json').write_text(json.dumps({'endpoint': first, 'model': 'one',
        'others': [{'endpoint': other, 'model': 'two'}]}))
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def run(steps):
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/session.png',
                        '--nanoui-script=' + steps], env=env, check=True, timeout=15)

    try:
        original = (folder / 'settings.json').read_bytes()
        run('click:输入消息;type:第一段;key:enter;live:0.5;click:设置;click:供应商与模型;'
            'click:two;click:设为当前;live:0.4;click:返回对话;'
            'click:输入消息;type:保留草稿;key:enter;live:0.5')
        assert calls == [('/first/chat/completions', ['第一段'])], calls
        assert (folder / 'settings.json.v1').read_bytes() == original
        assert json.loads((folder / 'settings.json').read_text())['version'] == 2
        saved = folder / 'sessions.json'
        assert saved.stat().st_mode & 0o077 == 0
        details = Path(home) / 'details'
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-play=wait:0.4;axpress:发送详情 · one · 1 条消息;wait:0.4;ax:{details};menukey:q'],
                       env=env, check=True, timeout=12)
        trace = details.read_text()
        assert f'目标：http://127.0.0.1:{server.server_port}' in trace and '第 1 至 1 条消息' in trace, trace[-1300:]
        assert other not in trace and '模型：one' in trace
        assert '供应商报告的 Token：输入 13 · 输出 0 · 总计 13' in trace, trace[-1400:]
        assert json.loads(saved.read_text())['threads'][0]['draft'] == '保留草稿'
        run('click:保留草稿;key:enter;live:0.3;click:新建对话;click:输入消息;type:第二段;key:enter;live:0.5;'
            'click:输入消息;type:另一草稿;click:设置;click:深色;click:大号;click:流式输出自动跟随底部;click:返回对话;live:0.8')
        assert calls == [('/first/chat/completions', ['第一段']), ('/other/chat/completions', ['第二段'])], calls
        data = json.loads(saved.read_text())
        assert data['active'] == 1 and data['dark'] and not data['follow'], data
        assert data['reading_size'] == 17 and not data['send_modified']
        assert [t['draft'] for t in data['threads']] == ['保留草稿', '另一草稿']
        run('click:另一草稿;key:enter;live:0.5')
        assert len(json.loads(saved.read_text())['threads'][1]['messages']) == 4
        subprocess.run(['zig-out/bin/tanit-desktop', '--nanoui-play=wait:0.5;axpress:删除对话;wait:0.4;tap:确认删除;wait:0.8;menukey:q'],
                       env=env, check=True, timeout=16)
        assert calls[-1] == ('/other/chat/completions', ['第二段', 'OK', '另一草稿']), calls
        assert len(json.loads(saved.read_text())['threads']) == 1
        run('click:设置;click:供应商与模型;click:one;click:设为当前;live:0.4;'
            'click:返回对话;click:保留草稿;key:enter;live:0.5')
        assert calls[-1] == ('/first/chat/completions', ['第一段', 'OK', '保留草稿']), calls
        assert (folder / 'settings.json.v1').read_bytes() == original
        before = saved.read_bytes()
        with (folder / 'sessions.lock').open('r+') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            run('click:输入消息;type:并发窗口;live:0.8')
            assert saved.read_bytes() == before
        run('click:新建对话;click:输入消息;type:中断测试;key:enter;live:0.7')
        assert closed.wait(2), 'shutdown left the request open'
        partial = json.loads(saved.read_text())['threads'][-1]
        assert partial['interrupted'] and partial['messages'][-1] == {'role': 'assistant', 'content': 'partial'}
        run('click:输入消息;type:恢复;key:enter;live:0.5')
        assert calls[-1] == ('/first/chat/completions', ['中断测试', 'partial', '恢复']), calls
        data = json.loads(saved.read_text())
        thread = data['threads'][data['active']]
        original = thread['messages']
        thread['messages'] = [{'role': 'user', 'content': '旧轮次'},
                              {'role': 'assistant', 'content': '旧' * 44000}] + original
        thread.pop('requests')  # Legacy snapshot: no request metadata or outcomes.
        thread.pop('outcomes')
        saved.write_text(json.dumps(data))
        run('click:输入消息;type:短消息;key:enter;live:0.6')
        assert calls[-1][1] == [m['content'] for m in original] + ['短消息']
        restored = json.loads(saved.read_text())['threads'][data['active']]
        assert restored['messages'][:2] == thread['messages'][:2]
        assert restored['requests'][0]['first'] == 2
        assert restored['requests'][0]['end'] == len(original) + 3
        assert not restored['requests'][0]['tools']
        assert '/first/chat/completions' not in saved.read_text()
        config = json.loads((folder / 'settings.json').read_text())
        config['context_kib'] = 32
        (folder / 'settings.json').write_text(json.dumps(config))
        thread['messages'][1]['content'] = '旧' * 12000
        thread['draft'] = '预算核对'
        saved.write_text(json.dumps(data))
        preview = Path(home) / 'budget'
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-play=wait:0.4;ax:{preview};axpress:发送;wait:0.6;menukey:q'],
                       env=env, check=True, timeout=12)
        assert '将省略最早 2 条消息' in preview.read_text()
        assert calls[-1][1] == [m['content'] for m in original] + ['预算核对']
        assert json.loads(saved.read_text())['threads'][data['active']]['requests'][-1]['first'] == 2
        count = len(calls)
        thread['draft'] = '超' * 12000
        saved.write_text(json.dumps(data))
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-play=wait:0.4;axpress:发送;wait:0.4;ax:{preview};menukey:q'],
                       env=env, check=True, timeout=12)
        assert '超过 32 KiB' in preview.read_text() and len(calls) == count
        assert json.loads(saved.read_text())['threads'][data['active']]['draft'] == thread['draft']
        saved.write_bytes(b'{broken')
        run('click:输入消息;type:不得覆盖;live:0.8')
        assert saved.read_bytes() == b'{broken'
        print('PASS: endpoint isolation, drafts, preferences, restart, deletion, damaged file protection')
    finally:
        server.shutdown()
