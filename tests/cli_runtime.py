"""POSIX runtime boundaries using a real terminal, disposable repository and loopback endpoint."""
import json
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        calls.append(body)
        if actions:
            name, args = actions.pop(0)
            call = dict(index=0, id=f'id-{len(calls)}', type='function',
                        function=dict(name=name, arguments=json.dumps(args)))
            choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
        else:
            choice = dict(delta=dict(content='完成'), finish_reason='stop')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(('data: ' + json.dumps(dict(choices=[choice])) + '\n\n').encode())


cli = Path('zig-out/bin/tanit').resolve()
challenge = re.compile('输入 ([a-f0-9]{6}) 并回车'.encode())


class Terminal:
    def __init__(self, *args):
        self.master, slave = pty.openpty()
        self.proc = subprocess.Popen([cli, '--project', '.', '--session', session, '--timeout', '8', *args],
                                     stdin=slave, stdout=slave, stderr=slave, env=env, cwd=root)
        os.close(slave)

    def __enter__(self):
        self.receive([])
        return self

    def __exit__(self, *exc):
        try:
            if self.proc.poll() is None:
                os.write(self.master, b'/exit\n')
                assert self.proc.wait(timeout=6) == 0
        finally:
            if self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait()
            os.close(self.master)

    def receive(self, decisions):
        data = b''
        offset = 0
        deadline = time.monotonic() + 12
        while not data.endswith('你 > '.encode()):
            assert select.select([self.master], [], [], max(0, deadline - time.monotonic()))[0], data[-500:]
            data += os.read(self.master, 8192)
            if match := challenge.search(data, offset):
                assert decisions, data[-500:]
                decision = decisions.pop(0)
                if decision is None:  # Kill at an outstanding approval, after the previous checkpoint.
                    assert not decisions
                    self.proc.kill()
                    self.proc.wait(timeout=4)
                    return data.decode()
                os.write(self.master, (match[1] if decision else b'no') + b'\n')
                offset = match.end()
        assert not decisions, data[-500:]
        return data.decode()

    def send(self, line, *answers):
        os.write(self.master, (line + '\n').encode())
        return self.receive(list(answers))


def assert_gone(*pids):
    for pid in pids:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            continue
        raise AssertionError(f'process {pid} survived job cleanup')


def read(path):
    return 'read_file', dict(path=path)


