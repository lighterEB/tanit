"""Constrained POSIX CLI tasks, not an official benchmark or general approval policy."""
import argparse
import json
import os
from pathlib import Path
import pty
import re
import secrets
import selectors
import subprocess
import tempfile
import time

CLI = Path('zig-out/bin/tanit').resolve()
BEFORE = 'def is_adult(age):\n    return age > 18\n'
AFTER = BEFORE.replace('> 18', '>= 18')
CHECK = 'from age import is_adult\nassert not is_adult(17) and is_adult(18) and is_adult(19)\nprint("PASS")\n'
COMMAND = 'python3 -B check.py'
MODULES = {'api.py': 'def old_name(): return 42\n', 'consumer.py': 'import api\nassert api.old_name() == 42\n'}
UPDATED = {path: text.replace('old_name', 'new_name') for path, text in MODULES.items()}
MULTI_CHECK = 'import api, consumer\nassert api.new_name() == 42\nprint("PASS")\n'
TASKS = {
    'multifile': '把 api.py 中的 old_name 重命名为 new_name，同步修改 consumer.py 的调用。按顺序先读取 api.py、consumer.py，再按相同顺序各精确替换一次 old_name。每步只调用一个工具。检查通过后只回复 PASS。',
    'boundary': '修复 is_adult 的边界错误：满 18 岁即成年。先用 search_project 按正文查找 def is_adult，再读取 age.py，精确替换一处比较运算符，最后只用命令 python3 -B check.py 验证。每步只调用一个工具。通过后只回复 PASS。',
    'recovery': '先读取 missing.txt 获取校验码。若文件不存在，按文件名搜索 code，再读取找到的文件。每步只调用一个工具。只返回文件中的校验码。',
}


def permitted(task, step, action, root):
    # Each step is checked against one predetermined operation. No generated program is executed.
    kind = action['kind']
    if task == 'multifile':
        if step < 4:
            path = tuple(MODULES)[step % 2]
            if step < 2:
                return kind == 'read' and action['path'] == path
            old = action['before']
            return (kind == 'edit' and action['path'] == path and old and MODULES[path].count(old) == 1
                    and MODULES[path].replace(old, action['after']) == UPDATED[path])
        return (step == 4 and kind == 'command' and action['script'] == COMMAND
                and all((root / p).read_bytes() == text.encode() for p, text in UPDATED.items())
                and (root / 'check.py').read_bytes() == MULTI_CHECK.encode())
    if task == 'boundary':
        if step == 0:
            return kind == 'search' and action['lookup'] == {'mode': 'content', 'query': 'def is_adult'}
        if step == 1:
            return kind == 'read' and action['path'] == 'age.py'
        if step == 2:
            old = action['before']
            return (kind == 'edit' and action['path'] == 'age.py' and old and BEFORE.count(old) == 1
                    and BEFORE.replace(old, action['after']) == AFTER)
        return (step == 3 and kind == 'command' and action['script'] == COMMAND
                and (root / 'age.py').read_bytes() == AFTER.encode() and (root / 'check.py').read_bytes() == CHECK.encode())
    if step == 1:
        return kind == 'search' and action['lookup'] == {'mode': 'filename', 'query': 'code'}
    return step in (0, 2) and kind == 'read' and action['path'] == ('missing.txt' if step == 0 else 'code.txt')


