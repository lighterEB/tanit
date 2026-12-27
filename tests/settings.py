"""Exercise configuration and restart with an isolated macOS home and loopback endpoint."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def do_GET(self):
        listings.append((self.path, self.headers.get('Authorization')))
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"other"},{"id":"local-test","object":"model"}]}')

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        requests.append((self.path, self.headers.get('Authorization'), payload))
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"OK"}}]}\n\ndata: [DONE]\n\n')


requests = []
listings = []
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    env = dict(os.environ, HOME=home)
    for name in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(name, None)
    url = f'http://127.0.0.1:{server.server_port}/v1/chat/completions'
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def run(steps):
        subprocess.run(['zig-out/bin/tanit', f'--nanoui-snapshot={home}/settings-test.png',
                        '--nanoui-script=' + steps], env=env, check=True, timeout=12)

    try:
        run('click:输入消息;type:保留草稿;click:设置;click:https://example.com/v1/chat/completions;'
            f'type:{url};click:API 密钥;click:仅本次运行使用;type:fixture;click:发现模型;live:0.5;click:local-test;click:32 KiB;'
            'click:测试连接;live:0.5;click:保存配置;live:0.3;click:自定义;click:https://example.com/v1/chat/completions;'
            f'type:{url.replace("/v1/", "/second/v1/")};click:输入模型 ID;type:second-model;click:API 密钥;'
            'click:仅本次运行使用;type:second-key;click:512 KiB;click:请求 Token 用量;click:测试连接;live:0.4;click:保存配置;live:0.4;'
            f'click:local-test · {url};click:保存配置;live:0.4;click:返回对话;click:保留草稿;key:enter;live:0.5')
        saved = Path(home) / 'Library/Application Support/Tanit/settings.json'
        assert json.loads(saved.read_text()) == {'endpoint': url, 'model': 'local-test', 'bearer': True,
                                                 'tools': False, 'include_usage': False, 'context_kib': 32, 'others': [{
                                                     'endpoint': url.replace('/v1/', '/second/v1/'),
                                                     'include_usage': True,
                                                     'model': 'second-model', 'tools': False, 'bearer': True, 'context_kib': 512}]}
        assert requests[1] == ('/second/v1/chat/completions', 'Bearer second-key', {
            'model': 'second-model', 'stream': True,
            'stream_options': {'include_usage': True},
            'messages': [{'role': 'user', 'content': '请只回复：你好'}]})
        requests.pop(1)
        # An environment credential without an explicit URL must not go to a saved host.
        env['TANIT_API_KEY'] = 'unbound-fixture'
        run('click:设置;click:模型与端点;click:发现模型;live:0.3;click:测试连接;live:0.3;'
            'click:无认证;click:发现模型;live:0.5;click:保存配置;live:0.3;click:返回对话;click:输入消息;type:重启;key:enter;live:0.5')
        history = saved.with_name('sessions.json').read_text()
        assert all(value not in history for value in ('fixture', 'second-key', '请只回复：你好', 'Authorization'))
        assert json.loads(saved.read_text())['context_kib'] == 32
        sent = json.loads(history)['threads'][0]['requests']
        assert [r['end'] for r in sent] == [1, 3]
    finally:
        server.shutdown()
    assert listings == [('/v1/models', 'Bearer fixture'), ('/v1/models', None)], listings
    assert len(requests) == 3, len(requests)
    for (path, auth, body), message, key in zip(requests, ('请只回复：你好', '保留草稿', '重启'),
                                               ('Bearer fixture', 'Bearer fixture', None)):
        assert path == '/v1/chat/completions' and auth == key
        assert body['stream'] and body['model'] == 'local-test'
        expected = [{'role': 'user', 'content': message}]
        if message == '重启':
            expected = [{'role': 'user', 'content': '保留草稿'}, {'role': 'assistant', 'content': 'OK'}] + expected
        assert body['messages'] == expected, body['messages']
    print('PASS: isolated probe, saved profile, draft preserved, restart without key')