with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    root = Path(tmp) / 'project'
    root.mkdir()
    session = Path(tmp) / 'state.json'
    env = dict(HOME=tmp, PATH='/usr/bin:/bin', TANIT_MODEL='fixture', GIT_CONFIG_NOSYSTEM='1',
               TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions')
    actions, calls = [], []
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        for folder in ('src', 'src2'):
            (root / folder).mkdir()
            (root / folder / 'a').write_text('old\n')
        subprocess.run(['git', 'init', '-q'], cwd=root, env=env, check=True)
        subprocess.run(['git', 'add', 'src/a'], cwd=root, env=env, check=True)
        target = root / 'src/a'
        target.write_text('old\nuser-note\n')
        with Terminal('--ask-tools', 'read,edit', '--track-changes', '--max-requests', '2') as term:
            term.send('/grant task read src/')
            actions.extend([read('src/a'), ('edit_file', dict(path='src/a', old_text='old', new_text='new'))])
            assert 'RequestLimit' in term.send('修复', True)
            assert target.read_text() == 'new\nuser-note\n'
            target.write_text('new\nuser-note\nexternal\n')
            before = session.read_bytes()
            report = term.send('/changes')
            assert '任务前已有' in report and '已暂存' in report and '未暂存' in report, report
            assert '写入后再次变化' in report and 'user-note' not in report
            assert len(calls) == 2 and session.read_bytes() == before
            actions.append(read('src/a'))
            assert '完成' in term.send('/continue')
            assert '没有临时授权' in term.send('/permissions')
            assert '写入后再次变化' in term.send('/changes')
            term.send('/grant session read src/')
            actions.append(read('src2/a'))
            assert 'ToolDenied' in term.send('同前缀不同目录', False)
            actions.append(read('src/a'))
            assert '完成' in term.send('已授权')
            term.send('/revoke 2')
            actions.append(read('src/a'))
            assert 'ToolDenied' in term.send('已撤销', False)
            term.send('/grant session read src/a')
        with Terminal('--ask-tools', 'read') as term:
            actions.append(read('src/a'))
            assert 'ToolDenied' in term.send('重启', False)
        with Terminal('--ask-tools', 'read', '--jsonl', '--batch-read') as term:
            term.send('/grant task read src/')
            term.send('/grant session read src2/a')
            actions.append(('read_files', dict(paths=['src/a', 'src2/a'])))
            transcript = term.send('批量读取')
            events = [json.loads(line) for line in transcript.splitlines() if line.startswith('{')]
            assert [e['source'] for e in events if e['type'] == 'decision'] == ['task', 'session']
            assert events[-1]['task']['operations'] == 2
            assert 'user-note' not in transcript and 'src2/a' not in transcript
            term.send('/revoke all')
            assert '没有临时授权' in term.send('/permissions')
        with Terminal('--ask-tools', 'command', '--require-check', 'true') as term:
            term.send('/grant session check', True)
            actions.append(('run_command', dict(command='true')))
            assert '完成' in term.send('验证')
            actions.append(('run_command', dict(command='true; echo unexpected')))
            assert 'ToolDenied' in term.send('未授权命令', False)
        for directory, body in [(root / '.agents/skills/demo', 'PROJECT-RULE'),
                                (Path(tmp) / '.config/tanit/skills/demo', 'PRIVATE-RULE')]:
            directory.mkdir(parents=True)
            (directory / 'SKILL.md').write_text(body)
            (directory / 'ref.txt').write_text('RESOURCE-ONLY')
        n = len(calls)
        (directory / 'big.txt').write_text('R' * 34000)
        with Terminal('--context-kib', '32') as term:
            term.send('/skill use user:demo big.txt')
            assert 'ContextTooLarge' in term.send('超限') and len(calls) == n
            assert '已清空' in term.send('/skill clear')
            assert 'AmbiguousSkill' in term.send('/skill use demo')
            assert 'PRIVATE-RULE' in term.send('/skill preview user:demo')
            term.send('/skill disable user:demo')
            assert 'SkillDisabled' in term.send('/skill use user:demo')
            term.send('/skill enable user:demo')
            term.send('/skill use user:demo ref.txt')
            assert len(calls) == n
            term.send('按技能处理')
            assert 'PRIVATE-RULE' in str(calls[-1]) and 'RESOURCE-ONLY' in str(calls[-1])
            assert 'PROJECT-RULE' not in str(calls[-1]) and 'tools' not in calls[-1]
            term.send('下一轮')
            for marker in ('PRIVATE-RULE', 'RESOURCE-ONLY'):
                assert marker not in str(calls[-1]) and marker not in session.read_text()
        with Terminal('--ask-tools', 'command', '--background', '--command-timeout', '8') as term:
            actions.extend([('start_process', dict(command='printf PRIVATE-JOB')),
                            ('manage_process', dict(id=1, action='wait'))])
            term.send('启动并等待', True, True)
            assert 'PRIVATE-JOB' not in calls[-1]['messages'][-1]['content']
            assert 'PRIVATE-JOB' in term.send('/jobs output 1')
            actions.append(('manage_process', dict(id=1, action='output')))
            term.send('不同任务', True)
            assert json.loads(calls[-1]['messages'][-1]['content'])['status'] == 'failed'
            actions.append(('start_process', dict(command='sleep 20')))
            term.send('后台运行', True)
            assert '运行中' in term.send('/jobs status 2')
            assert '停止' in term.send('/jobs stop 2')
        with Terminal('--ask-tools', 'command', '--background', '--track-changes', '--require-check', 'true') as term:
            term.send('/grant session check', True)
            actions.extend([('start_process', dict(command='printf generated > artifact; sleep 20')),
                            ('run_command', dict(command='true'))])
            assert 'CheckRequired' in term.send('并发检查', True)
            assert json.loads(session.read_text())['outcomes'][-1]['verification'] == 'stale'
            term.send('/jobs stop 1')
            report = term.send('/changes')
            assert '来源未知：artifact' in report and '已确认任务写入' not in report, report
        import socket
        with socket.socket() as ready:
            ready.bind(('127.0.0.1', 0))
            ready.listen()
            ready.settimeout(5)
            (root / 'serve.py').write_text(
                'import os, socket, subprocess\n'
                's = socket.socket()\ns.bind(("127.0.0.1", 0))\ns.listen()\n'
                'child = subprocess.Popen(["sleep", "30"])\n'
                f'with socket.create_connection({ready.getsockname()!r}) as r:\n'
                '    r.sendall(f"{s.getsockname()[1]} {os.getpid()} {child.pid}\\n".encode())\n'
                'with s.accept()[0] as conn: conn.sendall(b"ready")\nchild.wait()\n')
            for mode in ('stop', 'exit', 'timeout'):
                limit = '2' if mode == 'timeout' else '15'
                with Terminal('--ask-tools', 'command', '--background', '--command-timeout', limit) as term:
                    assert '暂无' in term.send('/jobs')
                    actions.append(('start_process', dict(command='python3 -B serve.py')))
                    term.send('本地服务', True)
                    with ready.accept()[0] as report:
                        report.settimeout(5)
                        port, leader, child = map(int, report.makefile('rb').readline().split())
                    with socket.create_connection(('127.0.0.1', port), timeout=3) as client:
                        assert client.recv(5) == b'ready'
                    if mode == 'stop':
                        assert '停止' in term.send('/jobs stop 1')
                    elif mode == 'timeout':
                        assert '运行超时，已停止' in term.send('/jobs wait 1')
                    if mode != 'exit':
                        assert_gone(leader, child)
                if mode == 'exit':
                    assert_gone(leader, child)
        print('PASS: grant scope, revocation, checks, tracked edits, skill isolation and process handles')

        # Interrupt a rename spanning a definition, forwarding module and caller.
        root = Path(tmp) / 'repair'
        root.mkdir()
        session = Path(tmp) / 'repair.json'
        files = {'api.py': 'def old(): return 42\n', 'bridge.py': 'from api import old\n',
                 'client.py': 'import bridge\nresult = bridge.old()\n'}
        files['api.py'] += '# PRIVATE-BODY ' + '甲' * 12000 + '\n'
        checker = 'from client import result\nassert result == 42\n'
        for name, text in {**files, 'check.py': checker}.items():
            (root / name).write_text(text)

        def git(*args):
            return subprocess.check_output(['git', *args], cwd=root, env=env, text=True)

        git('init', '-q')
        git('add', '.')
        calls.clear()
        verify = 'python3 -B check.py'
        check = ('run_command', dict(command=verify))
        flags = ('--ask-tools', 'read,edit,command', '--track-changes', '--require-check', verify,
                 '--max-tool-calls', '8', '--max-requests', '10')
        api, bridge, client = [('edit_file', dict(path=name, old_text='old', new_text='new')) for name in files]
        goal = '将三个模块中的 old 改名为 new，验证调用结果'
        with Terminal(*flags, '--context-kib', '128') as term:
            term.send('/grant task read bridge.py')
            actions.extend([read('api.py'), read('bridge.py'), api, bridge])
            term.send(goal, True, True, None)
        assert not actions and len(calls) == 4
        partial = session.read_bytes()
        saved = json.loads(partial)
        guidance, *transcript = calls[-1]['messages']
        assert guidance['role'] == 'system' and saved['messages'] == transcript and saved['outcomes'][-1]['kind'] == 'stopped'
        assert saved['outcomes'][0]['task']['requests'] == len(calls), saved['outcomes'][0]['task']
        assert saved['outcomes'][0]['task']['operations'] == 3
        assert git('diff', '--name-only').splitlines() == ['api.py']
        external = '# external note\n' + files['bridge.py']
        (root / 'bridge.py').write_text(external)
        with Terminal(*flags, '--context-kib', '32') as term:
            assert '没有临时授权' in term.send('/permissions')
            report = term.send('/changes')
            assert '已确认任务写入 1 次 · 内容一致：api.py' in report, report
            assert '读取后变化，来源未知：bridge.py' in report and 'external note' not in report, report
            assert 'ResumeContextMissing' in term.send('/continue')
            assert len(calls) == 4 and session.read_bytes() == partial
            # The interrupted read cannot authorize or supply a snapshot for a new edit.
            actions.extend([bridge, check, read('bridge.py'), bridge, read('client.py'), client, check])
            result = term.send('/continue --compact', *([True] * 7))
            assert not actions and len(calls) == 12, result
            assert calls[4]['messages'][0] == guidance
            handoff, = calls[4]['messages'][1:]
            assert 'edit_file' in handoff['content'] and 'api.py' in handoff['content']
            for body in calls[4:]:
                assert goal in next(m for m in body['messages'] if m['role'] == 'user')['content'] and 'PRIVATE-BODY' not in str(body)
            receipts = [json.loads(body['messages'][-1]['content']) for body in calls[5:]]
            assert receipts[0]['status'] == receipts[1]['status'] == 'failed', receipts[:2]
            assert '本轮读取' in receipts[0]['text'] and 'ImportError' in receipts[1]['text']
            assert 'external note' in receipts[2]['text']
            assert receipts[-1]['status'] == 'success', receipts[-1]
            assert term.send('/changes').count('已确认任务写入 1 次') == 3
        final = json.loads(session.read_text())
        assert final['messages'][:len(saved['messages'])] == saved['messages']
        first, last = final['outcomes']
        assert first == saved['outcomes'][0] and last['continued'] and last['kind'] == 'complete'
        assert last['verification'] == 'passed' and last['tool_failures'] == 2
        assert set(git('diff', '--name-only').splitlines()) == set(files)
        files['bridge.py'] = external
        for name, text in files.items():
            assert (root / name).read_text() == text.replace('old', 'new')
        assert (root / 'check.py').read_text() == checker
        subprocess.run(['python3', '-B', 'check.py'], cwd=root, env=env, check=True, timeout=5)
        print('PASS: interrupted three-module rename, external edit, fresh reads and independent verification')

        # The first approval has no completed tool pair. Exercise the large-session suffix too.
        original = session.read_bytes() + b' ' * (1024 * 1024)
        session.write_bytes(original)
        calls.clear()
        with Terminal('--ask-tools', 'read,command', '--task-requests', '1', '--require-check', verify) as term:
            actions.append(read('client.py'))
            term.send('检查调用方', None)
        pending = session.with_suffix('.json.pending')
        suffix = pending.read_bytes()
        delta = json.loads(suffix)
        prompt, = delta['messages']
        assert prompt == calls[0]['messages'][-1] and prompt['role'] == 'user'
        assert prompt['content'].startswith('检查调用方') and verify in prompt['content']
        stopped, = delta['outcomes']
        assert stopped['task']['requests'] == 1 and stopped['task']['operations'] == 0
        assert stopped['verification'] == 'missing', stopped
        with Terminal() as term:
            assert 'MissingResumeCheck' in term.send('/continue')
        with Terminal('--ask-tools', 'command', '--require-check', verify) as term:
            assert 'TaskRequestLimit' in term.send('/continue')
        assert len(calls) == 1 and session.read_bytes() == original and pending.read_bytes() == suffix
        print('PASS: first approval preserves check and request limit without a phantom tool result')
    finally:
        server.shutdown()
