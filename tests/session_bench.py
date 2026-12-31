"""macOS CLI session benchmark: local SSE, four approved reads, no live credentials."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import pty
import re
import select
import statistics
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers['Content-Length']))
        s = self.server
        step = len(s.arrivals)
        s.arrivals.append(time.monotonic_ns())
        if step:
            observe(s)
        if step < 4:
            call = dict(index=0, id=f'c{step}', type='function', function=dict(name='read_file', arguments='{"path":"test.txt"}'))
            choice = dict(delta=dict(tool_calls=[call]), finish_reason='tool_calls')
        else:
            choice = dict(delta=dict(content='完成'), finish_reason='stop')
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(('data: ' + json.dumps(dict(choices=[choice])) + '\n\n').encode())


def observe(s):
    # Atomic replacement changes file identity, even for equal-length checkpoints.
    pending = s.session.with_suffix('.json.pending')
    path = pending if pending.exists() else s.session
    st = path.stat()
    stamp = (path, st.st_ino, st.st_ctime_ns)
    if stamp != s.stamp:
        s.sizes.append(st.st_size)
        s.stamp = stamp


def sample(cli, s, seed, root, env):
    s.arrivals, s.sizes = [], []
    s.session.write_bytes(seed)
    s.stamp = None
    observe(s)
    s.sizes.clear()  # Exclude the seed.
    master, slave = pty.openpty()
    start = time.monotonic_ns()
    proc = subprocess.Popen(['/usr/bin/time', '-l', '-o', root/'usage', cli, '--project', '.', '--session', s.session,
                             '--ask-tools', 'read', '--json', '读取'], cwd=root, env=env,
                            stdin=slave, stderr=slave, stdout=subprocess.PIPE)
    os.close(slave)
    try:
        for _ in range(4):
            data = b''
            while not (match := re.search('输入 ([a-f0-9]{6}) 并回车'.encode(), data)):
                assert select.select([master], [], [], 10)[0], data
                chunk = os.read(master, 8192)
                assert chunk, data
                data += chunk
            observe(s)
            os.write(master, match[1] + b'\n')
        stdout, _ = proc.communicate(timeout=10)
        end = time.monotonic_ns()
        assert proc.returncode == 0 and json.loads(stdout)['reads'] == 4 and len(s.arrivals) == 5
        rss = int(re.search(rb'(\d+)\s+maximum resident set size', (root/'usage').read_bytes())[1])
        saved = json.loads(s.session.read_bytes())
        assert saved['outcomes'][-1]['kind'] == 'complete' and saved['messages'][-1]['content'] == '完成'
        assert len(saved['messages']) == 2 * (len(saved['outcomes']) - 1) + 10
        assert not s.session.with_suffix('.json.pending').exists()
        observe(s)
        return [(s.arrivals[0] - start)/1e6, (end-start)/1e6, rss, sum(s.sizes), len(s.sizes)]
    finally:
        os.close(master)
        if proc.poll() is None:
            proc.kill()
            proc.wait()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cli', type=Path, nargs='+')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp, HTTPServer(('127.0.0.1', 0), Fixture) as server:
        root = Path(tmp).resolve()
        (root/'test.txt').write_text('fixture')
        server.session = root/'history.json'
        url = f'http://127.0.0.1:{server.server_port}/v1/chat/completions'
        env = dict(PATH='/usr/bin:/bin', HOME=str(root), TANIT_ENDPOINT=url, TANIT_MODEL='fixture')
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            for turns in (10, 480, 512, 2048):
                seed = json.dumps(dict(version=1, origin=list(hashlib.sha256(url.encode()).digest()), model='fixture',
                    project=str(root), messages=[dict(role='user', content='q'), dict(role='assistant', content='a'*2048)]*turns,
                    outcomes=[dict(end=2*i+2, kind='complete') for i in range(turns)]), separators=(',', ':')).encode()
                results = {p: [] for p in args.cli}
                for i in range(6):
                    for cli in (args.cli if i%2 == 0 else reversed(args.cli)):
                        row = sample(cli.resolve(), server, seed, root, env)
                        if i:
                            results[cli].append(row)
                for cli, samples in results.items():
                    print(cli, turns, 'turns, seed bytes', len(seed), 'median first POST ms / total ms / peak RSS bytes / published bytes / publications:',
                          [round(statistics.median(col), 2) for col in zip(*samples)])
        finally:
            server.shutdown()
