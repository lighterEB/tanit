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

    def run(enabled, answers, error=None, budget=None, extra=(), project=True):
        calls.clear()
        sizes.clear()
        continuation.clear()
        master, slave = pty.openpty()
        args = [cli, 'chat', '--project', '.', '--ask-tools', enabled, '--jsonl', '--timeout', '2', '验证']
        if not project:
            del args[2:4]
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
            try:
                stdout, _ = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired as exc:
                # Preserve the deadline and report only event metadata, never command or file text.
                complete = (exc.output or b'').split(b'\n')[:-1]
                last = json.loads(complete[-1]) if complete else {}
                print('CLI did not exit:', len(calls), 'POSTs;',
                      {k: last[k] for k in ('type', 'round', 'operation', 'approved', 'timeout_phase') if k in last},
                      flush=True)
                raise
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
        actions = [('run_js', dict(code='console.log(typeof process, typeof fetch); 6 * 7'))]
        run('js', [True], project=False)
        assert json.loads(calls[-1]['messages'][-1]['content'])['text'] == 'undefined undefined\n42'
        actions = [('list_dir', dict(path='.')),
                   ('run_program', dict(program='printf', arguments=['%s', '$HOME; *'])),
                   ('run_js', dict(read_files=['note.txt'], code='[tanit.readText("note.txt").length, tanit.readBytes("note.txt")[0]]')),
                   ('run_js', dict(code='tanit.readText("note.txt")'))]
        run('read,command,js', [True] * 4)
        results = [json.loads(call['messages'][-1]['content']) for call in calls[1:]]
        assert 'note.txt' in results[0]['text'] and '$HOME; *' in results[1]['text']
        assert json.loads(results[2]['text']) == [target.stat().st_size, ord('p')]
        assert results[3]['status'] == 'failed' and 'not in read_files' in results[3]['text']
        actions = [('search_project', dict(mode='filename', query='note')),
                   ('read_file', dict(path='note.txt')),
                   ('edit_file', dict(path='note.txt', old_text='old', new_text='new')),
                   ('run_command', dict(command='grep new note.txt'))]
        events = run('read,search,edit,command', [True] * 4)
        assert len(calls) == 5 and [e['id'] for e in events if e['type'] == 'decision'] == ['c0', 'c1', 'c2', 'c3']
        assert [e['text'] for e in events if e['type'] == 'text'] == ['步骤0', '步骤1', '步骤2', '步骤3', '完成']
        assert {t['function']['name'] for t in calls[0]['tools']} == {name for name, _ in actions} | {'list_dir', 'run_program'}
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
            actions = [('read_file', args)] * 2
            bad = run('read', [], 'InvalidToolCall')
            assert bad[-2]['expected'] == 'read_file(path)' and len(calls) == 2
            assert json.loads(calls[1]['messages'][-1]['content'])['invalid_arguments']
            assert bad[-1]['task']['operations'] == 0
        calls.clear()
        pipe = subprocess.run([cli, 'chat', '--project', '.', '--ask-tools', 'read', '任务'],
                              cwd=root, env=env, input=b'yes\n', capture_output=True, timeout=4)
        assert pipe.returncode == 1 and b'TerminalRequired' in pipe.stderr and not calls
        actions = [('create_file', dict(path='blocked', content='unapproved'))]
        run('read', [], 'ToolDenied')
        run('create', [False], 'ToolDenied')
        assert run('create', [None], 'Timeout')[-1]['timeout_phase'] == 'tool_approval'
        assert not (root / 'blocked').exists()
        run('create', [True])
        assert (root / 'blocked').read_text() == 'unapproved'
        actions = [('read_file', dict(path='note.txt'))] * 5
        capped = run('read', [True] * 4, 'ToolLimit')
        assert capped[-1]['reads'] == 4 and len(calls) == 5
        expanded = run('read', [True] * 5, budget=5)
        assert expanded[-1]['reads'] == 5 and len(expanded[-1]['usage']) == len(calls) == 6
        # The canceled pair must survive shutdown without waiting for a host that is joining it.
        actions = [('run_command', dict(command='sleep 5'))]
        timed = run('command', [True], 'Timeout', extra=('--session', 'canceled.json'))
        assert timed[-1]['timeout_phase'] == 'tool_execution' and len(calls) == 1
        saved = json.loads((root / 'canceled.json').read_text())['messages']
        assert saved[-1]['tool_call_id'] == saved[-2]['tool_calls'][0]['id'] == 'c0'
        assert json.loads(saved[-1]['content'])['status'] == 'canceled'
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
        guidance, *wire = calls[-1]['messages']
        assert guidance['role'] == 'system'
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
        # Duplicate evidence should not displace the middle of the newest copy.
        full = 'begin' + 'A' * 10000 + 'MIDDLE' + 'Z' * 10000 + 'end'
        (root / 'duplicate.txt').write_text(full)
        actions = [('read_file', dict(path='duplicate.txt'))] * 2
        trace = run('read', [True, True], extra=('--compact-results', '--context-kib', '32', '--session', 'dup.json'))
        guidance, *wire = calls[-1]['messages']
        assert guidance['role'] == 'system'
        assert [e['compacted_results'] for e in trace if e['type'] == 'request'] == [0, 0, 1]
        assert '重复' in json.loads(wire[2]['content'])['text'] and json.loads(wire[4]['content'])['text'] == full
        saved = json.loads((root / 'dup.json').read_text())['messages']
        assert all(json.loads(saved[i]['content'])['text'] == full for i in (2, 4))
        # Under pressure, preserve the latest complete file instead of two competing excerpts.
        actions = [('read_file', dict(path='duplicate.txt')),
                   ('edit_file', dict(path='duplicate.txt', old_text='MIDDLE', new_text='UPDATED')),
                   ('read_file', dict(path='duplicate.txt'))]
        run('read,edit', [True]*3, extra=('--compact-results', '--context-kib', '32', '--session', 'revised.json'))
        guidance, *wire = calls[-1]['messages']
        assert guidance['role'] == 'system'
        assert '旧版本' in json.loads(wire[2]['content'])['text']
        assert json.loads(wire[6]['content'])['text'] == full.replace('MIDDLE', 'UPDATED')
        original = json.loads((root / 'revised.json').read_text())['messages']
        assert json.loads(original[2]['content'])['text'] == full
        # The model should receive only the requested lines, never a partial edit baseline.
        (root / 'big.txt').write_text('outside\n' * 10000 + '目标\n尾行')
        actions = [('read_file', dict(path='big.txt', start_line=10001, end_line=10002))]
        run('read', [True])
        data = json.loads(calls[-1]['messages'][-1]['content'])
        assert data['status'] == 'success' and '目标\n尾行' in data['text'] and 'outside' not in data['text']
        assert '10002' in data['text'] and 'start_line' in calls[0]['tools'][0]['function']['parameters']['properties']
        actions = [('read_file', dict(path='big.txt', start_line=1))] * 2
        run('read', [], 'InvalidToolCall')
        before = target.read_text()
        actions = [('read_file', dict(path='note.txt')), ('read_file', dict(path='note.txt', start_line=1, end_line=1)),
                   ('edit_file', dict(path='note.txt', old_text=before, new_text='unexpected'))]
        partial_edit = run('read,edit', [True] * 3)
        assert partial_edit[-1]['tool_failures'] == 1 and target.read_text() == before
        batch = ('--batch-read',)
        actions = [('read_files', dict(paths=['c', 'note.txt']))]
        run('read', [], 'ToolDenied')
        denied = run('read', [True, False], 'ToolDenied', extra=batch)
        assert len(calls) == 1 and denied[-1]['reads'] == 0
        assert [e['approved'] for e in denied if e['type'] == 'decision'] == [True, False]
        events = run('read', [True, True], extra=batch)
        assert len(calls) == 2 and events[-1]['reads'] == 2
        assert [(e['round'], e['operation']) for e in events if e['type'] == 'decision'] == [(1, 1), (1, 2)]
        assert {t['function']['name'] for t in calls[0]['tools']} == {'read_file', 'read_files', 'list_dir'}
        files = json.loads(json.loads(calls[1]['messages'][-1]['content'])['text'])
        assert files == [dict(path='c', text=documents['c']), dict(path='note.txt', text=target.read_text())]
        actions = [('read_files', dict(paths=['a', 'b', 'c']))]
        run('read', [], 'ToolLimit', budget=2, extra=batch)
        actions = [('read_files', dict(paths=['a', 'a']))] * 2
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
        assert calls[1]['messages'] == [guidance, *snapshot['messages']]

        def status_report(session, command='/status'):
            master, slave = pty.openpty()
            try:
                os.write(master, (command + '\n/exit\n').encode())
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
        repair = verify + ('--session', 'repair.json', '--track-changes')
        actions = reads + edits + [test]
        interrupt_after = 3
        run('read,edit,command', [True] * 3, budget=5, extra=repair)
        interrupt_after = None
        assert len(calls) == 4
        assert 'new_name' in api.read_text() and 'old_name' in consumer.read_text()
        partial = (root / 'repair.json').read_bytes()
        recorded = json.loads(partial)['messages']
        assert calls[-1]['messages'] == [guidance, *recorded]
        report = status_report('repair.json')
        assert len(calls) == 4 and (root / 'repair.json').read_bytes() == partial
        assert '已修改：api.py' in report and 'consumer.py' not in report, report
        assert 'old_name' not in report and 'new_name' not in report and '重新验证' in report
        original = api.read_bytes()
        inspect = '/status --check-files'
        assert '内容一致：api.py' in status_report('repair.json', inspect)
        api.write_bytes(original + b'# private external change\n')
        assert status_report('repair.json') == report
        checked = status_report('repair.json', inspect)
        assert '内容已变化：api.py' in checked and 'private external change' not in checked
        tracked = status_report('repair.json', '/changes')
        assert json.loads(partial)['changes']['source'] == 'git'
        assert '写入后再次变化' in tracked and 'api.py' in tracked and 'private external change' not in tracked
        assert api.read_bytes() == original + b'# private external change\n'
        api.unlink()
        assert '文件不存在：api.py' in status_report('repair.json', inspect)
        api.symlink_to(consumer)
        assert '无法核对：api.py' in status_report('repair.json', inspect)
        api.unlink()
        api.write_bytes(original)
        assert len(calls) == 4 and (root / 'repair.json').read_bytes() == partial
        assert 'MissingResumeCheck' in status_report('repair.json', '/continue')
        assert len(calls) == 4 and (root / 'repair.json').read_bytes() == partial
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
        assert calls[0]['messages'][:len(recorded) + 1] == [guidance, *recorded]
        subprocess.run(['python3', '-B', 'consumer.py'], cwd=root, env=env, check=True)
        # Keep the last write per path and require the entire saved batch to match its request.
        actions = [('read_files', dict(paths=['api.py', 'consumer.py'])),
                   ('edit_file', dict(path='api.py', old_text='42', new_text='43')),
                   ('create_file', dict(path='created.txt', content='first')),
                   ('read_file', dict(path='created.txt')),
                   ('edit_file', dict(path='created.txt', old_text='first', new_text='second')),
                   ('create_file', dict(path='another.txt', content='private'))]
        interrupt_after = len(actions)
        run('read,edit,create', [True] * 7, budget=8, extra=batch + ('--session', 'multiple.json'))
        interrupt_after = None
        checked = status_report('multiple.json', inspect)
        assert checked.count('本地核对') == 3 and checked.count('内容一致') == 3, checked
        assert '已创建：created.txt' in checked and '已修改：created.txt' in checked and 'private' not in checked
        variant = json.loads((root / 'multiple.json').read_text())
        result = next(m for m in variant['messages'] if m['role'] == 'tool')
        receipt = json.loads(result['content'])
        files = json.loads(receipt['text'])
        files[1]['path'] = 'unexpected.py'
        for evidence in (json.dumps(files), '[]'):
            result['content'] = json.dumps(dict(receipt, text=evidence))
            (root / 'variant.json').write_text(json.dumps(variant))
            checked = status_report('variant.json', inspect)
            assert '无法核对：api.py' in checked and checked.count('内容一致') == 2, checked
        assert len(calls) == 7
        api.write_bytes(original)
        consumer.write_text('import api\nassert api.old_name() == 42\n')
        actions = [test]
        failed = run('command', [True], 'CheckFailed', extra=verify)
        assert failed[-1]['verification'] == 'failed' and failed[-1]['tool_failures'] == 1
        actions = [reads[0]]
        run('read,command', [], 'ReproductionRequired', extra=verify + ('--require-repro',))
        assert [f['function']['name'] for f in calls[0]['tools']] == ['run_command']
        actions = [('run_command', dict(command='true'))]
        run('command', [True], 'ReproductionRequired', extra=('--require-check', 'true', '--require-repro'))
        assert len(calls) == 1
        actions = [test, reads[1], edits[1], test]
        persisted = verify + ('--session', 'verified.json')
        fixed = run('read,edit,command', [True]*4, extra=persisted + ('--require-repro',))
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
        # The last permitted request can complete a tool, but cannot start another POST.
        actions = [('create_file', dict(path='progress.txt', content='once'))]
        paused = run('create', [True], 'RequestLimit', extra=('--session', 'pause.json', '--max-requests', '1'))
        assert len(calls) == paused[-1]['requests'] == 1 and (root / 'progress.txt').read_text() == 'once'
        assert '内容一致：progress.txt' in status_report('pause.json', inspect)
        saved = json.loads((root / 'pause.json').read_text())
        assert saved['outcomes'][-1]['pause'] == 'requests' and len(calls) == 1
        actions = []
        master, slave = pty.openpty()
        try:
            os.write(master, b'/continue\n/continue\n/exit\n')
            resumed = subprocess.run([cli, '--project', '.', '--session', 'pause.json'], cwd=root,
                                     env=env, stdin=slave, capture_output=True, timeout=5, check=True)
            assert resumed.stdout.decode().strip() == '完成' and len(calls) == 2
            assert calls[-1]['messages'][:-1] == saved['messages'] and 'tools' not in calls[-1]
            assert (root / 'progress.txt').read_text() == 'once'
        finally:
            os.close(master)
            os.close(slave)
        # Restrict exploration, publish one multi-edit, then resume from a compact handoff.
        src = root / 'pkg'
        src.mkdir()
        config = src / 'config.py'
        config.write_text('low = 10\nhigh = 20\n# private source\n')
        (src / 'ignored.txt').write_text('low = 10')
        subprocess.run(['git', 'add', 'pkg/config.py'], cwd=root, env=env, check=True)
        many = ('edit_file_many', dict(path='pkg/config.py', edits=[dict(old_text='10', new_text='11'),
                                                                    dict(old_text='20', new_text='21')]))
        actions = [many]
        run('edit', [], 'ToolDenied')
        actions = [('search_project', dict(mode='content', query='low', directory='pkg', extension='py')),
                   ('read_file', dict(path='pkg/config.py')), many]
        usage = [5, 6, 7, 8]
        trace = run('search,read,edit', [True]*3, 'RequestLimit', extra=(
            '--multi-edit', '--session', 'pkg.json', '--task-requests', '3', '--task-operations', '3',
            '--task-output-tokens', '40'))
        found = json.loads(calls[1]['messages'][-1]['content'])['text']
        assert 'pkg/config.py:1:' in found and 'ignored.txt' not in found
        assert config.read_text() == 'low = 11\nhigh = 21\n# private source\n'
        assert trace[-1]['task']['operations'] == 3 and trace[-1]['task']['output'] == 18
        assert '内容一致：pkg/config.py' in status_report('pkg.json', inspect)
        assert 'TaskRequestLimit' in status_report('pkg.json', '/continue')
        assert '+low = 11' in status_report('pkg.json', '/git unstaged') and len(calls) == 3
        actions = []
        master, slave = pty.openpty()
        try:
            os.write(master, b'/continue --compact\n/exit\n')
            resumed = subprocess.run([cli, '--project', '.', '--session', 'pkg.json', '--task-requests', '4'],
                                     cwd=root, env=env, stdin=slave, capture_output=True, timeout=5, check=True)
            assert resumed.stdout.decode().strip() == '完成', resumed.stderr
        finally:
            os.close(master)
            os.close(slave)
        assert len(calls) == 4 and calls[-1]['max_tokens'] == 22
        handoff, = calls[-1]['messages']
        assert '验证' in handoff['content'] and 'edit_file_many' in handoff['content']
        assert 'private source' not in handoff['content'] and 'low = 10' not in handoff['content']
        totals = json.loads((root / 'pkg.json').read_text())['outcomes'][-1]['task']
        assert totals['turns'] == 2 and totals['requests'] == 4 and totals['output'] == 26
        usage = None
        actions = [('create_file', dict(path='over-budget', content='never'))]
        for usage, reason in [(None, 'OutputUsageMissing'), ([20], 'OutputBudgetExceeded'), ([21], 'OutputBudgetExceeded')]:
            blocked = run('create', [], reason, extra=('--turn-output-tokens', '20'))
            assert len(calls) == 1 and not (root / 'over-budget').exists()
            assert not any(e['type'] == 'decision' for e in blocked)
        print('PASS: dependent edits, verification lifecycle, failure recovery and turn output budget')
        print('PASS: scoped CLI tools, four approvals, Git diff, denial, timeout and create')
    finally:
        server.shutdown()
