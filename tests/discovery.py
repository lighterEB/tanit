"""Cancel a blocked model listing and reject redirects in a running native window."""
import os
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def do_GET(self):
        calls.append((self.path, self.headers.get('Authorization')))
        if len(calls) == 1:
            self.connection.settimeout(4)
            if self.connection.recv(1) == b'':
                disconnected.set()
        elif len(calls) == 2:
            self.send_response(302)
            self.send_header('Location', '/wrong-target')
            self.end_headers()
        else:
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"data":[{"id":"recovered-model"}]}')


calls = []
disconnected = threading.Event()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    env = dict(os.environ, HOME=home, TANIT_API_KEY='scoped', TANIT_MODEL='initial',
               TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/prefix/v1/chat/completions')
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        steps = ('click:设置;click:供应商与模型;click:发现模型;live:0.5;click:取消发现;live:0.4;'
                 'click:发现模型;live:0.5;click:发现模型;live:0.5;click:recovered-model;click:保存配置;live:0.5')
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/discovery.png',
                        '--nanoui-script=' + steps], env=env, check=True, timeout=15)
    finally:
        server.shutdown()
    assert disconnected.is_set(), 'the silent listing did not disconnect'
    assert calls == [('/prefix/v1/models', 'Bearer scoped')] * 3, calls
    import json
    from pathlib import Path
    saved = Path(home) / 'Library/Application Support/Tanit/settings.json'
    data = json.loads(saved.read_text())
    assert data['endpoint'] == '' and data['model'] == ''
    assert data['others'][0]['model'] == 'recovered-model'
    assert 'scoped' not in saved.read_text()
    print('PASS: silent listing canceled, redirect refused, next listing selected')
