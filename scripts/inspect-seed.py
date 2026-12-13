"""Read-only seed inventory; prints counts and structural anomalies, never record values."""
from collections import Counter
from pathlib import Path
import csv

root = Path(__file__).resolve().parents[1] / 'seed'
data = {}
for path in sorted(root.glob('*.csv')):
    with path.open(encoding='utf-8-sig', newline='') as stream:
        rows = list(csv.DictReader(stream))
    data[path.stem] = rows
    print(f'{path.name}: rows={len(rows)}, fields={list(rows[0]) if rows else []}')

orgs = data['org_units']
ids = [r['org_unit_id'] for r in orgs]
idset = set(ids)
parents = [r['parent_org_unit_id'] for r in orgs if r['parent_org_unit_id'].strip()]
print('org types:', dict(Counter(r['org_type'] for r in orgs)))
print('org duplicate IDs:', len(ids)-len(idset))
print('org missing parents:', sum(parent not in idset for parent in parents))
print('org missing names:', sum(not r['org_name'].strip() for r in orgs))
print('org parent IDs not lower than child IDs:', sum(int(r['parent_org_unit_id']) >= int(r['org_unit_id']) for r in orgs if r['parent_org_unit_id'].strip()))
by_id = {r['org_unit_id']: r for r in orgs}
print('org parent-type relationships:', dict(Counter((r['org_type'], by_id[r['parent_org_unit_id']]['org_type']) for r in orgs if r['parent_org_unit_id'].strip() and r['parent_org_unit_id'] in by_id)))
codes = [r['org_code'] for r in orgs if r['org_code'].strip()]
print('org repeated codes:', len(codes)-len(set(codes)))
print('org explicit null spellings:', dict(Counter(v for r in orgs for v in r.values() if v in ('NULL','null','\\N'))))
department_ids = {r['department_id'] for r in data['departments']}
print('categories with missing department:', sum(bool(r['dept_id']) and r['dept_id'] not in department_ids for r in data['issue_categories']))
