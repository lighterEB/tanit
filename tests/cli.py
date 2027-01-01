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

    def expect_disconnect(self):
        self.connection.settimeout(5)
        try:
            if self.connection.recv(1) != b'':
                raise AssertionError('unexpected data after request')
        except ConnectionResetError:
            pass
        closed.set()

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append(request)
        if mode == 'http':
            self.send_response(429)
            self.end_headers()
            self.wfile.write(b'private-error-body')
            return
        if mode != 'stall':
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
        if mode in ('stall', 'before_text'):
            self.expect_disconnect()
            return

        def send(**event):
            self.wfile.write(b'data: ' + json.dumps(event).encode() + b'\n\n')

        if mode == 'conflict':
            conflict.write_text('外部写入')
            send(choices=[{'delta': {'content': '完成'}, 'finish_reason': 'stop'}])
            return
        if mode in ('partial', 'length'):
            send(choices=[{'delta': {'content': '保留片段'}, 'finish_reason': 'length' if mode == 'length' else None}])
            if mode == 'partial':
                self.expect_disconnect()
            return
        if mode == 'responses':
            send(type='response.output_text.delta', delta='正文')
            send(type='response.completed', response={'status': 'completed'})
            return
        if mode in ('overlap', 'start_only'):
            send(type='message_start', message={'usage': {'input_tokens': 4, 'cache_read_input_tokens': 3, 'output_tokens': 1}})
            send(type='content_block_start', index=0, content_block={'type': 'thinking'})
            send(type='content_block_delta', index=0, delta={'type': 'thinking_delta', 'thinking': 'hidden'})
            send(type='content_block_start', index=1, content_block={'type': 'text', 'text': ''})
            send(type='content_block_delta', index=1, delta={'type': 'text_delta', 'text': '正文'})
            send(type='content_block_delta', index=0, delta={'type': 'signature_delta', 'signature': 'hidden'})
            send(type='content_block_stop', index=0)
            send(type='content_block_stop', index=1)
            send(type='message_delta', delta={'stop_reason': 'end_turn'}, usage=None if mode == 'start_only' else {'output_tokens': 0})
            send(type='message_stop')
        elif mode == 'plain' or (len(calls) == 2 and mode != 'repeat'):
            for text in ['校验', '通过']:
                send(choices=[{'delta': {'content': text}}])
            send(choices=[{'finish_reason': 'stop'}], usage={'total_tokens': 11})
        else:
            name = 'create_file' if mode == 'write' else 'read_file'
            args = {'path': 'unapproved.txt' if mode == 'other' else 'allowed.txt'}
            if mode == 'write':
                args = {'path': 'unexpected.txt', 'content': 'must not be written'}
            call = dict(index=0, id='call-' + str(len(calls)), type='function',
                        function=dict(name=name, arguments=json.dumps(args)))
            reason = 'length' if mode == 'cut_tool' else 'tool_calls'
            send(choices=[{'delta': {'tool_calls': [call]}, 'finish_reason': reason}])


