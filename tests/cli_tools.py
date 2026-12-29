"""POSIX terminal approvals against a scripted endpoint, with actual local tools."""
import json
import os
from pathlib import Path
import pty
import re
import select
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        raw = self.rfile.read(int(self.headers['Content-Length']))
        calls.append(json.loads(raw))
        sizes.append(len(raw))
        i = len(calls) - 1
        if i == interrupt_after:
            continuation.set()
            self.connection.settimeout(6)
            self.connection.recv(1)
            return
        if i < len(actions):
            name, args = actions[i]
            call = dict(index=0, id=f'c{i}', type='function', function=dict(name=name, arguments=json.dumps(args)))
            choice = dict(delta=dict(content=f'步骤{i}', tool_calls=[call]), finish_reason='tool_calls')
        else:
            choice = dict(delta=dict(content='完成'), finish_reason='stop')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        event = {'choices': [choice]}
        if usage is not None:
            event['usage'] = {'completion_tokens': usage[i]}
        self.wfile.write(('data: ' + json.dumps(event) + '\n\n').encode())


cli = Path('zig-out/bin/tanit').resolve()
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
    root = Path(home)
    env = {k: v for k, v in os.environ.items() if not k.startswith('TANIT_')}
    env.update(HOME=home, TANIT_MODEL='fixture', TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions')
    threading.Thread(target=server.serve_forever, daemon=True).start()
    calls, sizes = [], []

    usage = None
    interrupt_after = None
    continuation = threading.Event()

    def run(enabled, answers, error=None, budget=None, extra=()):
        calls.clear()
        sizes.clear()
        continuation.clear()
        master, slave = pty.openpty()
        args = [cli, 'chat', '--project', '.', '--ask-tools', enabled, '--jsonl', '--timeout', '2', '验证']
        if budget is not None:
            args.extend(['--max-tool-calls', str(budget)])
        args.extend(extra)
        proc = subprocess.Popen(args, cwd=root, env=env, stdin=slave, stderr=slave, stdout=subprocess.PIPE)
        os.close(slave)
        try:
            for answer in answers:
                data = b''
                while not (match := re.search('输入 ([a-f0-9]{6}) 并回车'.encode(), data)):
                    assert select.select([master], [], [], 4)[0], data
                    chunk = os.read(master, 4096)
                    assert chunk, data
                    data += chunk
                if answer is not None:
                    if callable(answer):
                        answer = answer()
                    os.write(master, (match[1] if answer else b'no') + b'\n')
            if interrupt_after is not None:
                assert continuation.wait(4)
                proc.kill()
                proc.communicate(timeout=4)
                return
            stdout, _ = proc.communicate(timeout=5)
            events = [json.loads(line) for line in stdout.splitlines()]
            assert proc.returncode == int(error is not None) and events[-1]['code'] == error, events
            assert [e['body_bytes'] for e in events if e['type'] == 'request'] == sizes
            return events
        finally:
            os.close(master)
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    try:
        subprocess.run(['git', 'init', '-q'], cwd=root, env=env, check=True)
        target = root / 'note.txt'
        target.write_text('private-prefix old private-suffix\n')
        subprocess.run(['git', 'add', 'note.txt'], cwd=root, env=env, check=True)
        actions = [('search_project', dict(mode='filename', query='note')),
                   ('read_file', dict(path='note.txt')),
                   ('edit_file', dict(path='note.txt', old_text='old', new_text='new')),
                   ('run_command', dict(command='grep new note.txt'))]
        events = run('read,search,edit,command', [True] * 4)
        assert len(calls) == 5 and [e['id'] for e in events if e['type'] == 'decision'] == ['c0', 'c1', 'c2', 'c3']
        assert [e['text'] for e in events if e['type'] == 'text'] == ['步骤0', '步骤1', '步骤2', '步骤3', '完成']
        assert {t['function']['name'] for t in calls[0]['tools']} == {name for name, _ in actions}
        assert 'private-prefix new' in calls[-1]['messages'][-1]['content']
        assert '+private-prefix new' in subprocess.check_output(['git', 'diff'], cwd=root, env=env, text=True)
        assert 'private-prefix' not in str(events)
        print('Four-step POST bytes:', sizes)
        receipt = json.loads(calls[3]['messages'][-1]['content'])['text']
        assert '第 1 行' in receipt and '- old' in receipt and '+ new' in receipt and 'private' not in receipt
        actions = [('run_command', dict(command="printf 'early\\nold\\rnew\\r\\n'; i=0; while [ $i -lt 4000 ]; do printf '汉'; i=$((i+1)); done; printf 'late'; printf 'warning' >&2; exit 7"))]
        run('command', [True])
        report = json.loads(calls[1]['messages'][-1]['content'])
        assert report['status'] == 'failed' and '退出码：7' in report['text']
        assert 'early\nnew\n' in report['text'] and 'old' not in report['text']
        assert '已省略' in report['text'] and 'late\n标准错误：\nwarning' in report['text']
        assert len(report['text'].encode()) < 6400
        for args in ({}, {'path': 42}, {'path': 'note.txt', 'file': 'blocked'}):
            actions = [('read_file', args)]
            bad = run('read', [], 'InvalidToolCall')
            assert bad[-2]['expected'] == 'read_file(path)' and len(calls) == 1
        calls.clear()
        pipe = subprocess.run([cli, 'chat', '--project', '.', '--ask-tools', 'read', '任务'],
                              cwd=root, env=env, input=b'yes\n', capture_output=True, timeout=4)
        assert pipe.returncode == 1 and b'TerminalRequired' in pipe.stderr and not calls
        actions = [('create_file', dict(path='blocked', content='unapproved'))]
        run('read', [], 'ToolDenied')
        run('create', [False], 'ToolDenied')
        run('create', [None], 'Timeout')
        assert not (root / 'blocked').exists()
        run('create', [True])
        assert (root / 'blocked').read_text() == 'unapproved'
        actions = [('read_file', dict(path='note.txt'))] * 5
        capped = run('read', [True] * 4, 'ToolLimit')
        assert capped[-1]['reads'] == 4 and len(calls) == 5
        expanded = run('read', [True] * 5, budget=5)
        assert expanded[-1]['reads'] == 5 and len(expanded[-1]['usage']) == len(calls) == 6
        actions = [('run_command', dict(command='echo once >> attempts; exit 7'))] * 2
        repeated = run('command', [True], 'RepeatedToolFailure')
        assert (root / 'attempts').read_text() == 'once\n'
        assert len(calls) == 2 and sum(e['type'] == 'decision' for e in repeated) == 1
        documents = {'a': '甲' + '汉' * 13000 + '尾', 'b': '乙' + '字' * 13000 + '末', 'c': '不能省略的短结果'}
        for name, content in documents.items():
            (root / name).write_text(content)
        actions = [('read_file', dict(path=name)) for name in documents]
        trace = run('read', [True]*3, extra=('--compact-results', '--context-kib', '32', '--session', 'large.json'))
        assert [e['compacted_results'] for e in trace if e['type'] == 'request'] == [0, 1, 2, 2]
        wire = calls[-1]['messages']
        assert len(json.dumps(wire, ensure_ascii=False, separators=(',', ':')).encode()) <= 32768
        saved = json.loads((root / 'large.json').read_text())['messages']
        for i, original in enumerate(documents.values(), 1):
            assert json.loads(saved[2*i]['content'])['text'] == original
            excerpt = json.loads(wire[2*i]['content'])['text']
            assert wire[2*i]['tool_call_id'] == wire[2*i-1]['tool_calls'][0]['id']
            if i == 3:
                assert excerpt == original
            else:
                assert excerpt[0] == original[0] and excerpt[-1] == original[-1] and excerpt.count('已省略') == 1
        batch = ('--batch-read',)
        actions = [('read_files', dict(paths=['c', 'note.txt']))]
        run('read', [], 'ToolDenied')
        denied = run('read', [True, False], 'ToolDenied', extra=batch)
        assert len(calls) == 1 and denied[-1]['reads'] == 0
        assert [e['approved'] for e in denied if e['type'] == 'decision'] == [True, False]
        events = run('read', [True, True], extra=batch)
        assert len(calls) == 2 and events[-1]['reads'] == 2
        assert [(e['round'], e['operation']) for e in events if e['type'] == 'decision'] == [(1, 1), (1, 2)]
        assert {t['function']['name'] for t in calls[0]['tools']} == {'read_file', 'read_files'}
        files = json.loads(json.loads(calls[1]['messages'][-1]['content'])['text'])
        assert files == [dict(path='c', text=documents['c']), dict(path='note.txt', text=target.read_text())]
        actions = [('read_files', dict(paths=['a', 'b', 'c']))]
        run('read', [], 'ToolLimit', budget=2, extra=batch)
        actions = [('read_files', dict(paths=['a', 'a']))]
        run('read', [], 'InvalidToolCall', extra=batch)
        actions = [('read_files', dict(paths=['note.txt', 'missing.txt']))]
        partial = run('read', [True, True], extra=batch)
        assert partial[-1]['reads'] == 0 and partial[-1]['tool_failures'] == 1
        assert 'private-prefix' not in str(calls)
        # Two dependent modules must both be edited from their individual approved reads.
        api = root / 'api.py'
        consumer = root / 'consumer.py'
        api.write_text('def old_name(): return 42\n')
        consumer.write_text('import api\nassert api.old_name() == 42\n')
        check = 'python3 -B consumer.py && grep -q new_name consumer.py'
        verify = ('--require-check', check)
        reads = [('read_file', dict(path=p.name)) for p in (api, consumer)]
        edits = [('edit_file', dict(path=p.name, old_text='old_name', new_text='new_name')) for p in (api, consumer)]
        test = ('run_command', dict(command=check))
        actions = reads + edits + [test]
        usage = [10, 15, 20, 10, 10, 5]
        trace = run('read,edit,command', [True]*5, budget=5,
                    extra=verify + ('--turn-output-tokens', '70', '--max-output-tokens', '32'))
        assert [r['max_tokens'] for r in calls] == [32, 32, 32, 25, 15, 5]
        assert all(r['stream_options']['include_usage'] for r in calls)
        assert trace[-1]['verification'] == 'passed' and trace[-1]['tool_failures'] == 0
        assert all('new_name' in p.read_text() for p in (api, consumer))
        subprocess.run(['python3', '-B', 'consumer.py'], cwd=root, env=env, check=True)
        usage = None
        actions = []
        assert run('command', [], 'CheckRequired', extra=verify)[-1]['verification'] == 'missing'
        actions = [test, ('create_file', dict(path='later', content='change'))]
        assert run('command,create', [True, True], 'CheckRequired', extra=verify)[-1]['verification'] == 'stale'
        consumer.write_text('import api\nassert api.old_name() == 42\n')
        command = 'echo once >> checkpoint-marker'
        actions = [('run_command', dict(command=command))]
        interrupt_after = 1
        run('command', [True], extra=('--require-check', command, '--session', 'interrupted.json'))
        interrupt_after = None
        snapshot = json.loads((root / 'interrupted.json').read_text())
        assert snapshot['outcomes'][0]['kind'] == 'stopped' and snapshot['outcomes'][0]['verification'] == 'passed'
        assert snapshot['messages'] == calls[1]['messages']

        def status_report(session):
            master, slave = pty.openpty()
            try:
                os.write(master, b'/status\n/exit\n')
                status = subprocess.run([cli, '--project', '.', '--session', session], cwd=root,
                                        env=env, stdin=slave, capture_output=True, timeout=5, check=True)
                assert not status.stdout
                return status.stderr.decode()
            finally:
                os.close(master)
                os.close(slave)

        report = status_report('interrupted.json')
        assert '已停止或中断' in report and '指定检查：已通过' in report
        assert len(calls) == 2 and (root / 'checkpoint-marker').read_text() == 'once\n'
        # Crash after the first rename is checkpointed but before the second edit.
        api.write_text('def old_name(): return 42\n')
        repair = verify + ('--session', 'repair.json')
        actions = reads + edits + [test]
        interrupt_after = 3
        run('read,edit,command', [True] * 3, budget=5, extra=repair)
        interrupt_after = None
        assert len(calls) == 4
        assert 'new_name' in api.read_text() and 'old_name' in consumer.read_text()
        partial = (root / 'repair.json').read_bytes()
        recorded = json.loads(partial)['messages']
        assert recorded == calls[-1]['messages']
        report = status_report('repair.json')
        assert len(calls) == 4 and (root / 'repair.json').read_bytes() == partial
        assert '已修改：api.py' in report and 'consumer.py' not in report, report
        assert 'old_name' not in report and 'new_name' not in report and '重新验证' in report
        for outcome in ('denied', 'failed', 'malformed', 'oversize'):
            variant = json.loads(partial)
            messages = variant['messages']
            if outcome in ('denied', 'failed'):
                messages[-1]['content'] = json.dumps(dict(status=outcome, text='hidden-receipt'))
            else:
                args = 'hidden-argument' * (10000 if outcome == 'oversize' else 1)
                messages[-2]['tool_calls'][0]['function']['arguments'] = args
            (root / 'variant.json').write_text(json.dumps(variant))
            summary = status_report('variant.json')
            assert '已修改' not in summary and 'hidden-' not in summary
        assert len(calls) == 4
        actions = [edits[1]]  # Prior reads are not grants or edit baselines for a new turn.
        stale = run('read,edit,command', [True], 'CheckRequired', extra=repair)
        assert stale[-1]['tool_failures'] == 1 and 'old_name' in consumer.read_text()
        actions = [reads[1], edits[1], test]
        resumed_trace = run('read,edit,command', [True] * 3, extra=repair)
        assert resumed_trace[-1]['verification'] == 'passed' and len(calls) == 4
        assert calls[0]['messages'][:len(recorded)] == recorded
        subprocess.run(['python3', '-B', 'consumer.py'], cwd=root, env=env, check=True)
        consumer.write_text('import api\nassert api.old_name() == 42\n')
        actions = [test]
        failed = run('command', [True], 'CheckFailed', extra=verify)
        assert failed[-1]['verification'] == 'failed' and failed[-1]['tool_failures'] == 1
        actions = [test, reads[1], edits[1], test]
        persisted = verify + ('--session', 'verified.json')
        fixed = run('read,edit,command', [True]*4, extra=persisted)
        assert fixed[-1]['verification'] == 'passed' and fixed[-1]['tool_failures'] == 1
        previous = json.loads((root / 'verified.json').read_text())['outcomes']
        assert len(previous) == 1 and previous[0]['verification'] == 'passed' and previous[0]['tool_failures'] == 1
        actions = []
        fresh = run('command', [], 'CheckRequired', extra=persisted)
        assert fresh[-1]['verification'] == 'missing' and fresh[-1]['tool_failures'] == 0
        assert len(calls) == 1 and json.loads((root / 'verified.json').read_text())['outcomes'][:-1] == previous
        actions = [reads[0], test, ('edit_file', dict(path='api.py', old_text='42', new_text='41'))]
        invalidated = run('read,edit,command', [True]*3, 'CheckRequired', extra=verify)
        assert invalidated[-1]['tool_failures'] == 1 and '42' in api.read_text()
        actions = reads + [('edit_file', dict(path='api.py', old_text='42', new_text='41'))]
        external = 'def new_name(): return 43\n'
        conflict = run('read,edit', [True, True, lambda: api.write_text(external)])
        assert conflict[-1]['tool_failures'] == 1 and api.read_text() == external
        assert '发生变化' in calls[-1]['messages'][-1]['content']
        actions = [('run_command', dict(command='touch denied-check'))]
        denied = run('command', [False], 'ToolDenied', extra=('--require-check', 'touch denied-check'))
        assert len(calls) == 1 and denied[-1]['verification'] == 'missing' and not (root / 'denied-check').exists()
        actions = [('create_file', dict(path='over-budget', content='never'))]
        for usage, reason in [(None, 'OutputUsageMissing'), ([20], 'OutputBudgetExceeded'), ([21], 'OutputBudgetExceeded')]:
            blocked = run('create', [], reason, extra=('--turn-output-tokens', '20'))
            assert len(calls) == 1 and not (root / 'over-budget').exists()
            assert not any(e['type'] == 'decision' for e in blocked)
        print('PASS: dependent edits, verification lifecycle, failure recovery and turn output budget')
        print('PASS: scoped CLI tools, four approvals, Git diff, denial, timeout and create')
    finally:
        server.shutdown()
