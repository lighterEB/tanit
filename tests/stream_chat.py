"""Exercise a running macOS window against a loopback Chat Completions fixture."""
import json
import os
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


class Endpoint(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        requests.append((self.path, self.headers.get('Authorization'), payload))
        turn = len(requests)
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Transfer-Encoding', 'chunked')
        self.end_headers()
        text = '中文片段' if turn == 1 else '继续成功'
        data = (': ping\r\n\r\ndata: {"choices":[{"delta":{"content":"' + text + '"}}]}\r\n\r\n').encode()
        split = data.index(text.encode()) + 1
        for chunk in (data[:split], data[split:]):
            self.wfile.write(b'%x\r\n' % len(chunk) + chunk + b'\r\n')
        if turn == 1:
            self.connection.settimeout(5)
            if self.connection.recv(1) == b'':
                closed.append(time.time())
            self.close_connection = True
        else:
            self.wfile.write(b'e\r\ndata: [DONE]\n\n\r\n0\r\n\r\n')


requests, closed = [], []
with ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server, tempfile.TemporaryDirectory() as tmp:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = dict(os.environ, HOME=tmp, TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions',
               TANIT_MODEL='local-test', TANIT_API_KEY='fixture')
    partial, stopped, final = [Path(tmp) / name for name in ('partial', 'stopped', 'final')]
    steps = (f'wait:0.5;tap:输入消息;type:开始;tap:新建对话;tap:新建对话;axpress:发送;wait:0.8;ax:{partial};'
             f'tap:停止;wait:0.4;ax:{stopped};tap:local-test;type:next;tap:应用;'
             f'tap:输入消息;type:继续;key:enter;wait:0.8;ax:{final};menukey:q')
    try:
        subprocess.run(['zig-out/bin/tanit-desktop', '--nanoui-play=' + steps], env=env,
                       check=True, timeout=18)
    finally:
        server.shutdown()
    assert '中文片段' in partial.read_text() and '停止' in partial.read_text()
    assert '中文片段' in stopped.read_text() and '已停止' in stopped.read_text()
    assert '继续成功' in final.read_text() and '发送' in final.read_text()
    saved = json.loads((Path(tmp) / 'Library/Application Support/Tanit/sessions.json').read_text())
    thread, = saved['threads']
    assert not thread['draft'] and not thread['interrupted']
    assert thread['messages'] == requests[1][2]['messages'] + [dict(role='assistant', content='继续成功')]
    assert thread['outcomes'][0]['kind'] == 'stopped'
    assert len(closed) == 1 and len(requests) == 2
    # NanoUI 0.16.3 waits 500 ms after ax and holds taps for 140 ms.
    # Measure the whole interval, not a claimed click-to-close latency.
    interval = closed[0] - partial.stat().st_mtime
    assert 0 <= interval < 1.2, interval
    for (path, auth, body), model in zip(requests, ('local-test', 'next')):
        assert path == '/v1/chat/completions' and auth == 'Bearer fixture'
        assert body['stream'] is True and body['model'] == model, body['model']
    assert requests[1][2]['messages'] == [dict(role='user', content='开始'),
                                         dict(role='assistant', content='中文片段'),
                                         dict(role='user', content='继续')]
    print(f'PASS: partial AX dump to socket close {interval:.3f}s; two user sends, two POSTs')
