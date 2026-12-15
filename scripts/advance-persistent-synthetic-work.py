"""Start one approved synthetic local case through the authenticated staff API."""
from __future__ import annotations

import argparse
from pathlib import Path
import sys
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'GRP_AIENGINE'))
from dotenv import dotenv_values
from fastapi.testclient import TestClient
from sqlalchemy import URL, create_engine, text
from grp_app.citizen_identity import CitizenIdentity
from grp_app.providers import ProviderError
import grp_app.main as main

parser = argparse.ArgumentParser()
parser.add_argument('--ticket-id', type=int, required=True)
ticket_id = parser.parse_args().ticket_id
if ticket_id < 1 or main.engine.url.host not in {'127.0.0.1','localhost'} or main.engine.url.port != 55435 or main.engine.url.database != 'grp_dev':
    raise SystemExit('Refusing: expected a positive ticket ID on local 127.0.0.1:55435/grp_dev.')

config = dotenv_values(Path(__file__).resolve().parents[1] / '.env')
admin = create_engine(URL.create('postgresql+psycopg', username=config['POSTGRES_ADMIN_USER'],
    password=config['POSTGRES_ADMIN_PASSWORD'], host='127.0.0.1', port=55435, database='grp_dev'))
with admin.connect() as connection:
    fixture = connection.execute(text('''SELECT c.normalized_value, a.assigned_to_user_id
      FROM grp.tickets t JOIN grp.ticket_assignments a ON a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL
      JOIN grp.staff_profiles sp ON sp.user_id=a.assigned_to_user_id
      JOIN grp.user_contacts c ON c.user_id=sp.user_id AND c.channel='SMS'
        AND c.verified_at IS NOT NULL AND c.retired_at IS NULL
      JOIN grp.ticket_action_plans p ON p.ticket_id=t.ticket_id AND p.state='APPROVED'
      WHERE t.ticket_id=:ticket_id AND t.title LIKE 'SYNTHETIC GRP-011 water service %'
        AND t.current_status='ASSIGNED' AND sp.employee_number LIKE 'SYNTH-GRP011-%'
        AND sp.employment_status='ACTIVE' LIMIT 1'''), {'ticket_id':ticket_id}).mappings().one_or_none()
if fixture is None:
    raise SystemExit('Refusing: case is not a synthetic assigned grievance with an approved plan.')

class SyntheticProvider:
    def __init__(self):
        self.handles: dict[str,str] = {}
    def send(self, identifier: str) -> str:
        handle = 'synthetic-request:' + str(uuid.uuid4())
        self.handles[handle] = identifier
        return handle
    def verify(self, request_id: str, otp: str) -> str:
        identifier = self.handles.get(request_id)
        if identifier is None or otp != '123456':
            raise ProviderError('Synthetic verification failed')
        normalized = identifier[1:] if identifier.startswith('+') else identifier
        return 'synthetic-access:' + normalized
    def verify_access_token(self, token: str, expected_identifier: str) -> None:
        normalized = expected_identifier[1:] if expected_identifier.startswith('+') else expected_identifier
        if token != 'synthetic-access:' + normalized:
            raise ProviderError('Synthetic identifier mismatch')

provider = SyntheticProvider()
identity = CitizenIdentity(main.engine, provider, bytes([21])*32,
    bytes([22])*32, bytes([23])*32)
main.identity_service = lambda: identity

with TestClient(main.app) as officer:
    challenge = officer.post('/api/v1/identity/login/challenges', json={'contact':fixture['normalized_value']})
    assert challenge.status_code == 200
    signed_in = officer.post('/api/v1/identity/login/verify', json={
        'challenge_id':challenge.json()['challenge_id'], 'contact':fixture['normalized_value'], 'otp':'123456'})
    assert signed_in.status_code == 200 and signed_in.json()['landing'] == 'officer'
    result = officer.post(f'/api/v1/staff/cases/{ticket_id}/start-work', json={})
    assert result.status_code == 200 and result.json()['current_status'] == 'IN_PROGRESS'
    detail = officer.get(f'/api/v1/staff/cases/{ticket_id}')
    assert detail.status_code == 200 and detail.json()['current_status'] == 'IN_PROGRESS'
    officer.post('/api/v1/identity/logout', json={})

with admin.connect() as connection:
    status = connection.execute(text('SELECT current_status FROM grp.tickets WHERE ticket_id=:id'),
                                {'id':ticket_id}).scalar_one()
admin.dispose()
main.engine.dispose()
assert status == 'IN_PROGRESS'
print(f'Committed synthetic ticket {ticket_id} status IN_PROGRESS through the authenticated officer API; no provider network calls.')
