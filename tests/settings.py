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
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/settings-test.png',
                        '--nanoui-script=resize:1160x1120;' + steps], env=env, check=True, timeout=22)

    try:
        run('click:设置;resize:600x780;click:搜索设置;type:proxy;key:enter;click:手动代理;'
            'click:返回对话;click:放弃更改;click:输入消息')
        saved = Path(home) / 'Library/Application Support/Tanit/settings.json'
        saved.parent.mkdir(parents=True, exist_ok=True)
        old = json.dumps({'endpoint': url, 'model': 'same', 'others': [
            {'endpoint': url.replace('/v1/', '/second/v1/'), 'model': 'same'}]})
        saved.write_text(old)
        backup = saved.with_name('settings.json.v1')
        backup.write_text('different original')
        def switch():
            label = 'same · ' + url.replace('/v1/', '/second/v1/')
            steps = ('wait:0.5;axpress:设置;wait:0.3;axpress:供应商与模型;wait:0.3;'
                     f'axpress:{label};wait:0.3;axpress:设为当前;wait:0.7;menukey:q')
            subprocess.run(['zig-out/bin/tanit-desktop', '--nanoui-play=' + steps], env=env, check=True, timeout=15)
        switch()
        assert saved.read_text() == old and backup.read_text() == 'different original'
        backup.unlink()
        switch()
        migrated = json.loads(saved.read_text())
        assert migrated['endpoint'] == url.replace('/v1/', '/second/v1/')
        assert migrated['others'][0]['endpoint'] == url and backup.read_text() == old
        saved.unlink()
        backup.unlink()
        run('click:设置;click:OpenAI;click:高级选项;click:Ollama;click:Anthropic;'
            'click:常规;click:供应商与模型;click:OpenAI;click:Chat Completions;click:Responses;click:Responses;click:Chat Completions;'
            'click:返回对话;click:输入消息')
        assert not saved.exists() and not requests and not listings
        for protocol, label, suffix in [('responses', 'Responses', 'responses'),
                                        ('anthropic', 'Anthropic Messages', 'messages')]:
            run('click:设置;resize:600x980;click:选择或添加供应商;click:自定义;'
                f'click:可选，例如团队网关;type:测试网关;click:Chat Completions;click:{label};click:https://example.com/v1/{suffix};'
                f'type:{url.rsplit("/chat/completions", 1)[0]};click:输入模型 ID;type:fixture;'
                'click:保存配置;live:0.5;click:设为当前;live:0.5;click:返回对话;click:输入消息')
            entry = json.loads(saved.read_text())
            assert entry['name'] == '测试网关' and entry['protocol'] == protocol
            assert entry['endpoint'] == url.replace('chat/completions', suffix)
            run('click:设置;click:供应商与模型;click:返回对话;click:输入消息')
            assert not requests and not listings
            saved.unlink()
        run('click:设置;click:输入模型 ID;type:unsaved;click:返回对话;click:继续编辑;'
            'click:unsaved;click:常规;click:放弃更改;click:返回对话')
        assert not saved.exists() and not requests and not listings
        run('click:输入消息;type:保留草稿;click:新建对话;click:新建对话;live:0.5')
        drafts = json.loads(saved.with_name('sessions.json').read_text())['threads']
        assert [t['draft'] for t in drafts] == ['保留草稿']
        run('click:保留草稿;click:设置;click:https://example.com/v1/chat/completions;'
            f'type:{url};click:API 密钥;click:仅本次运行使用;type:old-key;click:发现模型;live:0.5;'
            f'click:{url};type:{url.replace("/v1/", "/second/v1/")};live:0.3;click:发现模型;live:0.3;'
            'click:返回对话;key:escape;click:返回对话;at:40,100;click:返回对话;click:放弃更改')
        assert listings == [('/v1/models', 'Bearer old-key')] and not requests and not saved.exists()
        listings.clear()
        run('click:保留草稿;click:设置;click:https://example.com/v1/chat/completions;'
            f'type:{url};click:API 密钥;click:仅本次运行使用;type:fixture;click:发现模型;live:0.5;click:local-test;click:高级选项;click:32 KiB;'
            'click:测试连接;live:0.5;click:保存配置;live:0.4;click:设为当前;live:0.4;'
            'click:其他模型 ID;type:alt;click:添加模型;click:保存配置;live:0.4;click:自定义;click:https://example.com/v1/chat/completions;'
            f'type:{url.replace("/v1/", "/second/v1/")};click:输入模型 ID;type:second-model;click:API 密钥;'
            'click:仅本次运行使用;type:second-key;click:高级选项;click:512 KiB;click:请求 Token 用量;click:测试连接;live:0.4;click:保存配置;live:0.4;'
            'click:返回对话;click:保留草稿;key:enter;live:0.5')
        assert json.loads(saved.read_text()) == {'endpoint': url, 'model': 'local-test', 'bearer': True,
                                                 'version': 2, 'models': ['local-test', 'alt'],
                                                 'protocol': 'chat', 'name': '',
                                                 'network': {'mode': 'direct', 'host': '', 'port': 8080, 'bypass': '', 'username': ''},
                                                 'tools': False, 'include_usage': False, 'context_kib': 32, 'others': [{
                                                     'endpoint': url.replace('/v1/', '/second/v1/'),
                                                     'include_usage': True, 'models': ['second-model'],
                                                     'protocol': 'chat', 'name': '',
                                                     'model': 'second-model', 'tools': False, 'bearer': True, 'context_kib': 512}]}
        assert requests[1] == ('/second/v1/chat/completions', 'Bearer second-key', {
            'model': 'second-model', 'stream': True,
            'stream_options': {'include_usage': True},
            'messages': [{'role': 'user', 'content': '请只回复：你好'}]})
        requests.pop(1)
        # An environment credential without an explicit URL must not go to a saved host.
        env['TANIT_API_KEY'] = 'unbound-fixture'
        run('click:设置;click:供应商与模型;click:发现模型;live:0.3;click:测试连接;live:0.3;'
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