cli = Path('zig-out/bin/tanit.exe' if os.name == 'nt' else 'zig-out/bin/tanit').resolve()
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
    gateway = 'v1'

    def run(*args, ok=True):
        calls.clear()
        protocol = {'overlap': 'anthropic', 'start_only': 'anthropic', 'responses': 'responses'}.get(mode, 'chat')
        env['TANIT_PROTOCOL'] = protocol
        path = {'anthropic': 'messages', 'responses': 'responses', 'chat': 'chat/completions'}[protocol]
        env['TANIT_ENDPOINT'] = f'http://127.0.0.1:{server.server_port}/{gateway}/{path}'
        r = subprocess.run([cli, *args], cwd=root, env=env, input='任务\n继续'.encode('utf-8'),
                           capture_output=True, timeout=8)
        r.stdout, r.stderr = r.stdout.decode(), r.stderr.decode()
        assert r.returncode == (0 if ok else 1), (args, r.returncode, r.stderr)
        assert 'private-error-body' not in r.stdout + r.stderr
        assert 'local-test-key' not in r.stdout + r.stderr and 'private-file' not in str(calls)
        if '--jsonl' in args:
            assert 'one-time-token' not in r.stdout and 'hidden' not in r.stdout
            events = [json.loads(line) for line in r.stdout.splitlines()]
            assert events[0]['type'] == 'start' and events[-1]['type'] == 'end'
            assert sum(e['type'] == 'end' for e in events) == 1 and events[-1]['ok'] == ok
            return events
        return r.stdout if ok else r.stderr

    try:
        sources = json.loads(run('skills', '--project', '.', '--json'))['sources']
        assert not calls and {s['path'] for s in sources} == {'AGENTS.md', 'DESIGN.md', '.agents/skills/selected/SKILL.md'}
        assert run('chat', '--project', '.') == '校验通过\n'
        assert 'max_tokens' not in calls[0] and 'max_output_tokens' not in calls[0]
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
        mode = 'start_only'
        missing_usage = run('--turn-output-tokens', '30', '--jsonl', ok=False)[-1]
        assert missing_usage['code'] == 'OutputUsageMissing' and missing_usage['usage'][0]['completion_tokens'] is None
        assert 'UnsupportedReasoning' in run('--reasoning-effort', 'high', ok=False) and not calls
        mode = 'overlap'
        assert run('chat') == '正文\n'
        assert calls[0]['max_tokens'] == 4096
        assert run('chat', '--max-output-tokens', '333') == '正文\n'
        assert calls[0]['max_tokens'] == 333 and 'max_output_tokens' not in calls[0]
        mode = 'responses'
        assert run('chat') == '正文\n' and 'max_output_tokens' not in calls[0]
        assert run('--max-output-tokens', '222') == '正文\n'
        assert calls[0]['max_output_tokens'] == 222 and 'max_tokens' not in calls[0]
        run('--reasoning-effort', 'medium', '--max-output-tokens', '123')
        assert calls[0]['reasoning'] == {'effort': 'medium', 'summary': 'auto'} and calls[0]['max_output_tokens'] == 123
        command = ['chat', '--project', '.', '--allow-read', 'allowed.txt', '--json']
        mode = 'read'
        result = json.loads(run(*command, '--skill', 'selected', '--instructions', '--max-output-tokens', '111'))
        assert [r['max_tokens'] for r in calls] == [111, 111]
        assert all('max_output_tokens' not in r for r in calls)
        assert result['reads'] == 1 and result['requests'] == 2 and result['text'] == '校验通过'
        first, second = calls
        user, = [m for m in first['messages'] if m['role'] == 'user']
        assert all(s in user['content'] for s in ('project-rule', 'skill-rule', '任务'))
        tool, = first['tools']
        assert tool['function']['name'] == 'read_file'
        assert tool['function']['parameters']['properties']['path']['enum'] == ['allowed.txt']
        assert 'tools' not in second and 'one-time-token' in second['messages'][-1]['content']
        trace = run(*command[:-1], '--jsonl', '--include-usage', '--context-kib', '32')
        assert [e['type'] for e in trace if e['type'] != 'text'] == [
            'start', 'request', 'tool_request', 'decision', 'tool_result', 'request', 'end']
        assert trace[0]['context_kib'] == 32 and calls[0]['stream_options']['include_usage']
        assert trace[2]['id'] == trace[3]['id'] == trace[4]['id'] == 'call-1'
        assert ''.join(e['text'] for e in trace if e['type'] == 'text') == '校验通过'
        assert trace[-1]['usage'][0] is None and trace[-1]['usage'][1]['total_tokens'] == 11
        mode = 'overlap'
        usage = run('chat', '--jsonl')[-1]['usage'][0]
        assert usage['total_tokens'] == 7 and usage['total_derived'] and usage['input_includes_cache']
        for mode in ('other', 'write', 'repeat'):
            assert ('ToolsDisabled' if mode == 'repeat' else 'ToolDenied') in run(*command, ok=False)
            assert len(calls) == (2 if mode == 'repeat' else 1)
        assert not (root / 'unexpected.txt').exists() and not list(root.rglob('sessions.json'))
        session = root / 'turns.json'
        mode = 'read'
        run(*command, '--session', str(session))
        saved = json.loads(session.read_text())
        assert len(saved['messages']) == 4 and 'local-test-key' not in session.read_text()
        if os.name != 'nt':
            import fcntl
            assert session.stat().st_mode & 0o077 == 0
            with open(str(session) + '.lock', 'r+') as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                assert 'WouldBlock' in run('chat', '--project', '.', '--session', str(session), ok=False) and not calls
        mode = 'plain'
        resume = ['chat', '--session', str(session), '--project', '.']
        trace = run(*resume, '--jsonl')
        assert len(calls) == 1 and 'tools' not in calls[0] and calls[0]['messages'][:-1] == saved['messages']
        assert trace[-1]['requests'] == 1 and trace[1]['end'] == 5
        full = json.loads(session.read_text())
        full['messages'][3]['content'] = '大' * 12000
        session.write_text(json.dumps(full))
        trace = run(*resume, '--jsonl', '--context-kib', '32')
        assert trace[1]['first'] == 4 and trace[1]['end'] == 7 and len(calls[0]['messages']) == 3
        assert len(json.loads(session.read_text())['messages']) == 8
        assert 'SessionMismatch' in run('chat', '--session', str(session), ok=False) and not calls
        env['TANIT_MODEL'] = 'other'
        mode = 'responses'
        run(*resume)
        assert calls[0]['model'] == 'other'
        assert any(item.get('type') == 'function_call_output' for item in calls[0]['input'])
        env['TANIT_MODEL'] = 'fixture'
        mode = 'overlap'
        run(*resume)
        assert any('tool_result' in str(m) for m in calls[0]['messages'])
        mode = 'plain'
        gateway = 'other/v1'
        before = session.read_bytes()
        assert 'SessionTransferRequired' in run(*resume, ok=False) and not calls
        assert session.read_bytes() == before
        run(*resume, '--allow-session-transfer')
        assert calls[0]['messages'][2]['tool_call_id'] == saved['messages'][2]['tool_call_id']
        run(*resume)
        gateway = 'v1'
        saved['messages'][2]['tool_call_id'] = 'wrong'
        broken = json.dumps(saved)
        session.write_text(broken)
        assert 'InvalidSnapshot' in run(*resume, ok=False) and not calls and session.read_text() == broken
        (root / 'allowed.txt').unlink()
        mode = 'read'
        assert 'ReadFailed' in run(*command, ok=False) and len(calls) == 1
        mode = 'http'
        limited = run('chat', '--jsonl', ok=False)[-1]
        assert limited['http_status'] == 429 and limited['http_failure'] == 'rate_limit' and len(calls) == 1
        assert limited['timeout_phase'] is None
        mode = 'cut_tool'
        cut = run(*command[:-1], '--jsonl', '--max-output-tokens', '16', ok=False)
        assert cut[-1]['code'] == 'Truncated' and len(calls) == 1 and cut[-1]['reads'] == 0
        assert not any(e['type'] in ('tool_request', 'decision', 'tool_result') for e in cut)
        mode = 'length'
        assert run('chat', '--jsonl', ok=False)[-1]['code'] == 'Truncated'
        mode = 'partial'
        partial = root / 'partial.json'
        end = run('chat', '--jsonl', '--session', str(partial), '--timeout', '1', ok=False)[-1]
        assert end['code'] == 'Timeout' and end['timeout_phase'] == 'streaming_after_text'
        assert closed.wait(2) and json.loads(partial.read_text())['outcomes'][0]['kind'] == 'stopped'
        closed.clear()
        mode = 'plain'
        run('chat', '--session', str(partial))
        assert calls[0]['messages'][1]['content'] == '保留片段'
        mode = 'conflict'
        for conflict in (root / 'new.json', partial):
            assert run('chat', '--session', str(conflict), '--jsonl', ok=False)[-1]['code'] == 'SessionConflict'
            assert conflict.read_text() == '外部写入'
        mode = 'before_text'
        end = run('chat', '--jsonl', '--timeout', '1', ok=False)[-1]
        assert end['code'] == 'Timeout' and closed.wait(2)
        assert end['timeout_phase'] == 'streaming_before_text' and end['first_text_ms'] is None
        closed.clear()
        mode = 'stall'
        end = run('chat', '--jsonl', '--timeout', '1', ok=False)[-1]
        assert end['code'] == 'Timeout' and closed.wait(2)
        assert end['timeout_phase'] == 'awaiting_headers'
        closed.clear()
        assert 'Timeout' in run('chat', '--timeout', '1', ok=False) and closed.wait(2)
        closed.clear()
        timed = root / 'timed.json'
        end = run('chat', '--session', str(timed), '--jsonl', '--task-timeout', '1', ok=False)[-1]
        assert end['code'] == 'TaskTimeout' and closed.wait(2)
        assert end['timeout_phase'] == 'awaiting_headers'
        last = json.loads(timed.read_text())['outcomes'][-1]
        assert last['pause'] == 'task_timeout' and last['task']['elapsed_ms'] >= 1000
        assert end['task']['elapsed_ms'] == last['task']['elapsed_ms']
        if os.name == 'posix':
            import pty
            master, slave = pty.openpty()
            try:
                original = timed.read_bytes()
                os.write(master, b'/continue\n/exit\n')
                blocked = subprocess.run([cli, '--session', timed], stdin=slave, cwd=root, env=env,
                                         capture_output=True, timeout=4, check=True)
                assert b'TaskTimeout' in blocked.stderr and len(calls) == 1 and timed.read_bytes() == original
                mode = 'plain'
                os.write(master, b'/continue\n/exit\n')
                subprocess.run([cli, '--session', timed, '--task-timeout', '10'], stdin=slave, cwd=root,
                               env=env, capture_output=True, timeout=5, check=True)
                resumed = json.loads(timed.read_text())['outcomes'][-1]
                assert resumed['kind'] == 'complete' and resumed['task']['turns'] == 2 and len(calls) == 2
                assert resumed['task']['elapsed_ms'] >= last['task']['elapsed_ms']
            finally:
                os.close(master)
                os.close(slave)
        print('PASS: CLI streaming, overlapping blocks, skill selection, one-shot grants, denial, cancellation')
    finally:
        server.shutdown()
