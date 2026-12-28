"""Restart after a truncated reply and an HTTP failure; never resend on recovery."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def do_POST(self):
        requests.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
        if len(requests) == 2:
            self.send_response(429)
            self.end_headers()
            self.wfile.write(b'private-provider-error')
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        if len(requests) == 3:
            self.wfile.write(b'data: {"choices":[{"delta":{"content":"unfinished"}}]}\n\n')
            self.connection.settimeout(15)
            self.connection.recv(1)
            return
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"partial"},"finish_reason":"length"}]}\n\n')


requests = []
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    env = dict(os.environ, HOME=home, TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions',
               TANIT_MODEL='fixture', TANIT_API_KEY='fixture-only-key')
    threading.Thread(target=server.serve_forever, daemon=True).start()
    ax = Path(home) / 'recovered'
    try:
        steps = ('click:输入消息;type:截断场景;key:enter;live:0.5;'
                 'click:输入消息;type:错误场景;key:enter;live:0.5')
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/failure.png', '--nanoui-script=' + steps],
                       env=env, check=True, timeout=12)
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-play=wait:0.5;ax:{ax};menukey:q'], env=env, check=True, timeout=12)
        trace = ax.read_text()
        assert len(requests) == 2 and 'partial' in trace
        assert '已截断' in trace and 'HTTP 429' in trace, trace[-1100:]
        sessions = Path(home) / 'Library/Application Support/Tanit/sessions.json'
        saved = sessions.read_text()
        assert 'private-provider-error' not in saved and 'fixture-only-key' not in saved
        # Kill only after the in-flight reply has reached the atomic checkpoint.
        steps = 'wait:0.5;tap:输入消息;type:意外中断;key:enter;wait:30'
        with subprocess.Popen(['zig-out/bin/tanit-desktop', '--nanoui-play=' + steps], env=env) as app:
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    thread = json.loads(sessions.read_text())['threads'][0]
                    if thread['interrupted'] and thread['messages'][-1]['content'] == 'unfinished':
                        break
                    time.sleep(0.1)
                else:
                    raise AssertionError('missing in-flight checkpoint')
            finally:
                app.kill()
        ax.unlink()
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-play=wait:0.8;ax:{ax};menukey:q'], env=env, check=True, timeout=12)
        trace = ax.read_text()
        assert 'unfinished' in trace and '已停止' in trace, trace[-1100:]
        assert len(requests) == 3, 'unexpected replay after crash'
        assert json.loads(sessions.read_text())['threads'][0]['messages'] == thread['messages']
        print('PASS: truncation, HTTP status and interrupted partial text survived restart without retry')
    finally:
        server.shutdown()
