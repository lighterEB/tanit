"""Restart after a truncated reply and an HTTP failure; never resend on recovery."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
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
        subprocess.run(['zig-out/bin/tanit', f'--nanoui-snapshot={home}/failure.png', '--nanoui-script=' + steps],
                       env=env, check=True, timeout=12)
        subprocess.run(['zig-out/bin/tanit', f'--nanoui-play=wait:0.5;ax:{ax};menukey:q'], env=env, check=True, timeout=12)
        trace = ax.read_text()
        assert len(requests) == 2 and 'partial' in trace
        assert '已截断' in trace and 'HTTP 429' in trace, trace[-1100:]
        saved = (Path(home) / 'Library/Application Support/Tanit/sessions.json').read_text()
        assert 'private-provider-error' not in saved and 'fixture-only-key' not in saved
        print('PASS: truncation, HTTP status and partial text survived restart without retry')
    finally:
        server.shutdown()
