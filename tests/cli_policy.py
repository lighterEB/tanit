"""Check the actual request and session, not just parsed settings. No external calls."""
import json
import os
from pathlib import Path
import pty
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        sizes.append(int(self.headers['Content-Length']))
        body = json.loads(self.rfile.read(sizes[-1]))
        calls.append(body)
        if body['messages'][-1]['content'].endswith('暂停任务'):
            self.send_error(429)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        usage = dict(prompt_tokens=30, completion_tokens=8, total_tokens=38,
                     prompt_tokens_details=dict(cached_tokens=10), completion_tokens_details=dict(reasoning_tokens=5))
        choice = dict(delta=dict(content='完成'), finish_reason='stop')
        self.wfile.write(('data: ' + json.dumps(dict(choices=[choice], usage=usage)) + '\n\n').encode())


cli = Path('zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    calls = []
    sizes = []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    cfg = Path(tmp) / '.config/tanit'
    root = Path(tmp) / 'demo'
    for directory in (cfg / 'templates', cfg / 'models', cfg / 'skills/demo', root / '.agents/skills/demo'):
        directory.mkdir(parents=True)
    (cfg / 'AGENTS.md').write_text('USER_RULE')
    (root / 'AGENTS.md').write_text('PROJECT_RULE')
    (cfg / 'templates/review.md').write_text('REVIEW:{{file}}:{{file}}')
    (cfg / 'skills/demo/SKILL.md').write_text('USER_SKILL')
    (root / '.agents/skills/demo/SKILL.md').write_text('PROJECT_SKILL')
    endpoint = f'http://127.0.0.1:{server.server_port}/v1/chat/completions'
    env = dict(PATH='/usr/bin:/bin', HOME=tmp, TANIT_MODEL='fixture', TANIT_ENDPOINT=endpoint)
    policy = dict(endpoint=endpoint, model='fixture', protocol='chat', context_tokens=4096, max_output_tokens=90)
    path = cfg / 'models/local.json'
    path.write_text(json.dumps(policy))
    role = dict(instructions='ROLE_RULE', tools=['read'], skills=['user:demo'], limits=dict(output=70, requests=2))
    session = Path(tmp) / 'session.json'

    def invoke(*args, data='', ok=False):
        r = subprocess.run([cli, *args], input=data, text=True, env=env, cwd=root, capture_output=True, timeout=6)
        assert (r.returncode == 0) == ok and r.returncode >= 0, (args, r.stderr)
        return r

    try:
        invoke('agents', 'create', 'audit', data=json.dumps(role), ok=True)
        flags = ['--project', '.', '--agent', 'audit', '--model-policy', 'local']
        for extra, reason in [(['--template', 'review'], 'MissingVariable'),
                              (['--template', 'review', '--var', 'file=a', '--var', 'file=b'], 'InvalidTemplate'),
                              (['--template', 'review', '--var', 'file=a', '--var', 'x=y'], 'UnusedVariable'),
                              (['--skill', 'project:demo'], 'SkillNotAllowed'),
                              (['--allow-read', 'a'], 'ModelToolsDisabled'),
                              (['--max-output-tokens', '91'], 'ModelOutputLimit')]:
            assert reason in invoke(*flags, *extra, '检查').stderr
        for override, reason in [(dict(model='other'), 'ModelPolicyMismatch'),
                                 (dict(context_tokens=90), 'InvalidModelPolicy'),
                                 (dict(max_request_bytes=10), 'ModelRequestTooLarge')]:
            path.write_text(json.dumps(dict(policy, **override)))
            assert reason in invoke(*flags, '检查').stderr
        # The prompt fits; the serialized read tool schema must count against the same cap.
        assert not calls
        path.write_text(json.dumps(dict(policy, tools=True)))
        invoke(*flags, '检查', ok=True)
        assert len(calls) == 1 and calls.pop()['max_tokens'] == 70
        path.write_text(json.dumps(dict(policy, tools=True, max_request_bytes=sizes[-1])))
        assert 'ModelRequestTooLarge' in invoke(*flags, '--allow-read', 'AGENTS.md', '检查').stderr
        assert not calls
        path.write_text(json.dumps(policy))
        master, slave = pty.openpty()
        try:
            os.write(master, '/context\n第一轮\n第二轮\n/exit\n'.encode())
            r = subprocess.run([cli, *flags, '--user-instructions', '--instructions-for', '.', '--skill', 'user:demo',
                                '--template', 'review', '--var', 'file={{literal}}', '--task-output-tokens', '300',
                                '--task-requests', '1', '--jsonl', '--session', session], stdin=slave, env=env,
                               cwd=root, capture_output=True, text=True, timeout=8, check=True)
        finally:
            os.close(master)
            os.close(slave)
        assert len(calls) == 2 and all(b['max_tokens'] == 70 for b in calls)
        first = calls[0]['messages'][0]['content']
        assert first.index('USER_RULE') < first.index('ROLE_RULE') < first.index('PROJECT_RULE') < first.index('REVIEW:')
        assert 'REVIEW:{{literal}}:{{literal}}' in first and 'USER_SKILL' in first and 'PROJECT_SKILL' not in first
        assert 'USER_RULE' in str(calls[1]) and 'REVIEW:' not in str(calls[1]) and 'USER_SKILL' not in str(calls[1])
        assert 'REVIEW:' in r.stderr and 'ROLE_RULE' not in session.read_text()
        assert 'REVIEW:' not in session.read_text() and 'USER_RULE' not in session.read_text()
        events = [json.loads(x) for x in r.stdout.splitlines()]
        task = events[-1]['task']
        assert task['limits']['requests'] == 1 and task['limits']['output'] == 70
        assert (task['input'], task['output'], task['cached_input'], task['reasoning']) == (30, 8, 10, 5)
        assert task['cache_creation'] is None and events[0]['context_tokens'] == 4096
        # A looser role on restart must not raise the user's original task limit.
        paused = Path(tmp) / 'paused.json'
        invoke(*flags, '--task-requests', '1', '--session', paused, '暂停任务')
        assert len(calls) == 3 and json.loads(paused.read_text())['outcomes'][-1]['http_status'] == 429
        role['limits'] = dict(requests=5)
        invoke('agents', 'update', 'audit', data=json.dumps(role), ok=True)
        master, slave = pty.openpty()
        try:
            os.write(master, b'/continue\n/exit\n')
            resumed = subprocess.run([cli, *flags, '--session', paused], stdin=slave, env=env, cwd=root,
                                     capture_output=True, text=True, timeout=6, check=True)
        finally:
            os.close(master)
            os.close(slave)
        assert 'TaskRequestLimit' in resumed.stderr and len(calls) == 3, resumed.stderr
        print('PASS: role ceilings, restart limits, skill scopes, transient templates, model limits and usage details')
    finally:
        server.shutdown()