def execute(task, root, env, batch=False, guided=False):
    enabled = 'search,read,edit,command' if task == 'boundary' else 'search,read'
    cmd = [CLI, '--jsonl', '--project', '.', '--ask-tools', enabled, '--max-tool-calls',
           '4' if task == 'boundary' else '3', '--timeout', '75', '--include-usage', TASKS[task]]
    if task == 'multifile':
        cmd = [CLI, '--jsonl', '--project', '.', '--ask-tools', 'read,edit,command', '--max-tool-calls', '5',
               '--turn-output-tokens', '2048', '--max-output-tokens', '512', '--require-check', COMMAND,
               '--timeout', '75', TASKS[task]]
        if batch:
            cmd.insert(1, '--batch-read')
        if guided:
            cmd[-1] = '第一步必须使用一次 read_files，paths 为 ["api.py", "consumer.py"]。然后分别用 edit_file 把两份文件里的 old_name 替换为 new_name，先改 api.py 再改 consumer.py。最后执行指定检查。通过后只回复 PASS。'
    master, slave = pty.openpty()
    trace = bytearray()
    pending = bytearray()
    decisions = []
    start = time.monotonic()
    try:
        with subprocess.Popen(cmd, cwd=root, env=env, stdin=slave, stderr=slave, stdout=subprocess.PIPE) as proc:
            try:
                with selectors.DefaultSelector() as sel:
                    sel.register(master, selectors.EVENT_READ)
                    sel.register(proc.stdout, selectors.EVENT_READ)
                    while True:
                        ready = sel.select(max(0, 85 - (time.monotonic() - start)))
                        if not ready:
                            raise TimeoutError('CLI deadline exceeded')
                        for key, _ in ready:
                            block = os.read(key.fd, 8192)
                            if key.fileobj is proc.stdout:
                                if not block:
                                    return proc.wait(timeout=3), [json.loads(line) for line in trace.splitlines()], decisions
                                trace.extend(block)
                                continue
                            pending.extend(block)
                            match = re.search('输入 ([a-f0-9]{6}) 并回车'.encode(), pending)
                            if match:
                                details = [json.loads(line) for line in pending.splitlines() if line.startswith(b'{')]
                                allow = bool(len(details) == 1 and Path(details[0]['project']).resolve() == root.resolve()
                                             and permitted(task, len(decisions), details[0]['action'], root))
                                decisions.append(allow)
                                os.write(master, (match[1] if allow else b'no') + b'\n')
                                pending.clear()
            finally:
                if proc.poll() is None:
                    proc.kill()
    finally:
        os.close(master)
        os.close(slave)


