"""Check that competing workers skip a claimed synthetic AI run."""
import os
import uuid
import psycopg

dsn=os.environ['GRP_MIGRATION_DSN']
run=uuid.uuid4()
try:
    with psycopg.connect(dsn) as setup:
        setup.execute("INSERT INTO grp.ai_runs(run_id,status,workflow_name) VALUES(%s,'PENDING','synthetic-test')",(run,))
    with psycopg.connect(dsn) as first, psycopg.connect(dsn) as second:
        sql="SELECT run_id FROM grp.ai_runs WHERE run_id=%s AND status='PENDING' FOR UPDATE SKIP LOCKED"
        assert first.execute(sql,(run,)).fetchone()[0]==run
        token=uuid.uuid4()
        assert first.execute("UPDATE grp.ai_runs SET status='RUNNING',lease_owner='synthetic-worker',lease_token=%s,lease_until=now()+interval '1 minute' WHERE run_id=%s",(token,run)).rowcount==1
        assert second.execute(sql,(run,)).fetchone() is None
        first.rollback()
        assert second.execute(sql,(run,)).fetchone()[0]==run
        second.rollback()
    print('Concurrent worker claim isolation passed.')
finally:
    with psycopg.connect(dsn) as cleanup:
        cleanup.execute("DELETE FROM grp.ai_runs WHERE run_id=%s AND workflow_name='synthetic-test'",(run,))
