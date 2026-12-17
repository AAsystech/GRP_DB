"""Verify canonical, non-transactional initial data counts without printing identities."""
import os
import psycopg
expected={'user_type':4,'roles':22,'departments':7,'countries':2,'org_units':118133}
with psycopg.connect(os.environ['GRP_MIGRATION_DSN']) as conn:
    for table, n in expected.items():
        got=conn.execute('SELECT count(*) FROM grp.'+table).fetchone()[0]
        print(table,got)
        if got!=n: raise SystemExit('Unexpected master count: '+table)
    checks={'employees':"SELECT count(*) FROM grp.users WHERE user_type_id=2", 'active_verified_employees':"SELECT count(*) FROM grp.users WHERE user_type_id=2 AND is_active AND is_verified AND verification_method='ADMIN_PROVISIONED'",'admins':"SELECT count(*) FROM grp.users WHERE user_type_id=3 AND role_id=1",'citizens':"SELECT count(*) FROM grp.users WHERE user_type_id=1",'vendors':"SELECT count(*) FROM grp.users WHERE user_type_id=4"}
    for label,sql in checks.items():print(label,conn.execute(sql).fetchone()[0])
    print('employees_with_jurisdiction',conn.execute("SELECT count(*) FROM grp.users u JOIN grp.org_units g ON g.org_unit_id=u.org_unit_id WHERE u.user_type_id=2").fetchone()[0])
