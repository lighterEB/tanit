"""macOS native playback against isolated local Responses and Messages servers."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


ARGS = {'path': 'sample.txt'}
CALL = 'call_local'


def responses(text, mode):
    yield dict(type='response.output_text.delta', delta=text)
    output = [dict(type='message')]
    if mode == 'tool':
        item = dict(type='function_call', id='fc_local', call_id=CALL, name='read_file', arguments='')
        yield dict(type='response.output_item.added', output_index=1, item=item)
        args = json.dumps(ARGS)
        for part in (args[:7], args[7:]):
            yield dict(type='response.function_call_arguments.delta', item_id='fc_local', output_index=1, delta=part)
        yield dict(type='response.function_call_arguments.done', item_id='fc_local', output_index=1, arguments=args)
        output.append(dict(item, arguments=args, status='completed'))
        yield dict(type='response.output_item.done', output_index=1, item=output[-1])
    status = {'truncate': 'incomplete', 'error': 'failed'}.get(mode, 'completed')
    yield dict(type='response.' + status, response=dict(status=status, output=output,
               usage=dict(input_tokens=7, output_tokens=3, total_tokens=10)))


def messages(text, mode):
    yield dict(type='message_start', message=dict(usage=dict(input_tokens=7, output_tokens=1)))
    yield dict(type='content_block_start', index=0, content_block=dict(type='text', text=''))
    yield dict(type='content_block_delta', index=0, delta=dict(type='text_delta', text=text))
    yield dict(type='content_block_stop', index=0)
    if mode == 'error':
        yield dict(type='error', error=dict(type='overloaded_error', message='private-error'))
        return
    if mode == 'tool':
        yield dict(type='content_block_start', index=1,
                   content_block=dict(type='tool_use', id=CALL, name='read_file', input={}))
        args = json.dumps(ARGS)
        for part in (args[:7], args[7:]):
            yield dict(type='content_block_delta', index=1, delta=dict(type='input_json_delta', partial_json=part))
        yield dict(type='content_block_stop', index=1)
    reason = {'tool': 'tool_use', 'truncate': 'max_tokens'}.get(mode, 'end_turn')
    yield dict(type='message_delta', delta=dict(stop_reason=reason), usage=dict(output_tokens=3))
    yield dict(type='message_stop')


class Endpoint(BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.calls.append((self.path, self.headers, None))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"data":[{"id":"fixture"}]}')

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.server.calls.append((self.path, self.headers, body))
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        mode = self.server.modes.pop(0)
        text = {'tool': '准备读取', 'ok': '完成'}.get(mode, '部分内容')
        for event in self.server.stream(text, mode):
            data = json.dumps(event, ensure_ascii=False)
            self.wfile.write(f"event: {event['type']}\ndata: {data}\n\n".encode())
            if mode == 'stop' and event['type'] in ('response.output_text.delta', 'content_block_delta'):
                self.connection.settimeout(8)
                if self.connection.recv(1) == b'':
                    self.server.closed.set()
                return


def exercise(protocol, server, home):
    anthropic = protocol == 'anthropic'
    server.stream = messages if anthropic else responses
    server.calls = []
    server.closed = threading.Event()
    path = '/prefix/v1/' + ('messages' if anthropic else 'responses')
    url = f'http://127.0.0.1:{server.server_port}{path}'
    env = {k: v for k, v in os.environ.items() if not k.startswith('TANIT_')}
    env['HOME'] = home
    folder = Path(home) / 'Library/Application Support/Tanit'
    folder.mkdir(parents=True)
    project = Path(home) / 'project'
    project.mkdir()
    (project / 'sample.txt').write_text('本地文件内容')
    sessions = folder / 'sessions.json'
    settings = folder / 'settings.json'
    settings.write_text(json.dumps(dict(version=2, protocol=protocol, model='fixture', models=['fixture'],
                                        endpoint=url, tools=True, include_usage=True)))

    def run(steps, *modes, **extra):
        server.calls.clear()
        server.modes = list(modes)
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/fixture.png', '--nanoui-script=' + steps],
                       env=dict(env, **extra), timeout=20, check=True)
        assert not server.modes, (protocol, server.modes, server.calls)
        for target, headers, body in server.calls:
            assert target == (path if body else '/prefix/v1/models'), target
            assert headers.get('anthropic-version') == ('2023-06-01' if anthropic else None)
            key = extra.get('TANIT_API_KEY')
            assert headers.get('x-api-key') == (key if anthropic else None)
            assert headers.get('Authorization') == (f'Bearer {key}' if key and not anthropic else None)
            if body:
                assert body['stream'] and 'stream_options' not in body and body['model'] == 'fixture'
                assert ('input' in body) != anthropic and ('messages' in body) == anthropic
                if anthropic:
                    assert body['max_tokens'] > 0
        return [body for _, _, body in server.calls if body]

    probe, = run('click:设置;click:供应商与模型;click:发现模型;live:0.6;click:测试连接;live:0.6', 'ok',
                 TANIT_ENDPOINT=url, TANIT_PROTOCOL=protocol, TANIT_MODEL='fixture', TANIT_API_KEY='local-only')
    assert len(server.calls) == 2 and 'tools' not in probe

    def reset():
        sessions.write_text(json.dumps(dict(active=0, follow=True, dark=False, threads=[
            dict(project=str(project), draft='', messages=[], interrupted=False)])))

    def saved():
        data = sessions.read_text()
        assert 'private-error' not in data and 'local-only' not in data
        return json.loads(data)['threads'][0]

    reset()
    send = 'click:输入消息;type:读取;key:enter;live:0.7'
    first, second = run(send + ';click:允许一次;live:0.7', 'tool', 'ok')
    tool = first['tools'][0]
    assert tool['name'] == 'read_file' and 'function' not in tool
    assert tool['input_schema' if anthropic else 'parameters']['required'] == ['path']
    if anthropic:
        assert first['tool_choice']['disable_parallel_tool_use']
        assistant, result = second['messages'][-2:]
        assert assistant['role'] == 'assistant' and assistant['content'] == [dict(type='text', text='准备读取'),
            dict(type='tool_use', id=CALL, name='read_file', input=ARGS)]
        block, = result['content']
        assert result['role'] == 'user' and block['type'] == 'tool_result' and block['tool_use_id'] == CALL
        output = block['content']
    else:
        assert first['parallel_tool_calls'] is False
        assistant, call, result = second['input'][-3:]
        assert assistant == dict(role='assistant', content='准备读取')
        assert call['type'] == 'function_call' and call['name'] == 'read_file' and json.loads(call['arguments']) == ARGS
        assert result['type'] == 'function_call_output' and call['call_id'] == result['call_id'] == CALL
        output = result['output']
    assert '本地文件内容' in json.loads(output)['text']
    thread = saved()
    assert thread['messages'][-1]['content'] == '完成'
    expected = dict(prompt_tokens=7, completion_tokens=3, total_tokens=10)
    if anthropic:
        expected['total_derived'] = True
    assert [r['usage'] for r in thread['requests']] == [expected] * 2
    replay, = run(send, 'ok')
    field = 'messages' if anthropic else 'input'
    assert replay[field][:-2] == second[field]
    reset()
    run(send + ';click:拒绝;live:0.5', 'tool')
    assert len(server.calls) == 1 and saved()['outcomes'][-1]['kind'] == 'denied'
    reset()
    run(';'.join([send] * 3) + ';click:停止;live:0.5', 'truncate', 'error', 'stop')
    assert server.closed.wait(2)
    thread = saved()
    assert [o['kind'] for o in thread['outcomes']] == ['truncated', 'failed', 'stopped']
    assert [m['content'] for m in thread['messages'] if m['role'] == 'assistant'] == ['部分内容'] * 3
    print('PASS:', protocol)


for name in ('responses', 'anthropic'):
    with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            exercise(name, server, home)
        finally:
            server.shutdown()
