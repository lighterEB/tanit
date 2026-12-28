"""Native macOS route regression. Neither server forwards to an external address."""
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle_request(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        auth = self.headers.get('Authorization')
        basic = self.headers.get('Proxy-Authorization')
        expected = 'Basic ' + base64.b64encode(b'proxy-user:proxy-fixture').decode()
        self.server.events.append((self.command, self.path, auth == 'Bearer api-fixture' if auth else None,
                                   basic == expected if basic else None, bool(body)))
        if self.server.behavior == 'stall':
            start = time.monotonic()
            self.connection.settimeout(16)
            if self.connection.recv(1) == b'':
                durations.append(time.monotonic() - start)
            return
        if self.server.behavior == 'deny' or self.command == 'CONNECT':
            self.send_error(407)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream' if body else 'application/json')
        self.end_headers()
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"ok"}}]}\n\ndata: [DONE]\n\n'
                         if body else b'{"data":[{"id":"fixture"}]}')

    do_GET = do_POST = do_CONNECT = handle_request


durations = []
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Handler) as target, \
        ThreadingHTTPServer(('127.0.0.1', 0), Handler) as proxy:
    for server in (target, proxy):
        server.behavior = 'ok'
        server.events = []
        threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://127.0.0.1:{target.server_port}/v1/chat/completions'
    listing = url.replace('chat/completions', 'models')
    env = dict(os.environ, HOME=home, TANIT_ENDPOINT=url, TANIT_MODEL='fixture', TANIT_API_KEY='api-fixture')
    saved = Path(home) / 'Library/Application Support/Tanit/settings.json'
    net = 'click:设置;click:网络与代理;'
    manual = (f'click:手动代理;click:proxy.example.com;type:127.0.0.1;click:8080;type:{proxy.server_port};'
              'click:代理认证;click:代理用户名;type:proxy-user;click:代理密码;type:proxy-fixture;')
    apply = 'click:应用网络设置;live:0.5;'
    chat = 'click:返回对话;click:输入消息;type:你好;key:enter;live:0.6'

    def run(steps):
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/proxy.png',
                        '--nanoui-script=resize:1160x1100;' + steps], env=env, check=True, timeout=30)

    try:
        run(net + manual + 'click:测试草稿;live:0.5;click:返回对话;click:放弃更改;'
            'click:输入消息;type:直连;key:enter;live:0.5')
        assert not saved.exists()
        assert proxy.events == [('GET', listing, None, True, False)], proxy.events
        direct = ('POST', '/v1/chat/completions', True, None, True)
        assert target.events == [direct], target.events
        run(net + manual + apply + 'click:供应商与模型;click:发现模型;live:0.5;click:收起列表;'
            'live:0.2;click:测试连接;live:0.6;' + chat)
        post = ('POST', url, True, True, True)
        assert proxy.events[1:] == [('GET', listing, True, True, False), post, post], proxy.events
        assert target.events == [direct]
        assert json.loads(saved.read_text())['network']['mode'] == 'manual'
        for path in saved.parent.glob('*.json'):
            assert all(secret not in path.read_text() for secret in ('api-fixture', 'proxy-fixture', 'Proxy-Authorization'))
        # Restart cannot reuse the proxy password. Restore it only through the form.
        run(net + 'click:测试草稿;live:0.4;click:代理密码;type:proxy-fixture;'
            'click:localhost, 127.0.0.1;type:127.0.0.1;' + apply + chat)
        assert target.events == [direct, direct] and len(proxy.events) == 4, (target.events, proxy.events)
        proxy.behavior = 'deny'
        run(net + 'click:直连;' + apply + manual + apply + chat)
        assert proxy.events[4:] == [post] and len(target.events) == 2, proxy.events
        env['TANIT_ENDPOINT'] = 'https://model.invalid/v1/chat/completions'
        run(net + 'click:代理密码;type:proxy-fixture;' + apply + 'click:供应商与模型;click:测试连接;live:0.6')
        connect = ('CONNECT', 'model.invalid:443', None, True, False)
        assert proxy.events[5:] == [connect], proxy.events
        proxy.behavior = 'stall'
        run(net + 'click:代理密码;type:proxy-fixture;click:测试草稿;live:0.6;click:取消测试;live:0.5;'
            'click:测试草稿;live:11.0')
        assert proxy.events[6:] == [connect, connect] and len(target.events) == 2, proxy.events
        assert len(durations) == 2 and durations[0] < 3 and 9 <= durations[1] < 11, durations
        print('PASS: draft isolation, discovery, probe, chat, proxy auth, bypass, rejection, CONNECT, cancel and timeout')
    finally:
        proxy.shutdown()
        target.shutdown()
