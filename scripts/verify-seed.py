"""Verify the owner-provided seed files before any local Liquibase execution."""
from pathlib import Path
import csv
import hashlib
import json
import sys

root = Path(__file__).resolve().parents[1] / 'seed'
expected = {'countries.csv', 'departments.csv', 'emp_roles.csv', 'issue_categories.csv',
            'org_units.csv', 'sys_user_roles.csv', 'user_type.csv'}
try:
    manifest = json.loads((root / 'manifest.json').read_text(encoding='utf-8'))
    files = manifest['files']
    if set(files) != expected:
        raise ValueError('Seed manifest file list is invalid')
    for name in sorted(expected):
        path = root / name
        with path.open('rb') as stream:
            digest = hashlib.file_digest(stream, 'sha256').hexdigest()
        if digest != files[name]['sha256']:
            raise ValueError(f'Seed checksum mismatch: {name}')
        with path.open(encoding='utf-8-sig', newline='') as stream:
            count = sum(1 for _ in csv.DictReader(stream))
        if count != files[name]['rows']:
            raise ValueError(f'Seed row-count mismatch: {name}')
    print('Owner reference files match the recorded checksums and row counts.')
except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as exc:
    print(f'Seed verification failed: {exc}', file=sys.stderr)
    sys.exit(1)
