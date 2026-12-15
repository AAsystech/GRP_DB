"""Read-only persistence proof for one explicitly synthetic local grievance."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'GRP_AIENGINE'))
from dotenv import dotenv_values
from sqlalchemy import URL, create_engine, text
from grp_app.database import make_engine

app_engine = make_engine()
url = app_engine.url
if url.host not in {'127.0.0.1', 'localhost'} or url.port != 55435 or url.database != 'grp_dev':
    raise SystemExit('Refusing to inspect: configured database is not local 127.0.0.1:55435/grp_dev.')

parser = argparse.ArgumentParser()
parser.add_argument('--ticket-id', type=int, required=True)
ticket_id = parser.parse_args().ticket_id
if ticket_id < 1:
    raise SystemExit('Ticket ID must be positive.')

configuration = dotenv_values(Path(__file__).resolve().parents[1] / '.env')
admin_url = URL.create('postgresql+psycopg', username=configuration['POSTGRES_ADMIN_USER'],
    password=configuration['POSTGRES_ADMIN_PASSWORD'], host='127.0.0.1', port=55435, database='grp_dev')
admin = create_engine(admin_url)
with admin.connect() as connection:
    proof = connection.execute(text('''SELECT t.ticket_id,t.ticket_number,t.current_status,
      s.incident_area_id,r.state AS routing_state,o.state AS processing_state,p.state AS plan_state,
      a.assigned_to_user_id,a.assigned_dept_id,
      (SELECT count(*) FROM grp.ticket_assignments x WHERE x.ticket_id=t.ticket_id AND x.unassigned_at IS NULL) AS assignments,
      (SELECT count(*) FROM grp.ticket_status_history h WHERE h.ticket_id=t.ticket_id) AS status_events,
      (SELECT count(*) FROM grp.ticket_comments c WHERE c.ticket_id=t.ticket_id AND c.visibility='PUBLIC') AS public_updates,
      (SELECT count(*) FROM grp.ticket_comments c WHERE c.ticket_id=t.ticket_id AND c.visibility='INTERNAL') AS internal_updates,
      (SELECT count(*) FROM grp.grievance_ai_assessments x WHERE x.ticket_id=t.ticket_id AND x.workflow='CASE_PROCESSING') AS ai_recommendations,
      EXISTS(SELECT 1 FROM grp.staff_profiles sp JOIN grp.users u USING(user_id)
        WHERE sp.user_id=a.assigned_to_user_id AND sp.employment_status='ACTIVE'
          AND sp.employee_number LIKE 'SYNTH-GRP011-%') AS synthetic_officer
      FROM grp.tickets t JOIN grp.grievance_submissions s USING(ticket_id)
      JOIN grp.grievance_routing_state r USING(ticket_id)
      JOIN grp.grievance_workflow_outbox o USING(ticket_id)
      JOIN grp.ticket_action_plans p USING(ticket_id)
      JOIN grp.ticket_assignments a ON a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL
      WHERE t.ticket_id=:ticket_id AND t.title LIKE 'SYNTHETIC GRP-011 water service %'
      ORDER BY a.assigned_at DESC LIMIT 1'''), {'ticket_id':ticket_id}).mappings().one()
    jurisdiction = connection.execute(text('''SELECT count(*) FROM grp.department_jurisdictions dj
      WHERE dj.department_id=:department AND dj.area_id=:area AND dj.ends_at IS NULL'''), {
        'department':proof['assigned_dept_id'], 'area':proof['incident_area_id']}).scalar_one()
    migration_count = connection.execute(text('SELECT count(*) FROM liquibase.databasechangelog')).scalar_one()
admin.dispose()
app_engine.dispose()

assert migration_count == 25
assert proof['current_status'] == 'IN_PROGRESS' and proof['routing_state'] == 'ASSIGNED'
assert proof['processing_state'] == 'COMPLETE' and proof['plan_state'] == 'APPROVED'
assert proof['assignments'] == 1 and proof['status_events'] >= 2 and proof['synthetic_officer']
assert jurisdiction == 1 and proof['ai_recommendations'] == 1
assert proof['public_updates'] >= 2 and proof['internal_updates'] >= 2

print(json.dumps({'database':'local grp_dev','changesets':int(migration_count),
    'synthetic_ticket_id':int(proof['ticket_id']),'synthetic_reference':proof['ticket_number'],
    'status':proof['current_status'],'routing':proof['routing_state'],
    'processing':proof['processing_state'],'action_plan':proof['plan_state'],
    'assignments':int(proof['assignments']),'status_events':int(proof['status_events']),
    'public_updates':int(proof['public_updates']),'internal_updates':int(proof['internal_updates']),
    'ai_recommendations':int(proof['ai_recommendations']),'synthetic_officer':True,
    'synthetic_department_jurisdiction':True}, sort_keys=True))
