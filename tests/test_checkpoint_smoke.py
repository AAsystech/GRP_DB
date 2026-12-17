"""Write a synthetic checkpoint, reconnect to recover it, then remove it."""
import os, uuid
os.environ['LANGGRAPH_STRICT_MSGPACK'] = 'true'
import psycopg
from psycopg.rows import dict_row
from langgraph.checkpoint.postgres import PostgresSaver

dsn=os.environ['GRP_MIGRATION_DSN']
thread='grp-db-smoke-'+str(uuid.uuid4())
config={'configurable':{'thread_id':thread,'checkpoint_ns':''}}
checkpoint={'v':4,'ts':'2026-01-01T00:00:00+00:00','id':str(uuid.uuid4()),'channel_values':{'example':'synthetic'},'channel_versions':{'example':1},'versions_seen':{}}
try:
    with psycopg.connect(dsn,autocommit=True,row_factory=dict_row,options='-c search_path=langgraph') as conn:
        PostgresSaver(conn).put(config,checkpoint,{}, {'example':1})
    with psycopg.connect(dsn,autocommit=True,row_factory=dict_row,options='-c search_path=langgraph') as conn:
        found=PostgresSaver(conn).get(config)
        assert found and found['channel_values']['example']=='synthetic'
        print('Checkpoint write, reconnect and recovery passed.')
finally:
    with psycopg.connect(dsn,autocommit=True,options='-c search_path=langgraph') as conn:
        for table in ('checkpoint_writes','checkpoint_blobs','checkpoints'):
            conn.execute('DELETE FROM langgraph.'+table+' WHERE thread_id = %s',(thread,))
