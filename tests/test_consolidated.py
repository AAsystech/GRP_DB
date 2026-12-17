"""Synthetic database checks; all business records roll back."""
import os,uuid
import psycopg

def rejected(conn, sql, params=()):
    try:
        with conn.transaction(): conn.execute(sql,params)
    except psycopg.IntegrityError: return
    raise AssertionError('Expected integrity error')

with psycopg.connect(os.environ['GRP_MIGRATION_DSN']) as c:
    try:
        citizen=c.execute("INSERT INTO grp.users(user_type_id,phone,first_name) VALUES(1,'+91 90000 12345','Synthetic') RETURNING user_id").fetchone()[0]
        rejected(c,"INSERT INTO grp.users(user_type_id,phone) VALUES(1,'919000012345')")
        rejected(c,"INSERT INTO grp.users(user_type_id,role_id) VALUES(1,1)")
        official=c.execute("INSERT INTO grp.users(user_type_id,role_id,email,phone,first_name) VALUES(3,1,'synthetic@fixzup.test','+91 90000 12345','Synthetic') RETURNING user_id").fetchone()[0]
        assert official!=citizen
        rejected(c,"INSERT INTO grp.users(user_type_id,role_id,email) VALUES(3,1,' SYNTHETIC@fixzup.test ')")
        ch=uuid.uuid4(); session=uuid.uuid4()
        c.execute("INSERT INTO grp.auth_challenges(challenge_id,user_id,status,created_at,expires_at) VALUES(%s,NULL,'PENDING',now(),now()+interval '5 minutes')",(ch,))
        consume="UPDATE grp.auth_challenges SET status='CONSUMED',consumed_at=now() WHERE challenge_id=%s AND status='PENDING' AND consumed_at IS NULL AND expires_at>now()"
        assert c.execute(consume,(ch,)).rowcount==1
        assert c.execute(consume,(ch,)).rowcount==0
        c.execute("INSERT INTO grp.auth_sessions(session_id,user_id,token_digest) VALUES(%s,%s,%s)",(session,citizen,b'synthetic'))
        c.execute('UPDATE grp.auth_sessions SET revoked_at=now() WHERE session_id=%s',(session,))
        assert c.execute('SELECT revoked_at IS NOT NULL FROM grp.auth_sessions WHERE session_id=%s',(session,)).fetchone()[0]
        key=uuid.uuid4()
        t=c.execute("INSERT INTO grp.tickets(ticket_number,created_by_user_id,raw_text,idempotency_key) VALUES(%s,%s,'synthetic',%s) RETURNING ticket_id",('test-'+uuid.uuid4().hex,citizen,key)).fetchone()[0]
        rejected(c,"INSERT INTO grp.tickets(ticket_number,created_by_user_id,idempotency_key) VALUES(%s,%s,%s)",('test-'+uuid.uuid4().hex,citizen,key))
        rejected(c,"UPDATE grp.tickets SET latitude=91 WHERE ticket_id=%s",(t,))
        rejected(c,"UPDATE grp.tickets SET ai_confidence=1.1 WHERE ticket_id=%s",(t,))
        c.execute("UPDATE grp.tickets SET category='synthetic',org_unit_id=(SELECT min(org_unit_id) FROM grp.org_units) WHERE ticket_id=%s",(t,))
        employee,dept,role,org=c.execute('SELECT user_id,department_id,role_id,org_unit_id FROM grp.users WHERE user_type_id=2 AND is_active AND last_login_at IS NULL AND org_unit_id IS NOT NULL AND department_id IS NOT NULL AND role_id IS NOT NULL LIMIT 1').fetchone()
        assert c.execute('SELECT user_id FROM grp.users WHERE user_id=%s AND user_type_id=2 AND is_active AND department_id=%s AND role_id=%s AND org_unit_id=%s',(employee,dept,role,org)).fetchone()[0]==employee
        assignment=c.execute('INSERT INTO grp.ticket_assignments(ticket_id,assigned_to_user_id,department_id,role_id,org_unit_id,assigned_at) VALUES(%s,%s,%s,%s,%s,now()) RETURNING assignment_id',(t,employee,dept,role,org)).fetchone()[0]
        c.execute('UPDATE grp.users SET department_id=(SELECT min(department_id) FROM grp.departments WHERE department_id<>%s) WHERE user_id=%s',(dept,employee))
        assert c.execute('SELECT department_id,role_id,org_unit_id FROM grp.ticket_assignments WHERE assignment_id=%s',(assignment,)).fetchone()==(dept,role,org)
        rejected(c,'INSERT INTO grp.ticket_assignments(ticket_id,assigned_to_user_id,assigned_at) VALUES(%s,%s,now())',(t,employee))
        c.execute('UPDATE grp.ticket_assignments SET unassigned_at=now() WHERE assignment_id=%s',(assignment,))
        c.execute('INSERT INTO grp.ticket_assignments(ticket_id,assigned_to_user_id,assigned_at) VALUES(%s,%s,now())',(t,employee))
        a=c.execute("INSERT INTO grp.ticket_activity(ticket_id,activity_type) VALUES(%s,'COMMENT') RETURNING activity_id",(t,)).fetchone()[0]
        c.execute('INSERT INTO grp.ticket_attachments(ticket_id,activity_id,file_size) VALUES(%s,%s,1)',(t,a))
        rejected(c,'INSERT INTO grp.ticket_attachments(ticket_id,file_size) VALUES(%s,-1)',(t,))
        rejected(c,"INSERT INTO grp.ticket_resolution_plans(ticket_id,status) VALUES(%s,'DRAFT')",(t,))
        p=c.execute("INSERT INTO grp.ticket_resolution_plans(ticket_id,version,status) VALUES(%s,1,'APPROVED') RETURNING plan_id",(t,)).fetchone()[0]
        rejected(c,"INSERT INTO grp.ticket_resolution_plans(ticket_id,version,status) VALUES(%s,2,'EXECUTING')",(t,))
        rejected(c,"INSERT INTO grp.ticket_resolution_plans(ticket_id,version,status) VALUES(%s,1,'DRAFT')",(t,))
        c.execute("INSERT INTO grp.ticket_resolution_plans(ticket_id,version,status) VALUES(%s,2,'DRAFT')",(t,))
        c.execute("INSERT INTO grp.ticket_tasks(plan_id,title) VALUES(%s,'Synthetic')",(p,))
        run=uuid.uuid4();token=uuid.uuid4();execution=uuid.uuid4()
        c.execute("INSERT INTO grp.ai_runs(run_id,ticket_id,status,lease_owner,lease_token,lease_until) VALUES(%s,%s,'RUNNING','worker',%s,now()+interval '1 minute')",(run,t,token))
        c.execute("INSERT INTO grp.ai_agent_executions(execution_id,run_id) VALUES(%s,%s)",(execution,run))
        c.execute('INSERT INTO grp.ai_agent_executions(execution_id,run_id,parent_execution_id) VALUES(%s,%s,%s)',(uuid.uuid4(),run,execution))
        other_run=uuid.uuid4()
        c.execute("INSERT INTO grp.ai_runs(run_id,status) VALUES(%s,'PENDING')",(other_run,))
        rejected(c,'INSERT INTO grp.ai_agent_executions(execution_id,run_id,parent_execution_id) VALUES(%s,%s,%s)',(uuid.uuid4(),other_run,execution))
        stale=c.execute("UPDATE grp.ai_runs SET status='COMPLETED' WHERE run_id=%s AND lease_token=%s AND lease_until>now()",(run,uuid.uuid4())).rowcount
        assert stale==0
        c.execute("UPDATE grp.ai_runs SET status='RETRY',next_retry_at=now()+interval '1 minute',lease_owner=NULL,lease_token=NULL,lease_until=NULL WHERE run_id=%s",(run,))
        assert c.execute("SELECT next_retry_at>now() FROM grp.ai_runs WHERE run_id=%s",(run,)).fetchone()[0]
        c.execute("UPDATE grp.ai_runs SET status='RUNNING',lease_owner='old',lease_token=%s,lease_until=now()-interval '1 minute' WHERE run_id=%s",(token,run))
        replacement=uuid.uuid4()
        assert c.execute("UPDATE grp.ai_runs SET lease_owner='new',lease_token=%s,lease_until=now()+interval '1 minute' WHERE run_id=%s AND lease_until<now()",(replacement,run)).rowcount==1
        assert c.execute("UPDATE grp.ai_runs SET status='COMPLETED' WHERE run_id=%s AND lease_token=%s AND lease_until>now()",(run,token)).rowcount==0
        c.execute("INSERT INTO grp_audit.audit_events(actor_user_id,action) VALUES(%s,'SYNTHETIC')",(citizen,))
        print('Synthetic relational, identity, assignment, workflow and lease checks passed.')
    finally:c.rollback()

