"""Check canonical seed scope without printing directory values."""
from pathlib import Path
import re
root=Path(__file__).resolve().parents[1]
seed=(root/'seed/seed.sql').read_text(encoding='utf-8')
assert {m.group(1) for m in re.finditer(r'^INSERT INTO grp\.([a-z_]+)\s*\(',seed,re.M)}=={'user_type','roles','departments','countries','org_units','users'}
m=re.search(r'^INSERT INTO grp\.users \(([^)]*)\) VALUES',seed,re.M)
assert m
assert {x.strip() for x in m.group(1).split(',')}=={'user_id','user_type_id','role_id','department_id','first_name','last_name','display_name','email','country_id','employment_status','availability_status','is_active','is_verified','verification_method','verified_at','created_at','org_unit_id'}
assert not re.search(r'password_hash|BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY|grp\.(?:auth_challenges|auth_sessions|tickets|ticket_assignments|ticket_activity|ai_runs)\b',seed,re.I)
assert not (root/'seed/neon-seed-full.sql').exists()
assert not list((root/'seed').glob('*.csv'))
print('Canonical seed contains approved table and directory columns; private dump and CSVs are absent.')
