"""Validate the image-input learning record and execute a selected CI guardrail."""
import argparse
import json
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument('name', choices=['backend', 'frontend'])
parser.add_argument('--validate-only', action='store_true')
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
record = json.loads((root / 'state/learning-registry/LEARN-2026-HEIC-INPUT.json').read_text())
for filename in ('LEARN-2026-MEDIA-PREFLIGHT.json', 'LEARN-2026-003.json', 'LEARN-2026-004.json'):
    media_record = json.loads((root / 'state/learning-registry' / filename).read_text())
    if media_record['status'] != 'enforced' or not media_record['guardrails']:
        raise SystemExit('Media learning guardrail is not enforced')
    for guardrail in media_record['guardrails']:
        if not (root / guardrail['path']).is_file():
            raise SystemExit('Missing media guardrail: ' + guardrail['path'])
    if media_record['verification_commands'] != [record['verification_commands'][0]]:
        raise SystemExit('Media must share the required backend regression command')
if record['status'] != 'enforced' or not record['guardrails']:
    raise SystemExit('Upload learning guardrail is not enforced')
for guardrail in record['guardrails']:
    if not (root / guardrail['path']).is_file():
        raise SystemExit('Missing guardrail: ' + guardrail['path'])
command = next(item for item in record['verification_commands'] if item['name'] == args.name)
cwd = (root / command['cwd']).resolve()
if not cwd.is_relative_to(root) or not command['required'] or not all(isinstance(arg, str) for arg in command['argv']):
    raise SystemExit('Invalid required verification command')
print('Validated required upload guardrail: ' + args.name, flush=True)
if not args.validate_only:
    subprocess.run(command['argv'], cwd=cwd, check=True)