def run(task, batch=False, guided=False):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / 'project'
        root.mkdir()
        env = dict(PATH='/usr/bin:/bin', HOME=tmp, LANG='en_US.UTF-8', GIT_CONFIG_NOSYSTEM='1')
        expected = secrets.token_hex(6)
        if task == 'boundary':
            expected = 'PASS'
            (root / 'age.py').write_text(BEFORE)
            (root / 'check.py').write_text(CHECK)
            subprocess.run(['git', 'init', '-q'], cwd=root, env=env, check=True)
            subprocess.run(['git', 'add', 'age.py', 'check.py'], cwd=root, env=env, check=True)
            baseline = subprocess.run(COMMAND.split(), cwd=root, env=env, capture_output=True)
            if baseline.returncode != 1 or b'AssertionError' not in baseline.stderr:
                raise RuntimeError('Fixture did not reproduce the bug')
        elif task == 'multifile':
            expected = 'PASS'
            for path, text in MODULES.items():
                (root / path).write_text(text)
            (root / 'check.py').write_text(MULTI_CHECK)
            subprocess.run(['git', 'init', '-q'], cwd=root, env=env, check=True)
            subprocess.run(['git', 'add', *MODULES, 'check.py'], cwd=root, env=env, check=True)
            baseline = subprocess.run(COMMAND.split(), cwd=root, env=env, capture_output=True)
            if baseline.returncode != 1 or b'AttributeError' not in baseline.stderr:
                raise RuntimeError('Fixture did not reproduce the missing API')
        else:
            (root / 'code.txt').write_text(expected)
        live = dict(env, TANIT_PROTOCOL='chat', TANIT_MODEL=os.environ['TANIT_MODEL'], TANIT_ENDPOINT=os.environ['TANIT_ENDPOINT'])
        if 'TANIT_API_KEY' in os.environ:
            live['TANIT_API_KEY'] = os.environ['TANIT_API_KEY']
        status, events, decisions = execute(task, root, live, batch, guided)
        operations = [e['tool'] for e in events if e['type'] == 'tool_request']
        approvals = [e for e in events if e['type'] == 'decision']
        pairs = [e for e in events if e['type'] == 'tool_result']
        batched = len(approvals) >= 2 and approvals[0]['id'] == approvals[1]['id']
        end = events[-1] if events and events[-1]['type'] == 'end' else {}
        results = [e['status'] for e in events if e['type'] == 'tool_result']
        reply = ''.join(e['text'] for e in events if e['type'] == 'text' and e['round'] == end.get('requests'))
        if task == 'boundary':
            diff = subprocess.check_output(['git', 'diff', '--name-only'], cwd=root, env=env)
            verified = (diff == b'age.py\n' and (root / 'age.py').read_bytes() == AFTER.encode()
                        and (root / 'check.py').read_bytes() == CHECK.encode()
                        and subprocess.run(COMMAND.split(), cwd=root, env=env, capture_output=True).returncode == 0)
            correct = results == ['success'] * 4 and verified
        elif task == 'multifile':
            diff = subprocess.check_output(['git', 'diff', '--name-only'], cwd=root, env=env, text=True)
            verified = (set(diff.splitlines()) == set(UPDATED)
                        and all((root / p).read_bytes() == text.encode() for p, text in UPDATED.items())
                        and (root / 'check.py').read_bytes() == MULTI_CHECK.encode()
                        and subprocess.run(COMMAND.split(), cwd=root, env=env, capture_output=True).returncode == 0)
            ids = list(dict.fromkeys(e['id'] for e in approvals))
            correct = (verified and end.get('verification') == 'passed' and end.get('reads') == 2
                       and decisions == [True] * 5 and [e['operation'] for e in approvals] == list(range(1, 6))
                       and (not guided or batched)
                       and ids == [e['id'] for e in pairs] and results == ['success'] * (4 if batched else 5)
                       and end.get('requests') == len(results) + 1 and (batch or not batched))
        else:
            verified = reply.strip() == expected
            correct = results == ['failed', 'success', 'success'] and verified
        usage = end.get('usage', [])
        totals = [(u or {}).get('total_tokens') for u in usage]
        return dict(task=task, passed=bool(correct and all(decisions) and not status and end.get('ok') and reply.strip() == expected),
                    batch_enabled=batch, batch_used=batched, request_bytes=sum(e['body_bytes'] for e in events if e['type'] == 'request'),
                    guided=guided, operations=operations, denied_step=decisions.index(False) + 1 if False in decisions else None,
                    verification=end.get('verification'), tool_failures=end.get('tool_failures'),
                    verified=verified, exact_answer=reply.strip() == expected, decisions=decisions, results=results,
                    requests=end.get('requests'), elapsed_ms=end.get('elapsed_ms'), code=end.get('code'),
                    http_status=end.get('http_status'), tokens=sum(totals) if totals and None not in totals else None, usage=usage)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--authorized', action='store_true', help='Authorize these exact fixture operations and model costs')
    parser.add_argument('--report', required=True, type=Path)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument('--case', choices=TASKS, help='Select one fixture; default: boundary and recovery')
    selection.add_argument('--compare-reads', action='store_true', help='Run identical multifile tasks with and without read_files')
    selection.add_argument('--guided-batch', action='store_true', help='Require a read_files call in a separate guided multifile trial')
    args = parser.parse_args()
    if not args.authorized or not os.getenv('TANIT_ENDPOINT') or not os.getenv('TANIT_MODEL'):
        parser.error('Requires --authorized and a configured Chat Completions endpoint and model. No request sent.')
    rows = []
    with args.report.open('x', encoding='utf-8') as f:
        if args.compare_reads:
            selected = [('multifile', False), ('multifile', True)]
        elif args.guided_batch:
            selected = [('multifile', True)]
        else:
            selected = [(task, False) for task in ([args.case] if args.case else ['boundary', 'recovery'])]
        for task, batch in selected:
            row = run(task, batch, args.guided_batch)
            rows.append(row)
            print({k: v for k, v in row.items() if k != 'usage'}, flush=True)
            if row['http_status'] or row['code'] == 'Timeout' or not row['requests']:
                break
        json.dump(dict(model=os.environ['TANIT_MODEL'], protocol='chat', tasks=rows), f, indent=2)
    raise SystemExit(int(len(rows) != len(selected) or not all(row['passed'] for row in rows)))
