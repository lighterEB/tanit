"""Only explicitly selected project guidance enters an editable user draft."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def do_POST(self):
        received.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(b'data: {"choices":[{"delta":{"content":"OK"}}]}\n\ndata: [DONE]\n\n')


received = []
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    env = dict(os.environ, HOME=home)
    for key in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(key, None)
    folder = Path(home) / 'Library/Application Support/Tanit'
    folder.mkdir(parents=True)
    project = Path(home) / 'example'
    skills = project / '.agents/skills'
    skill = skills / 'review/SKILL.md'
    skill.parent.mkdir(parents=True)
    skill.write_text('---\nname: review\n---\n检查变更前后的行为。')
    (skills / 'other').mkdir()
    (skills / 'other/SKILL.md').write_text('未选择的内容')
    (skills / 'linked').symlink_to(skills / 'other')
    (project / 'AGENTS.md').write_text('保留测试断言。')
    design = project / 'DESIGN.md'
    design.write_text('保留明暗主题。')
    (folder / 'settings.json').write_text(json.dumps({'endpoint': f'http://127.0.0.1:{server.server_port}/v1/chat/completions', 'model': 'fixture'}))
    session = folder / 'sessions.json'
    session.write_text(json.dumps({'active': 0, 'follow': True, 'threads': [
        {'project': str(project), 'draft': '请审查', 'messages': [], 'interrupted': False}]}))
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def run(steps):
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/instructions.png',
                        '--nanoui-script=' + steps], env=env, check=True, timeout=15)

    try:
        browse = 'click:文件;live:0.3;click:指令与技能;live:0.3;'
        run(browse + 'click:other;live:0.3;click:关闭')
        run(browse + 'click:设计规范;live:0.3;click:关闭')
        assert not received and json.loads(session.read_text())['threads'][0]['draft'] == '请审查'
        run(browse + 'click:项目指令;live:0.3;click:加入草稿;' + browse + 'click:review;live:0.3;click:加入草稿')
        run(browse + 'click:设计规范;live:0.3;click:加入草稿')
        draft = json.loads(session.read_text())['threads'][0]['draft']
        assert not received and draft.startswith('请审查')
        assert 'AGENTS.md' in draft and '保留测试断言。' in draft
        assert '【设计规范：DESIGN.md】' in draft and draft.count(design.read_text()) == 1
        assert '.agents/skills/review/SKILL.md' in draft and skill.read_text() in draft
        assert '未选择的内容' not in draft
        skill.write_text('后续变更不得自动发送')
        design.write_text('未预览的新规范')
        subprocess.run(['zig-out/bin/tanit-desktop', '--nanoui-play=wait:0.5;axpress:发送;wait:0.7;menukey:q'],
                       env=env, check=True, timeout=12)
        assert len(received) == 1 and received[0]['messages'] == [{'role': 'user', 'content': draft}]
        assert 'tools' not in received[0]
        run('click:新建对话;click:最近项目;live:0.3;click:example;live:0.3')
        restored = json.loads(session.read_text())
        fresh = restored['threads'][restored['active']]
        assert len(restored['threads']) == 2 and fresh['project'] == str(project)
        assert not fresh['draft'] and not fresh['messages'] and fresh['visited'] > 0
        assert len(received) == 1
        print('PASS: reviewed AGENTS and skills, no escalation, fresh thread from recent project')
    finally:
        server.shutdown()
