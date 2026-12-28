"""Explicit, billable smoke test for one configured protocol, without a GUI."""
import argparse
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument('--authorized', action='store_true')
parser.add_argument('--case', choices=('text', 'tool', 'both'), default='both')
args = parser.parse_args()
if not args.authorized or not all(os.environ.get(k) for k in ('TANIT_ENDPOINT', 'TANIT_MODEL')):
    parser.error('Require --authorized, TANIT_ENDPOINT and TANIT_MODEL. No request sent.')
cli = Path('zig-out/bin/tanit-cli.exe' if os.name == 'nt' else 'zig-out/bin/tanit-cli').resolve()
protocol = os.environ.get('TANIT_PROTOCOL', 'chat')


def invoke(*opts, prompt=''):
    result = subprocess.run([cli, *opts, '--json', '--timeout', '45'], input=prompt.encode(),
                            capture_output=True, timeout=55)
    key = os.environ.get('TANIT_API_KEY', '').encode()
    if key and key in result.stdout + result.stderr:
        raise RuntimeError('credential in process output')
    if result.returncode:
        import re
        codes = re.findall(rb'HTTP [0-9]+|\([A-Za-z]+\)', result.stderr)
        raise RuntimeError((protocol, result.returncode, codes[:3]))
    return json.loads(result.stdout)


def verify(case, expected, result, reads):
    assert result['protocol'] == protocol and result['model'] == os.environ['TANIT_MODEL']
    assert result['requests'] == 1 + reads and result['reads'] == reads, 'unexpected request or read count'
    assert result['text'].strip() == expected, 'response did not match the challenge'
    print('PASS', protocol, case, 'requests', result['requests'], 'first_text_ms', result['first_text_ms'],
          'elapsed_ms', result['elapsed_ms'])


if args.case in ('text', 'both'):
    assert any(row['id'] == os.environ['TANIT_MODEL'] for row in invoke('models'))
    verify('text', 'TANIT_OK', invoke('chat', prompt='只回复 TANIT_OK，不要输出其他内容。'), 0)
if args.case in ('tool', 'both'):
    with tempfile.TemporaryDirectory() as directory:
        project = Path(directory)
        marker = secrets.token_hex(6)
        (project / 'check.txt').write_text(marker)
        skill = project / '.agents/skills/verify'
        skill.mkdir(parents=True)
        (skill / 'SKILL.md').write_text('请使用 read_file 工具读取 check.txt 一次。只返回文件中的校验码，不要输出解释或 Markdown。', encoding='utf-8')
        result = invoke('chat', '--project', directory, '--skill', 'verify', '--allow-read', 'check.txt',
                        prompt='请根据项目技能完成校验。必须调用工具，不能猜测。')
        verify('skill + read_file', marker, result, 1)
