"""Native playback, a disposable project and scripted Chat Completions (not live inference)."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Endpoint(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        lengths.append(int(self.headers['Content-Length']))
        requests.append(body)
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()

        def chunk(delta, reason=None):
            data = {'choices': [{'delta': delta, 'finish_reason': reason}]}
            self.wfile.write(('data: ' + json.dumps(data) + '\n\n').encode())
            if reason == 'tool_calls':
                usage = {'choices': [], 'usage': {'total_tokens': 100 + len(requests)}}
                self.wfile.write(('data: ' + json.dumps(usage) + '\n\ndata: [DONE]\n\n').encode())

        last = body['messages'][-1]
        mode = body['messages'][0]['content']
        if mode in ('找文件', '搜正文', '搜索上限') and len(requests) == 1:
            args = {'mode': 'filename' if mode == '找文件' else 'content',
                    'query': {'找文件': '你好', '搜正文': '文件内容', '搜索上限': '重复行'}[mode]}
            chunk({'tool_calls': [{'index': 0, 'id': 'find-1', 'type': 'function', 'function': {
                'name': 'search_project', 'arguments': json.dumps(args)}}]}, 'tool_calls')
            return
        scripts = {
            '验证': 'grep -q 版本二 src/你好.txt && printf 验证通过',
            '错误退出': 'printf 标准信息; printf 失败信息 >&2; exit 7',
            '拒绝执行': 'touch should-not-exist',
            '检查环境': 'test -z "$TANIT_API_KEY$UNRELATED_FIXTURE" && printf 环境隔离',
            '停止命令': 'sleep 30 & echo $! > child.pid.tmp && mv child.pid.tmp child.pid; wait',
        }
        verify_edit = mode == '修改' and len(requests) == 3
        if verify_edit or (mode in scripts and len(requests) == 1):
            chunk({'tool_calls': [{'index': 0, 'id': 'cmd-1', 'type': 'function', 'function': {
                'name': 'run_command', 'arguments': json.dumps({'command': scripts['验证' if verify_edit else mode]})}}]}, 'tool_calls')
            return
        if mode in ('修改', '冲突', '多处', '拒绝修改') and len(requests) == 2:
            if mode == '冲突':
                source.write_text('外部改动\n')
            args = {'path': 'src/你好.txt', 'old_text': '版本一', 'new_text': '版本二'}
            chunk({'tool_calls': [{'index': 0, 'id': 'edit-1', 'type': 'function', 'function': {
                'name': 'edit_file', 'arguments': json.dumps(args)}}]}, 'tool_calls')
            return
        if mode == '新建' and len(requests) == 1:
            args = {'path': 'src/new.txt', 'content': '新文件\n'}
            chunk({'tool_calls': [{'index': 0, 'id': 'create-1', 'type': 'function', 'function': {
                'name': 'create_file', 'arguments': json.dumps(args)}}]}, 'tool_calls')
            return
        if (last['role'] == 'tool' and mode not in ('上限', '重复')) or last['content'] == '继续':
            chunk({'content': '已完成'}, 'stop')
            return
        path = {'越界': '../private', '链接': 'link', '缺失': 'missing'}.get(last['content'], 'src/你好.txt')
        args = json.dumps({'path': path}, ensure_ascii=False)
        chunk({'content': '需要读取'})
        call_id = f'call-{len(requests)}' if mode == '上限' else 'call-1'
        chunk({'tool_calls': [{'index': 0, 'id': call_id, 'type': 'function',
                               'function': {'name': 'read_', 'arguments': args[:9]}}]})
        chunk({'tool_calls': [{'index': 0, 'function': {'name': 'file', 'arguments': args[9:]}}]}, 'tool_calls')


requests = []
lengths = []
with tempfile.TemporaryDirectory() as home, ThreadingHTTPServer(('127.0.0.1', 0), Endpoint) as server:
    env = dict(os.environ, HOME=home)
    for key in ('TANIT_ENDPOINT', 'TANIT_MODEL', 'TANIT_API_KEY'):
        env.pop(key, None)
    folder = Path(home) / 'Library/Application Support/Tanit'
    folder.mkdir(parents=True)
    project = Path(home) / 'project'
    source = project / 'src/你好.txt'
    source.parent.mkdir(parents=True)
    source.write_text('文件内容 42')
    (Path(home) / 'private').write_text('禁止访问')
    (project / 'link').symlink_to(Path(home) / 'private')
    url = f'http://127.0.0.1:{server.server_port}/v1/chat/completions'
    (folder / 'settings.json').write_text(json.dumps({'endpoint': url, 'model': 'agent', 'tools': True, 'include_usage': True}))
    session = folder / 'sessions.json'
    threading.Thread(target=server.serve_forever, daemon=True).start()

    def run(prompt, action='', fresh=True):
        if fresh:
            session.write_text(json.dumps({'active': 0, 'follow': True, 'dark': False, 'threads': [
                {'project': str(project), 'draft': '', 'messages': [], 'interrupted': False}]}))
        requests.clear()
        lengths.clear()
        steps = f'click:输入消息;type:{prompt};key:enter;live:0.5'
        if action:
            actions = action if isinstance(action, list) else [action] * (4 if prompt == '上限' else 1)
            for idx, button in enumerate(actions):
                wait = '1.2' if prompt == '停止命令' and idx == 0 else '0.6'
                steps += f';click:{button};live:{wait}'
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-snapshot={home}/agent.png',
                        '--nanoui-script=' + steps], env=env, check=True, timeout=12)
        assert requests and requests[0]['tools'][0]['function']['name'] == 'read_file', requests
        for tool in requests[0]['tools']:
            params = tool['function']['parameters']
            assert set(params['required']) == set(params['properties'])
        assert requests[0]['parallel_tool_calls'] is False
        assert '禁止访问' not in json.dumps(requests, ensure_ascii=False)
        thread = json.loads(session.read_text())['threads'][0]
        records = thread['requests'][-len(requests):]
        assert len(records) == len(requests)
        if prompt == '修改':
            assert [r.get('usage', {}).get('total_tokens') if r.get('usage') else None for r in records] == [101, 102, 103, None]
        for sent, size, body in zip(records, lengths, requests):
            assert body['stream_options'] == {'include_usage': True}
            assert sent['destination'] == f'http://127.0.0.1:{server.server_port}'
            assert sent['tools'] and sent['model'] == body['model'] and sent['body_bytes'] == size
            assert thread['messages'][sent['first']:sent['end']] == body['messages']
        return thread

    try:
        (project / '.private').write_text('文件内容 禁止访问')
        (project / 'many.txt').write_text('重复行\n' * 110)
        (Path(home) / 'private').write_text('文件内容 禁止访问')
        run('搜正文', '拒绝')
        assert len(requests) == 1
        run('找文件', '确认搜索')
        names = json.loads(requests[1]['messages'][-1]['content'])['text']
        assert 'src/你好.txt' in names and '文件内容' not in names
        run('搜正文', '确认搜索')
        hits = json.loads(requests[1]['messages'][-1]['content'])['text']
        assert 'src/你好.txt:1: 文件内容 42' in hits and '1 项匹配' in hits, hits
        run('搜索上限', '确认搜索')
        capped = json.loads(requests[1]['messages'][-1]['content'])['text']
        assert '结果不完整' in capped and capped.count('重复行') == 100
        thread = run('读取', '允许一次')
        assert len(requests) == 2, requests
        assert requests[0]['messages'] == [{'role': 'user', 'content': '读取'}]
        messages = requests[1]['messages']
        assert messages[1]['content'] == '需要读取'
        call = messages[1]['tool_calls'][0]
        assert call['id'] == 'call-1' and call['function']['name'] == 'read_file'
        assert json.loads(call['function']['arguments']) == {'path': 'src/你好.txt'}
        assert messages[2]['role'] == 'tool' and messages[2]['tool_call_id'] == 'call-1'
        assert json.loads(messages[2]['content']) == {'status': 'success', 'text': '文件内容 42'}, messages
        assert thread['messages'] == messages + [{'role': 'assistant', 'content': '已完成'}]
        source.write_text('不可重放')
        run('继续', fresh=False)
        assert len(requests) == 1 and requests[0]['messages'][:-1] == thread['messages']
        # A completed read must remain auditable even when the continuation exceeds the budget.
        config_file = folder / 'settings.json'
        config = json.loads(config_file.read_text())
        source.write_text('文' * 12000)
        config_file.write_text(json.dumps(dict(config, context_kib=32)))
        bounded = run('小预算读取', '允许一次')
        assert len(requests) == 1 and bounded['outcomes'][-1]['kind'] == 'context_limit'
        assert json.loads(bounded['messages'][-1]['content'])['text'] == source.read_text()
        config_file.write_text(json.dumps(dict(config, context_kib=512)))
        expanded = run('大预算读取', '允许一次')
        assert len(requests) == 2 and expanded['outcomes'][-1]['kind'] == 'complete'
        assert json.loads(requests[1]['messages'][-1]['content'])['text'] == source.read_text()
        config_file.write_text(json.dumps(config))
        source.write_text('不可重放')
        denied = run('拒绝读取', '拒绝')
        assert len(requests) == 1 and '拒绝' in denied['messages'][-1]['content']
        assert json.loads(denied['messages'][-1]['content'])['status'] == 'denied'
        interrupted = run('取消读取', '停止')
        assert len(requests) == 1 and interrupted['interrupted']
        for prompt in ('链接', '缺失'):
            run(prompt, '允许一次')
            assert len(requests) == 2 and '读取失败' in requests[1]['messages'][-1]['content']
            assert json.loads(requests[1]['messages'][-1]['content'])['status'] == 'failed'
        limited = run('上限', '允许一次')
        assert len(requests) == 5 and sum(m['role'] == 'tool' for m in limited['messages']) == 4
        assert not limited['interrupted']
        duplicate = run('重复', '允许一次')
        assert len(requests) == 2 and not duplicate['interrupted']
        assert not run('越界')['interrupted']
        assert len(requests) == 1
        source.write_text('标题\n版本一\n末尾\n')
        git = ['git', '-C', str(project)]
        subprocess.run(git + ['init', '-q'], check=True)
        subprocess.run(git + ['add', '--', 'src/你好.txt'], check=True)
        denied = run('拒绝修改', ['允许一次', '拒绝'])
        assert json.loads(denied['messages'][-1]['content'])['status'] == 'denied'
        assert source.read_text() == '标题\n版本一\n末尾\n'
        completed = run('修改', ['允许一次', '确认修改', '确认运行'])
        assert len(requests) == 4 and json.loads(requests[2]['messages'][-1]['content'])['status'] == 'success'
        assert [m.get('tool_call_id') for m in completed['messages'] if m['role'] == 'tool'] == ['call-1', 'edit-1', 'cmd-1']
        assert '验证通过' in requests[-1]['messages'][-1]['content']
        assert completed['messages'][-1] == {'role': 'assistant', 'content': '已完成'}
        assert source.read_text() == '标题\n版本二\n末尾\n'
        diff = subprocess.check_output(git + ['diff', '--no-ext-diff', '--no-textconv', '--', 'src/你好.txt']).decode()
        assert '-版本一\n+版本二\n' in diff, diff
        review = Path(home) / 'review'
        subprocess.run(['zig-out/bin/tanit-desktop', f'--nanoui-play=wait:0.5;tap:文件;wait:0.4;tap:未暂存;wait:0.6;ax:{review};menukey:q'],
                       env=env, check=True, timeout=14)
        assert '-版本一' in review.read_text() and '+版本二' in review.read_text()
        assert len(requests) == 4, 'review or restart repeated a request'
        env.update(TANIT_API_KEY='unused-test-key', UNRELATED_FIXTURE='unrelated')
        for prompt, status, evidence in [('验证', 'success', ('退出码：0', '验证通过')),
                                         ('检查环境', 'success', ('环境隔离',)),
                                         ('错误退出', 'failed', ('退出码：7', '标准信息', '失败信息'))]:
            result = run(prompt, '确认运行')
            assert len(requests) == 2 and requests[1]['messages'][-1]['tool_call_id'] == 'cmd-1'
            output = json.loads(requests[1]['messages'][-1]['content'])
            assert output['status'] == status and all(piece in output['text'] for piece in evidence), output
            assert result['messages'][-2]['content'] == requests[1]['messages'][-1]['content']
        run('拒绝执行', '拒绝')
        assert len(requests) == 1 and not (project / 'should-not-exist').exists()
        canceled = run('停止命令', ['确认运行', '停止'])
        assert len(requests) == 1 and canceled['interrupted']
        assert json.loads(canceled['messages'][-1]['content'])['status'] == 'canceled'
        pid = int((project / 'child.pid').read_text())
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError('child remained after cancellation')
        source.write_text('版本一\n版本一\n')
        run('多处', ['允许一次', '确认修改'])
        assert source.read_text() == '版本一\n版本一\n' and '唯一匹配' in requests[-1]['messages'][-1]['content']
        source.write_text('版本一\n')
        run('冲突', ['允许一次', '确认修改'])
        assert source.read_text() == '外部改动\n' and '发生变化' in requests[-1]['messages'][-1]['content']
        created = project / 'src/new.txt'
        run('新建', '确认创建')
        assert created.read_text() == '新文件\n'
        created.write_text('保留已有文件')
        run('新建', '确认创建')
        assert created.read_text() == '保留已有文件' and '已存在' in requests[-1]['messages'][-1]['content']
        print('PASS: approved read/edit/command, Git review, child cancellation, environment isolation and conflict protection')
    finally:
        server.shutdown()
