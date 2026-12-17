"""Verify repeat initialization preserves synthetic operational data in a disposable project."""
import os, subprocess, uuid
import psycopg
project=os.environ.get('GRP_TEST_PROJECT','')
if not project.startswith('grpverify') or len(project)!=21:
    raise SystemExit('GRP_TEST_PROJECT must name a disposable grpverify project.')
dsn=os.environ['GRP_MIGRATION_DSN']
name='TEST-'+uuid.uuid4().hex
citizen=None
with psycopg.connect(dsn) as c:
    assert c.execute('select current_database()').fetchone()[0]=='grp_dev_v2'
    employee,old=c.execute('SELECT user_id,is_active FROM grp.users WHERE user_type_id=2 ORDER BY user_id LIMIT 1').fetchone()
    citizen=c.execute("INSERT INTO grp.users(user_type_id,phone,is_active) VALUES(1,%s,true) RETURNING user_id",('+'+str(uuid.uuid4().int)[:15],)).fetchone()[0]
    ticket=c.execute("INSERT INTO grp.tickets(ticket_number,created_by_user_id,raw_text,current_status) VALUES(%s,%s,'synthetic retained content','OPEN') RETURNING ticket_id",(name,citizen)).fetchone()[0]
    assignment=c.execute('INSERT INTO grp.ticket_assignments(ticket_id,assigned_to_user_id,assigned_at) VALUES(%s,%s,now()) RETURNING assignment_id',(ticket,employee)).fetchone()[0]
    activity=c.execute("INSERT INTO grp.ticket_activity(ticket_id,description) VALUES(%s,'synthetic retained activity') RETURNING activity_id",(ticket,)).fetchone()[0]
    session=uuid.uuid4()
    c.execute('INSERT INTO grp.auth_sessions(session_id,user_id,token_digest) VALUES(%s,%s,%s)',(session,citizen,uuid.uuid4().bytes))
    c.execute('UPDATE grp.users SET is_active=false WHERE user_id=%s',(employee,))
try:
    with psycopg.connect(dsn) as c:
        queries=[('grp.users','user_id',employee),('grp.users','user_id',citizen),('grp.tickets','ticket_id',ticket),('grp.ticket_assignments','assignment_id',assignment),('grp.ticket_activity','activity_id',activity),('grp.auth_sessions','session_id',session)]
        before=[c.execute('SELECT row_to_json(t) FROM '+table+' t WHERE '+key+'=%s',(value,)).fetchone()[0] for table,key,value in queries]
    result=subprocess.run(['powershell','-NoProfile','-File','scripts/local-db.ps1','-Action','init','-Project',project],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    if result.returncode:raise RuntimeError('Repeat initialization failed; output suppressed to protect data.')
    with psycopg.connect(dsn) as c:
        after=[c.execute('SELECT row_to_json(t) FROM '+table+' t WHERE '+key+'=%s',(value,)).fetchone()[0] for table,key,value in queries]
        assert before==after and after[0]['is_active'] is False
    print('Repeat initialization preserved the inactive employee, citizen, ticket, assignment, activity and session.')
finally:
    with psycopg.connect(dsn) as c:
        c.execute('DELETE FROM grp.auth_sessions WHERE session_id=%s',(session,))
        c.execute('DELETE FROM grp.ticket_activity WHERE activity_id=%s',(activity,))
        c.execute('DELETE FROM grp.ticket_assignments WHERE assignment_id=%s',(assignment,))
        c.execute('DELETE FROM grp.tickets WHERE ticket_id=%s AND ticket_number=%s',(ticket,name))
        c.execute('DELETE FROM grp.users WHERE user_id=%s AND user_type_id=1',(citizen,))
        c.execute('UPDATE grp.users SET is_active=%s WHERE user_id=%s',(old,employee))
