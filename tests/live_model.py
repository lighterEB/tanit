"""Opt-in, human-operated model acceptance using an isolated disposable project."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit


def verify(thread, marker, model):
    messages = thread['messages']
    records = thread.get('requests', [])
    if len(records) != 2 or len(messages) != 4:
        raise SystemExit('Expected one user turn with one tool call and two model requests.')
    if [m['role'] for m in messages] != ['user', 'assistant', 'tool', 'assistant']:
        raise SystemExit('Unexpected message sequence.')
    if marker in messages[0]['content'] or marker in messages[1]['content']:
        raise SystemExit('The marker was present before the tool result.')
    calls = messages[1].get('tool_calls', [])
    if len(calls) != 1 or calls[0]['function']['name'] != 'read_file':
        raise SystemExit('Expected a single read_file call.')
    call = calls[0]
    if json.loads(call['function']['arguments']) != {'path': 'check.txt'} or messages[2]['tool_call_id'] != call['id']:
        raise SystemExit('Unexpected file or unmatched tool result.')
    result = json.loads(messages[2]['content'])
    if result != {'status': 'success', 'text': marker} or marker not in messages[3]['content']:
        raise SystemExit('Tool output or final answer did not match the temporary file.')
    if [(r['first'], r['end']) for r in records] != [(0, 1), (0, 3)] or not all(r['model'] == model and r['tools'] for r in records):
        raise SystemExit('The request audit does not match the expected continuation.')
    if [r['kind'] for r in thread.get('outcomes', [])] != ['complete']:
        raise SystemExit('The model did not finish normally.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--authorized', action='store_true', help='Confirm permission to use the specified endpoint and any associated costs.')
    parser.add_argument('--auth', choices=('none', 'bearer'))
    opts = parser.parse_args()
    if not opts.authorized or not opts.auth:
        parser.error('Requires --authorized and --auth none|bearer. No request sent.')
    url = os.environ.get('TANIT_LIVE_ENDPOINT', '')
    model = os.environ.get('TANIT_LIVE_MODEL', '').strip()
    bearer = opts.auth == 'bearer'
    parsed = urlsplit(url)
    if not model or not parsed.hostname or parsed.username is not None or parsed.query or parsed.fragment:
        parser.error('Supply TANIT_LIVE_MODEL and a full TANIT_LIVE_ENDPOINT without user info, query or fragment.')
    if parsed.scheme != 'https' and not (parsed.scheme == 'http' and parsed.hostname in ('127.0.0.1', 'localhost')):
        parser.error('HTTPS is required outside loopback.')
    if sys.platform not in ('darwin', 'win32'):
        parser.error('A native macOS or Windows desktop is required.')
    binary = Path('zig-out/bin') / ('tanit-desktop.exe' if os.name == 'nt' else 'tanit-desktop')
    if not binary.is_file():
        parser.error('Build the native application first with zig build.')
    with tempfile.TemporaryDirectory() as home:
        env = {k: v for k, v in os.environ.items() if not k.upper().startswith(('TANIT_', 'NANOUI_'))}
        env.update(HOME=home, APPDATA=home)
        project = Path(home) / 'verification'
        project.mkdir()
        marker = secrets.token_hex(12)
        (project / 'check.txt').write_text(marker, encoding='utf-8')
        folder = Path(home) / ('Tanit' if os.name == 'nt' else 'Library/Application Support/Tanit')
        folder.mkdir(parents=True)
        session = folder / 'sessions.json'
        (folder / 'settings.json').write_text(json.dumps({'endpoint': url, 'model': model, 'bearer': bearer, 'tools': True}))
        session.write_text(json.dumps({'active': 0, 'follow': True, 'threads': [{
            'project': str(project), 'messages': [], 'interrupted': False,
            'draft': '只调用一次 read_file 读取 check.txt，原样回复其中的校验码。不要调用其他工具。'}]}))
        if bearer:
            print('请在设置中手动填写已授权的临时密钥并保存，不要点击测试连接。', flush=True)
        print('请核对目标和模型后发送，只批准读取 check.txt。若出现其他请求，请拒绝。收到最终回复后退出应用。', flush=True)
        subprocess.run([binary], env=env, check=True)
        thread = json.loads(session.read_bytes())['threads'][0]
        verify(thread, marker, model)
        origin = thread.get('origin')
        if isinstance(origin, str):
            origin = list(origin.encode())
        if origin != list(hashlib.sha256(url.encode()).digest()):
            raise SystemExit('The conversation did not use the specified endpoint.')
        print('将重新打开应用。请核对历史与发送详情，不要再次发送，确认后退出。', flush=True)
        subprocess.run([binary], env=env, check=True)
        recovered = json.loads(session.read_bytes())['threads'][0]
        if any(thread[k] != recovered[k] for k in ('messages', 'requests', 'outcomes')):
            raise SystemExit('The recovered transcript or request audit changed.')
        print('PASS: approved file result, correlated model continuation and restart without replay')


if __name__ == '__main__':
    main()
