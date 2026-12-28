"""Exercise the headless executable with isolated fixtures, no display or account."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append(request)
        if mode == 'stall':
            self.connection.settimeout(5)
            if self.connection.recv(1) == b'':
                closed.set()
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()

        def send(**event):
            self.wfile.write(b'data: ' + json.dumps(event).encode() + b'\n\n')

        if mode == 'overlap':
            send(type='message_start', message={})
            send(type='content_block_start', index=0, content_block={'type': 'thinking'})
            send(type='content_block_delta', index=0, delta={'type': 'thinking_delta', 'thinking': 'hidden'})
            send(type='content_block_start', index=1, content_block={'type': 'text', 'text': ''})
            send(type='content_block_delta', index=1, delta={'type': 'text_delta', 'text': '正文'})
            send(type='content_block_delta', index=0, delta={'type': 'signature_delta', 'signature': 'hidden'})
            send(type='content_block_stop', index=0)
            send(type='content_block_stop', index=1)
            send(type='message_delta', delta={'stop_reason': 'end_turn'})
            send(type='message_stop')
        elif mode == 'plain' or (len(calls) == 2 and mode != 'repeat'):
            for text in ['校验', '通过']:
                send(choices=[{'delta': {'content': text}}])
            send(choices=[{'finish_reason': 'stop'}])
        else:
            name = 'create_file' if mode == 'write' else 'read_file'
            args = {'path': 'unapproved.txt' if mode == 'other' else 'allowed.txt'}
            if mode == 'write':
                args = {'path': 'unexpected.txt', 'content': 'must not be written'}
            call = dict(index=0, id='call-' + str(len(calls)), type='function',
                        function=dict(name=name, arguments=json.dumps(args)))
            send(choices=[{'delta': {'tool_calls': [call]}, 'finish_reason': 'tool_calls'}])


cli = Path('zig-out/bin/tanit-cli.exe' if os.name == 'nt' else 'zig-out/bin/tanit-cli').resolve()
closed = threading.Event()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
    root = Path(home)
    (root / 'allowed.txt').write_text('one-time-token')
    (root / 'unapproved.txt').write_text('private-file')
    (root / 'AGENTS.md').write_text('project-rule')
    (root / 'DESIGN.md').write_text('design-rule')
    skill = root / '.agents/skills/selected'
    skill.mkdir(parents=True)
    (skill / 'SKILL.md').write_text('skill-rule')
    (skill / 'script.sh').write_text('touch unexpected.txt')
    env = {k: v for k, v in os.environ.items() if not k.startswith('TANIT_')}
    env.update(HOME=home, APPDATA=home, TANIT_MODEL='fixture', TANIT_API_KEY='local-test-key')
    threading.Thread(target=server.serve_forever, daemon=True).start()
    calls = []
    mode = 'plain'

    def run(*args, ok=True):
        calls.clear()
        anth = mode == 'overlap'
        env['TANIT_PROTOCOL'] = 'anthropic' if anth else 'chat'
        path = 'messages' if anth else 'chat/completions'
        env['TANIT_ENDPOINT'] = f'http://127.0.0.1:{server.server_port}/v1/{path}'
        r = subprocess.run([cli, *args], cwd=root, env=env, input='任务\n继续', encoding='utf-8',
                           capture_output=True, timeout=8)
        assert r.returncode == (0 if ok else 1), (args, r.returncode, r.stderr)
        assert 'local-test-key' not in r.stdout + r.stderr and 'private-file' not in str(calls)
        return r.stdout if ok else r.stderr

    try:
        sources = json.loads(run('skills', '--project', '.', '--json'))['sources']
        assert not calls and {s['path'] for s in sources} == {'AGENTS.md', 'DESIGN.md', '.agents/skills/selected/SKILL.md'}
        assert run('chat', '--project', '.') == '校验通过\n'
        assert calls[0]['messages'] == [dict(role='user', content='任务\n继续')] and 'tools' not in calls[0]
        calls.clear()
        missing = subprocess.run([cli, 'chat', '--design', '任务'], cwd=root, env=env,
                                 capture_output=True, encoding='utf-8', timeout=8)
        assert missing.returncode == 2 and 'MissingProject' in missing.stderr and not calls
        run('chat', '--project', '.', '--design')
        design = calls[0]['messages'][0]['content']
        assert '【设计规范：DESIGN.md】' in design and 'design-rule' in design
        assert 'project-rule' not in design and 'skill-rule' not in design and 'tools' not in calls[0]
        run('chat', '--project', '.', '--instructions')
        assert 'project-rule' in str(calls) and 'design-rule' not in str(calls)
        assert 'InvalidPath' in run('chat', '--project', '.', '--allow-read', '../escape', ok=False) and not calls
        assert 'UnknownSkill' in run('chat', '--project', '.', '--skill', '../escape', ok=False) and not calls
        mode = 'overlap'
        assert run('chat') == '正文\n'
        command = ['chat', '--project', '.', '--allow-read', 'allowed.txt', '--json']
        mode = 'read'
        result = json.loads(run(*command, '--skill', 'selected', '--instructions'))
        assert result['reads'] == 1 and result['requests'] == 2 and result['text'] == '校验通过'
        first, second = calls
        assert all(s in first['messages'][0]['content'] for s in ('project-rule', 'skill-rule', '任务'))
        tool, = first['tools']
        assert tool['function']['name'] == 'read_file'
        assert tool['function']['parameters']['properties']['path']['enum'] == ['allowed.txt']
        assert 'tools' not in second and 'one-time-token' in second['messages'][-1]['content']
        for mode in ('other', 'write', 'repeat'):
            assert ('ToolsDisabled' if mode == 'repeat' else 'ToolDenied') in run(*command, ok=False)
            assert len(calls) == (2 if mode == 'repeat' else 1)
        assert not (root / 'unexpected.txt').exists() and not list(root.rglob('sessions.json'))
        (root / 'allowed.txt').unlink()
        mode = 'read'
        assert 'ReadFailed' in run(*command, ok=False) and len(calls) == 1
        mode = 'stall'
        assert 'Timeout' in run('chat', '--timeout', '1', ok=False) and closed.wait(2)
        print('PASS: CLI streaming, overlapping blocks, skill selection, one-shot grants, denial, cancellation')
    finally:
        server.shutdown()
