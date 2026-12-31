"""Exercise the CLI with a loopback-only model and Streamable HTTP MCP peer."""
import json
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


version = '2025-06-18'
token = 'fixture-only-bearer'
sid = 'fixture-only-session'
requests = []
models = []


class Peer(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body=b'', mime='application/json', status=200, session=False):
        self.send_response(status)
        if session:
            self.send_header('Mcp-Session-Id', sid)
        if status == 307:
            self.send_header('Location', '/redirected')
        self.send_header('Content-Type', mime + '; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def check_headers(self):
        assert self.path == '/mcp'
        assert self.headers['Authorization'] == 'Bearer ' + token
        assert self.headers['Mcp-Session-Id'] == sid
        assert self.headers['MCP-Protocol-Version'] == version

    def do_DELETE(self):
        self.check_headers()
        requests.append('DELETE')
        self.reply(status=405)

    def do_POST(self):
        msg = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if self.path == '/model':
            models.append(msg)
            if msg['messages'][-1]['role'] == 'tool':
                choice = dict(delta=dict(content='完成'), finish_reason='stop')
            else:
                fn = dict(name='mcp_call', arguments=json.dumps(dict(name='echo', arguments=dict(text='hi'))))
                call = dict(index=0, id='c1', type='function', function=fn)
                choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
            return self.reply(('data: ' + json.dumps(dict(choices=[choice])) + '\n\n').encode(), 'text/event-stream')
        method = msg['method']
        requests.append(method)
        assert self.path == '/mcp' and msg['jsonrpc'] == '2.0'
        assert self.headers['Authorization'] == 'Bearer ' + token
        assert self.headers['Content-Type'] == 'application/json'
        assert set(map(str.strip, self.headers['Accept'].split(','))) == {'application/json', 'text/event-stream'}
        if method == 'initialize':
            assert 'Mcp-Session-Id' not in self.headers and msg['params']['protocolVersion'] == version
            if mode == 'redirect':
                return self.reply(status=307)
            result = dict(protocolVersion=version, capabilities=dict(tools={}), serverInfo=dict(name='peer', version='1'))
            return self.reply(json.dumps(dict(jsonrpc='2.0', id=msg['id'], result=result)).encode(), session=True)
        self.check_headers()
        if method == 'notifications/initialized':
            assert 'id' not in msg
            return self.reply(status=200 if mode == 'bad-ack' else 202)
        if method == 'tools/list':
            names = ('hidden',) if 'tools/call' in requests else ('echo', 'hidden')
            result = dict(tools=[dict(name=name, inputSchema=dict(type='object')) for name in names])
        else:
            assert method == 'tools/call' and msg['params'] == dict(name='echo', arguments=dict(text='hi'))
            result = dict(content=[dict(type='text', text='peer:hi')])
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream; charset=utf-8')
        self.send_header('Transfer-Encoding', 'chunked')
        self.end_headers()
        def chunk(data):
            self.wfile.write(b'%x\r\n' % len(data) + data + b'\r\n')
        chunk(b': heartbeat\r\n\r\ndata: {"jsonrpc":"2.0","method":"notifications/message"}\n\n')
        if method == 'tools/call':
            chunk(b'data: {"jsonrpc":"2.0","method":"notifications/tools/list_changed"}\n\n')
        if mode == 'timeout':
            time.sleep(4)
            return
        if mode == 'oversize':
            chunk(b':' + b'x' * (1024 * 1024) + b'\n')
        ident = -1 if mode == 'wrong-id' else msg['id']
        chunk(b'event: message\r\ndata: {"jsonrpc":"2.0",\r\nda')
        chunk(('ta: "id":%d,"result":%s}\r\n\r\n' % (ident, json.dumps(result))).encode())
        # Do not end the stream: the client must finish on the matching reply.
        self.connection.settimeout(5)
        try:
            self.connection.recv(1)
        except ConnectionResetError:
            # Refusing the oversized event can leave unread bytes on the socket.
            if mode != 'oversize':
                raise


def interact(line=None, approve=None):
    if line:
        os.write(master, (line + '\n').encode())
    output = b''
    deadline = time.monotonic() + 7
    while not output.endswith('你 > '.encode()):
        assert select.select([master], [], [], max(0, deadline - time.monotonic()))[0]
        output += os.read(master, 8192)
        code = re.search('输入 ([a-f0-9]{6}) 并回车'.encode(), output)
        if code and approve is not None:
            os.write(master, (code[1] if approve else b'no') + b'\n')
            approve = None
    assert approve is None and token.encode() not in output and sid.encode() not in output
    return output.decode()


cli = Path(sys.argv[1] if len(sys.argv) > 1 else 'zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Peer) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f'http://127.0.0.1:{server.server_port}'
    cfg = Path(home) / '.config/tanit'
    for folder in ('mcp', 'agents'):
        (cfg / folder).mkdir(parents=True)
    (cfg / 'agents/review.json').write_text(json.dumps(dict(instructions='ROLE', tools=[], model='fixture', mcp=True)))
    (cfg / 'mcp/test.json').write_text(json.dumps(dict(url=origin + '/mcp', tools=['echo'], timeout=2,
                                                     token_env='TANIT_MCP_TEST')))
    env = dict(HOME=home, PATH='/usr/bin:/bin', TANIT_MCP_TEST=token, TANIT_MODEL='fixture',
               TANIT_API_KEY='model-only', TANIT_ENDPOINT=origin + '/model')
    master, slave = pty.openpty()
    session = Path(home) / 'state.json'
    proc = subprocess.Popen([cli, '--project', '.', '--session', session, '--agent', 'review', '--mcp', 'test'],
                            cwd=home, env=env, stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    try:
        mode = 'ok'
        interact()
        assert 'TANIT_MCP_TEST' in interact('/mcp connect', False) and not requests
        assert '已连接' in interact('/mcp connect', True)
        assert 'hidden' not in interact('/mcp tools')
        interact('hello', True)
        assert json.loads(models[-1]['messages'][-1]['content']) == dict(status='success', text='peer:hi')
        assert '[]' in interact('/mcp tools')
        interact('/mcp disconnect')
        init = ['initialize', 'notifications/initialized', 'tools/list']
        assert requests == init + ['tools/call', 'tools/list', 'DELETE'], requests
        for secret in (token, sid):
            assert secret not in str(models) and secret not in session.read_text()
        for mode in ('redirect', 'bad-ack', 'wrong-id', 'oversize', 'timeout'):
            started = time.monotonic()
            requests.clear()
            assert '已连接' not in interact('/mcp connect', True), mode
            if mode == 'timeout':
                assert 1.8 < time.monotonic() - started < 4
            assert '尚未连接' in interact('/mcp tools')
            expected = ['initialize'] if mode == 'redirect' else (init[:2] if mode == 'bad-ack' else init) + ['DELETE']
            assert requests == expected, (mode, requests)
    finally:
        proc.terminate()
        proc.wait(timeout=5)
        os.close(master)
        server.shutdown()
