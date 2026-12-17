"""Validate canonical master and employee data in an initial isolated database."""
import os
import psycopg

with psycopg.connect(os.environ['GRP_MIGRATION_DSN']) as c:
    assert dict(c.execute('SELECT user_type_id,type_code FROM grp.user_type').fetchall())=={1:'CITIZEN',2:'GOVT_EMP',3:'SYSTEM_USER',4:'VENDOR'}
    roles=dict(c.execute('SELECT role_id,user_type_id FROM grp.roles').fetchall())
    assert roles=={**{i:3 for i in range(1,6)},**{i:2 for i in [10,11,12,13,14,20,21,22,23,30,31,32,33,34,40,41,42]}}
    departments={x[0] for x in c.execute('SELECT department_code FROM grp.departments')}
    assert departments=={'PR_ADMIN','RWS','PR_ENG','SANITATION','MGNREGS','PMAY','REVENUE'}
    assert c.execute('SELECT count(*) FROM grp.countries').fetchone()[0]==2
    assert c.execute('SELECT count(*) FROM grp.org_units').fetchone()[0]==118133
    total,mapped,active,verified,missing_email=c.execute("""SELECT count(*),count(*) FILTER (WHERE department_id IS NOT NULL AND role_id IS NOT NULL AND org_unit_id IS NOT NULL),count(*) FILTER (WHERE is_active),count(*) FILTER (WHERE is_verified AND verification_method='ADMIN_PROVISIONED'),count(*) FILTER (WHERE email IS NULL OR btrim(email)='') FROM grp.users WHERE user_type_id=2""").fetchone()
    assert (total,mapped,active,verified,missing_email)==(126,126,126,126,0)
    assert c.execute('SELECT count(*) FROM grp.users WHERE user_type_id=3 AND role_id=1 AND is_active AND is_verified').fetchone()[0]==1
    assert c.execute('SELECT count(*) FROM grp.users WHERE user_type_id IN (1,4)').fetchone()[0]==0
    for table in ['tickets','ticket_assignments','ticket_activity','ticket_attachments','ticket_resolution_plans','ticket_tasks','ai_runs','ai_agent_executions','auth_challenges','auth_sessions']:
        assert c.execute('SELECT count(*) FROM grp.'+table).fetchone()[0]==0,table
    assert c.execute('SELECT count(*) FROM grp_audit.audit_events').fetchone()[0]==0
print('Canonical master, administrator, employee and empty operational counts passed.')
