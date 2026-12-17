"""Exercise runtime privileges using a connection authenticated as grp_app."""
import os
import psycopg

def denied(conn, sql):
    try:
        with conn.transaction():conn.execute(sql)
    except psycopg.errors.InsufficientPrivilege:return
    raise AssertionError('Runtime unexpectedly allowed: '+sql)
with psycopg.connect(os.environ['GRP_RUNTIME_DSN']) as conn:
    try:
        conn.execute("INSERT INTO grp_audit.audit_events(action) VALUES('SYNTHETIC_SECURITY_TEST')")
        denied(conn,"UPDATE grp_audit.audit_events SET action='changed' WHERE action='SYNTHETIC_SECURITY_TEST'")
        denied(conn,"DELETE FROM grp_audit.audit_events WHERE action='SYNTHETIC_SECURITY_TEST'")
        denied(conn,'ALTER TABLE grp.users ADD COLUMN synthetic_probe integer')
        denied(conn,'DROP TABLE grp.users')
        denied(conn,'CREATE TABLE grp.synthetic_probe(id integer)')
        denied(conn,'CREATE TABLE langgraph.synthetic_probe(id integer)')
        denied(conn,'SELECT * FROM langgraph.checkpoint_migrations')
        print('Runtime append-only audit and schema restrictions passed.')
    finally:conn.rollback()
