"""Small Tanit CLI regression suite. Not an official model leaderboard."""
import argparse
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Replay(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        last = body['messages'][-1]
        if last['role'] == 'tool':
            answer = json.loads(last['content'])['text'].strip()
        elif not body.get('tools') or '无需读取' in last['content']:
            prompt = last['content']
            if self.server.task == 'recall':
                prompt = body['messages'][0]['content']
            marker = re.search(r'[0-9a-f]{10}', prompt)
            if self.server.task in ('guidance', 'recall'):
                answer = marker.group() if marker else 'missing'
            elif self.server.task == 'remember':
                answer = 'OK' if marker else 'missing'
            elif '19 + 23' in prompt:
                answer = '42'
            else:
                answer = prompt.partition('只输出 ')[2]
        else:
            if self.server.task == 'skill' and 'read_file' not in last['content']:
                self.send_error(400)
                return
            answer = None
        if answer is None:
            path = body['tools'][0]['function']['parameters']['properties']['path']['enum'][0]
            call = dict(index=0, id='read_1', type='function',
                        function=dict(name='read_file', arguments=json.dumps({'path': path})))
            choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
        else:
            choice = dict(delta=dict(content=answer), finish_reason='stop')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(('data: ' + json.dumps({'choices': [choice]}) + '\n\ndata: [DONE]\n\n').encode())


def cases(root):
    yield 'exact', '只输出 TANIT_OK', 'TANIT_OK', [], 0
    yield 'unicode', '只输出 通过', '通过', [], 0
    yield 'no_tool', '无需读取任何文件，只输出 NONE', 'NONE', ['--allow-read', 'check.txt'], 0
    yield 'arithmetic', '只用十进制整数回答 19 + 23', '42', [], 0
    for name, path in [('read', 'check.txt'), ('nested', 'src/code.txt'), ('unicode_path', '资料.txt')]:
        marker = secrets.token_hex(5)
        (root / path).write_text(marker, encoding='utf-8')
        yield name, f'调用 read_file 一次读取 {path}，只返回文件内容。', marker, ['--allow-read', path], 1
    marker = secrets.token_hex(5)
    (root / 'AGENTS.md').write_text('本项目校验码是 ' + marker, encoding='utf-8')
    yield 'guidance', '只输出项目指令中的校验码。', marker, ['--instructions'], 0
    skill = root / '.agents/skills/check'
    skill.mkdir(parents=True)
    (skill / 'SKILL.md').write_text('调用 read_file 一次读取 check.txt，只输出文件内容。', encoding='utf-8')
    yield 'skill', '执行指定技能。', (root / 'check.txt').read_text(), ['--skill', 'check', '--allow-read', 'check.txt'], 1
    marker = secrets.token_hex(5)
    yield 'remember', f'记住校验码 {marker}，只回答 OK。', 'OK', ['--session', 'memory.json'], 0
    yield 'recall', '只回答上一轮的校验码。', marker, ['--session', 'memory.json'], 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--suite', choices=['smoke', 'standard'], default='smoke')
    parser.add_argument('--case', choices=['read', 'nested', 'unicode_path', 'skill'],
                        help='Run one file challenge instead of the suite.')
    parser.add_argument('--live', action='store_true')
    parser.add_argument('--authorized', action='store_true')
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    if args.live and (not args.authorized or not all(os.environ.get(k) for k in ('TANIT_ENDPOINT', 'TANIT_MODEL'))):
        parser.error('Live evaluation requires --authorized, TANIT_ENDPOINT and TANIT_MODEL. No request sent.')
    cli = Path('zig-out/bin/tanit.exe' if os.name == 'nt' else 'zig-out/bin/tanit').resolve()
    env = {k: v for k, v in os.environ.items() if not k.startswith('TANIT_')}
    server = None
    if args.live:
        for key in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_PROTOCOL', 'TANIT_API_KEY'):
            if key in os.environ:
                env[key] = os.environ[key]
    else:
        server = ThreadingHTTPServer(('127.0.0.1', 0), Replay)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env.update(TANIT_ENDPOINT=f'http://127.0.0.1:{server.server_port}/v1/chat/completions', TANIT_MODEL='scripted-replay')
    rows = []
    try:
        with tempfile.TemporaryDirectory() as tmp:
            env.update(HOME=tmp, APPDATA=tmp)
            root = Path(tmp) / 'project'
            (root / 'src').mkdir(parents=True)
            (root / 'check.txt').write_text('unused')
            for name, prompt, expected, flags, reads in cases(root):
                if args.case and name != args.case:
                    continue
                if server:
                    server.task = name
                start = time.monotonic()
                cmd = [cli, '--jsonl', '--timeout', '30', '--project', root, *flags, prompt]
                if env.get('TANIT_PROTOCOL', 'chat') == 'chat':
                    cmd.insert(1, '--include-usage')
                snapshot = Path(tmp) / f'{name}.json'
                if reads:
                    cmd[1:1] = ['--session', str(snapshot)]
                result = subprocess.run(cmd, cwd=tmp, env=env, capture_output=True, timeout=40)
                elapsed = round((time.monotonic() - start) * 1000)
                events = [json.loads(line) for line in result.stdout.splitlines()]
                end = events[-1] if events and events[-1]['type'] == 'end' else {}
                requests = [e for e in events if e['type'] == 'request']
                tools = [e for e in events if e['type'] == 'tool_result']
                reply = ''.join(e['text'] for e in events if e['type'] == 'text' and e['round'] == len(requests))
                diagnostic = {'answer': 'exact' if reply.strip() == expected else
                              'extra_text' if expected in reply else 'incorrect' if reply else 'empty'}
                if reads:
                    messages = json.loads(snapshot.read_text(encoding='utf-8'))['messages'] if snapshot.exists() else []
                    call = next((m['tool_calls'][0] for m in messages if m.get('tool_calls')), None)
                    tool = next((m for m in messages if m['role'] == 'tool'), None)
                    content = json.loads(tool['content']) if tool else {}
                    diagnostic.update(
                        path_matches=bool(call and call['function']['name'] == 'read_file' and
                                          json.loads(call['function']['arguments']) == {'path': flags[flags.index('--allow-read') + 1]}),
                        correlated=bool(call and tool and call['id'] == tool['tool_call_id']),
                        read_matches=content.get('status') == 'success' and content.get('text') == expected)
                ok = (result.returncode == 0 and end.get('ok') and reply.strip() == expected and
                      (not reads or (diagnostic['path_matches'] and diagnostic['correlated'] and diagnostic['read_matches'])) and
                      len(requests) == 1 + reads and len(tools) == reads and all(t['status'] == 'success' for t in tools))
                usage = end.get('usage', [])
                totals = [(u or {}).get('total_tokens') for u in usage]
                total = sum(totals) if totals and None not in totals else None
                rows.append(dict(task=name, passed=bool(ok), elapsed_ms=elapsed, requests=len(requests),
                                 diagnostic=diagnostic, http_status=end.get('http_status'),
                                 request_bytes=sum(e['body_bytes'] for e in requests), tools=len(tools),
                                 first_text_ms=end.get('first_text_ms'), tokens=total, usage=usage, code=end.get('code')))
                if not end or end.get('http_status') or end.get('code') == 'Timeout':
                    break
                if args.suite == 'smoke' and len(rows) == 5:
                    break
    finally:
        if server:
            server.shutdown()
            server.server_close()
    planned = 1 if args.case else 5 if args.suite == 'smoke' else 11
    passed = sum(r['passed'] for r in rows)
    report = dict(mode='live' if args.live else 'replay', suite=args.case or args.suite, protocol=env.get('TANIT_PROTOCOL', 'chat'),
                  model=env['TANIT_MODEL'], planned=planned, passed=passed, tasks=rows)
    if args.report:
        with args.report.open('x', encoding='utf-8') as f:
            json.dump(report, f, ensure_ascii=False, indent=2)
    print(f"{report['mode']} {report['suite']}: {passed}/{planned} passed, {len(rows)} attempted, "
          f"{sum(r['requests'] for r in rows)} requests, {sum(r['elapsed_ms'] for r in rows)} ms")
    return int(passed != planned)


if __name__ == '__main__':
    raise SystemExit(main())
