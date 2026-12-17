"""Initialize native LangGraph checkpoint tables using migration credentials."""
import os
os.environ['LANGGRAPH_STRICT_MSGPACK'] = 'true'
import psycopg
from psycopg.rows import dict_row
from langgraph.checkpoint.postgres import PostgresSaver

dsn = os.environ.get('GRP_MIGRATION_DSN')
if not dsn:
    raise SystemExit('Set GRP_MIGRATION_DSN to the migration connection string.')
with psycopg.connect(dsn, autocommit=True, row_factory=dict_row, options='-c search_path=langgraph') as conn:
    PostgresSaver(conn).setup()
    # Checkpointer setup belongs to the migration role; runtime does not manage its ledger.
    conn.execute('REVOKE ALL PRIVILEGES ON TABLE langgraph.checkpoint_migrations FROM grp_app')
print('LangGraph checkpoint setup complete.')
