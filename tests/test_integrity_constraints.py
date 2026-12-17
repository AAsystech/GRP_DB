"""Exercise essential rejection constraints using rollback-controlled records."""
import os, uuid
import psycopg

def reject(c, sql, params=()):
    try:
        with c.transaction():c.execute(sql,params)
    except psycopg.IntegrityError:return
    raise AssertionError('Expected relational rejection')

with psycopg.connect(os.environ['GRP_MIGRATION_DSN']) as c:
    try:
        reject(c,'INSERT INTO grp.users(user_type_id) VALUES(2)')
        reject(c,"INSERT INTO grp.org_units(org_type,parent_org_unit_id) VALUES('LOCAL_BODY',-999999)")
        reject(c,'INSERT INTO grp.org_units(latitude) VALUES(90.1)')
        reject(c,'INSERT INTO grp.org_units(longitude) VALUES(180.1)')
        citizen=c.execute("INSERT INTO grp.users(user_type_id,phone) VALUES(1,'+919999999999') RETURNING user_id").fetchone()[0]
        reject(c,"INSERT INTO grp.auth_challenges(challenge_id,attempt_count) VALUES(%s,-1)",(uuid.uuid4(),))
        reject(c,"INSERT INTO grp.auth_challenges(challenge_id,created_at,expires_at) VALUES(%s,now(),now()-interval '1 second')",(uuid.uuid4(),))
        reject(c,"INSERT INTO grp.auth_challenges(challenge_id,created_at,consumed_at) VALUES(%s,now(),now()-interval '1 second')",(uuid.uuid4(),))
        reject(c,"INSERT INTO grp.auth_sessions(session_id,user_id,created_at,expires_at) VALUES(%s,%s,now(),now()-interval '1 second')",(uuid.uuid4(),citizen))
        reject(c,"INSERT INTO grp.auth_sessions(session_id,user_id,created_at,revoked_at) VALUES(%s,%s,now(),now()-interval '1 second')",(uuid.uuid4(),citizen))
        first=c.execute("INSERT INTO grp.tickets(ticket_number,created_by_user_id) VALUES(%s,%s) RETURNING ticket_id",('T'+uuid.uuid4().hex,citizen)).fetchone()[0]
        second=c.execute("INSERT INTO grp.tickets(ticket_number,created_by_user_id) VALUES(%s,%s) RETURNING ticket_id",('T'+uuid.uuid4().hex,citizen)).fetchone()[0]
        reject(c,'UPDATE grp.tickets SET latitude=-90.1 WHERE ticket_id=%s',(first,))
        reject(c,'UPDATE grp.tickets SET longitude=-180.1 WHERE ticket_id=%s',(first,))
        reject(c,'UPDATE grp.tickets SET ai_confidence=-0.1 WHERE ticket_id=%s',(first,))
        reject(c,'UPDATE grp.tickets SET reopened_count=-1 WHERE ticket_id=%s',(first,))
        activity=c.execute("INSERT INTO grp.ticket_activity(ticket_id) VALUES(%s) RETURNING activity_id",(first,)).fetchone()[0]
        reject(c,'INSERT INTO grp.ticket_attachments(ticket_id,activity_id) VALUES(%s,%s)',(second,activity))
        reject(c,"INSERT INTO grp.ticket_assignments(ticket_id,assigned_to_user_id,assigned_at,unassigned_at) VALUES(%s,%s,now(),now()-interval '1 second')",(first,citizen))
        reject(c,'INSERT INTO grp.ticket_resolution_plans(ticket_id,version,estimated_cost) VALUES(%s,1,-1)',(first,))
        plan=c.execute('INSERT INTO grp.ticket_resolution_plans(ticket_id,version) VALUES(%s,1) RETURNING plan_id',(first,)).fetchone()[0]
        reject(c,'INSERT INTO grp.ticket_tasks(plan_id,actual_cost) VALUES(%s,-1)',(plan,))
        reject(c,'INSERT INTO grp.ticket_tasks(plan_id,estimated_cost) VALUES(%s,-1)',(plan,))
        run=uuid.uuid4()
        reject(c,"INSERT INTO grp.ai_runs(run_id,attempt_count) VALUES(%s,-1)",(run,))
        reject(c,"INSERT INTO grp.ai_runs(run_id,lease_owner) VALUES(%s,'worker')",(run,))
        reject(c,"INSERT INTO grp.ai_runs(run_id,status) VALUES(%s,'INVALID')",(run,))
        c.execute("INSERT INTO grp.ai_runs(run_id,status) VALUES(%s,'PENDING')",(run,))
        reject(c,'INSERT INTO grp.ai_agent_executions(execution_id,run_id,confidence) VALUES(%s,%s,1.1)',(uuid.uuid4(),run))
        reject(c,'INSERT INTO grp.ai_agent_executions(execution_id,run_id,input_tokens) VALUES(%s,%s,-1)',(uuid.uuid4(),run))
        reject(c,'INSERT INTO grp.ai_agent_executions(execution_id,run_id,output_tokens) VALUES(%s,%s,-1)',(uuid.uuid4(),run))
        reject(c,'INSERT INTO grp.ai_agent_executions(execution_id,run_id,estimated_cost) VALUES(%s,%s,-1)',(uuid.uuid4(),run))
        print('Essential integrity rejection checks passed.')
    finally:c.rollback()
