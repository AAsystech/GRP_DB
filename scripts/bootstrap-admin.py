"""Repeat-safe initial administrator bootstrap using migration credentials."""
import os
import psycopg

email=os.environ.get('GRP_ADMIN_EMAIL','').strip()
dsn=os.environ.get('GRP_MIGRATION_DSN')
if not email or '@' not in email or not dsn:
    raise SystemExit('Set GRP_ADMIN_EMAIL and GRP_MIGRATION_DSN.')
with psycopg.connect(dsn) as conn:
    conn.execute('SELECT pg_advisory_xact_lock(791864721)')
    existing=conn.execute('SELECT email FROM grp.users WHERE user_type_id=3 AND role_id=1').fetchall()
    if len(existing)>1 or (existing and (existing[0][0] or '').strip().lower()!=email.lower()):
        raise SystemExit('Administrator bootstrap conflicts with existing administrator(s).')
    if not existing:
        conn.execute("INSERT INTO grp.users (user_type_id,role_id,email,is_active,is_verified,verification_method,verified_at,created_at) VALUES (3,1,%s,true,true,'ADMIN_PROVISIONED',now(),now())",(email,))
print('Administrator bootstrap verified.')
