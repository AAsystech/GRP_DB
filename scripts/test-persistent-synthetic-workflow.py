"""One-shot synthetic acceptance flow against the explicitly configured local grp_dev DB.

Run only after GRP-013 passes disposable fresh/populated upgrade tests and the
owner-authorized local migration. This intentionally leaves synthetic fixtures
in grp_dev and never calls MSG91 or OpenRouter.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
import uuid
from unittest.mock import PropertyMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'GRP_AIENGINE'))
from dotenv import dotenv_values
from fastapi.testclient import TestClient
from pydantic import SecretStr
from sqlalchemy import URL, create_engine, text
from starlette.datastructures import Address
from starlette.requests import Request

import grp_app.main as main
from grp_app.citizen_identity import CitizenIdentity
from grp_app.intake_ai import CaseProcessingRecommendation
from grp_app.providers import ProviderError


parser = argparse.ArgumentParser()
parser.add_argument('--confirm-local-grp-dev-synthetic-fixtures', action='store_true', required=True,
                    help='confirm leaving synthetic acceptance fixtures in local grp_dev')
parser.parse_args()

app_url = main.engine.url
if (app_url.host not in {'127.0.0.1', 'localhost'} or app_url.port != 55435
        or app_url.database != 'grp_dev'):
    raise SystemExit('Refusing to write: the configured database is not local 127.0.0.1:55435/grp_dev.')

db_root = Path(__file__).resolve().parents[1]
configuration = dotenv_values(db_root / '.env')
admin_url = URL.create('postgresql+psycopg', username=configuration['POSTGRES_ADMIN_USER'],
    password=configuration['POSTGRES_ADMIN_PASSWORD'], host='127.0.0.1', port=55435, database='grp_dev')
admin = create_engine(admin_url)
run_tag = uuid.uuid4().hex[:10]
correlation = uuid.uuid4()

with admin.connect() as connection:
    db_state = connection.execute(text('''SELECT
      (SELECT count(*) FROM grp.application_roles) AS roles,
      (SELECT count(*) FROM liquibase.databasechangelog) AS migrations,
      (SELECT count(*) FROM grp.user_application_role_grants g JOIN grp.application_roles r USING(role_id)
        WHERE r.role_code='ADMINISTRATOR' AND g.revoked_at IS NULL) AS administrators,
      (SELECT count(*) FROM grp.users) AS users,
      (SELECT count(*) FROM grp.tickets) AS tickets''')).mappings().one()
    if db_state['roles'] != 3 or db_state['migrations'] != 25:
        raise SystemExit('Refusing to write: required role catalog or GRP-014 migration is missing.')
    if db_state['administrators'] != 0:
        raise SystemExit('A first administrator already exists; synthetic bootstrap was not attempted.')
    areas = connection.execute(text('''SELECT country.country_id,state.area_id AS state_id,
        district.area_id AS district_id,sub.area_id AS subdistrict_id,local_body.area_id AS local_body_id,
        village.area_id AS village_id
      FROM grp.countries country
      JOIN grp.geo_areas village ON village.country_id=country.country_id AND village.area_kind='VILLAGE'
      JOIN grp.geo_areas local_body ON local_body.area_id=village.parent_area_id AND local_body.area_kind='LOCAL_BODY'
      JOIN grp.geo_areas sub ON sub.area_id=local_body.parent_area_id AND sub.area_kind='SUB_DISTRICT'
      JOIN grp.geo_areas district ON district.area_id=sub.parent_area_id AND district.area_kind='DISTRICT'
      JOIN grp.geo_areas state ON state.area_id=district.parent_area_id AND state.area_kind='STATE'
      WHERE country.country_code='IND' AND country.is_service_country IS TRUE
      ORDER BY village.area_id LIMIT 1''')).mappings().one()


class SyntheticProvider:
    def __init__(self):
        self.handles: dict[str, str] = {}

    def send(self, identifier: str) -> str:
        handle = f'synthetic-request:{uuid.uuid4()}'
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
identity = CitizenIdentity(main.engine, provider, bytes([11]) * 32, bytes([12]) * 32, bytes([13]) * 32)
main.identity_service = lambda: identity
main.settings.app_env = 'development'
main.settings.openrouter_enabled = True
main.settings.openrouter_api_key = SecretStr('synthetic-only')
main.settings.openrouter_allowed_providers = ''
main.settings.openrouter_planning_model = 'synthetic-provider-test'
main.settings.openrouter_grievance_content_approved = True
main.settings.openrouter_grievance_approval_reference = 'synthetic-only-local-test'

synthetic_staff_id: int | None = None


class SyntheticOpenRouter:
    def __init__(self, *_args, **_kwargs):
        pass

    def structured_chat(self, _model, messages, output_type, providers):
        assert providers == []
        if output_type is not CaseProcessingRecommendation or synthetic_staff_id is None:
            raise AssertionError('The persistent acceptance flow expected only the case-routing graph.')
        context = json.loads(messages[1]['content'])['database_context']
        if not any(candidate['user_id'] == synthetic_staff_id for candidate in context['eligible_staff_candidates']):
            raise AssertionError('Synthetic officer was not returned by the database eligibility query.')
        return CaseProcessingRecommendation(lead_department_id=2, officer_user_id=synthetic_staff_id,
            priority='MEDIUM', proposed_actions=[{'description':'Inspect the reported water service area.',
            'evidence_to_collect':['Service inspection note']}],
            citizen_message='Your report has been assigned for review.',
            officer_message='Review the synthetic water service report.', requires_human_review=False)


main.OpenRouterClient = SyntheticOpenRouter
country_id = int(areas['country_id'])
mobile_base = '+120255501'
citizen_mobile = mobile_base + str(int(run_tag[:2], 16) % 100).zfill(2)
staff_mobile = '+120255502' + str(int(run_tag[2:4], 16) % 100).zfill(2)
citizen_email = f'grp.acceptance.citizen.{run_tag}@example.invalid'
staff_email = f'grp.acceptance.officer.{run_tag}@example.invalid'

citizen_registration = {'first_name':'Synthetic', 'last_name':f'Acceptance {run_tag}', 'mobile':citizen_mobile,
    'email':citizen_email, 'country_id':country_id, 'state_area_id':areas['state_id'],
    'district_area_id':areas['district_id'], 'sub_district_area_id':areas['subdistrict_id'],
    'local_body_area_id':areas['local_body_id'], 'city_area_id':areas['village_id'],
    'address_line1':'Synthetic acceptance test address', 'address_line2':None,
    'postal_code':'500001', 'language':'en'}

with TestClient(main.app) as citizen_client:
    registration = citizen_client.post('/api/v1/identity/registration/challenges', json=citizen_registration)
    assert registration.status_code == 200
    registered = citizen_client.post('/api/v1/identity/registration/verify', json={
        'challenge_id':registration.json()['challenge_id'], 'profile':citizen_registration, 'otp':'123456'})
    assert registered.status_code == 200 and 'grp_session' not in citizen_client.cookies
    assert citizen_client.get('/api/v1/identity/me').status_code == 401
    login = citizen_client.post('/api/v1/identity/login/challenges', json={'contact':citizen_mobile})
    assert login.status_code == 200
    signed_in = citizen_client.post('/api/v1/identity/login/verify', json={
        'challenge_id':login.json()['challenge_id'], 'contact':citizen_mobile, 'otp':'123456'})
    assert signed_in.status_code == 200 and signed_in.json()['landing'] == 'citizen'
    citizen_user_id = identity.principal(citizen_client.cookies.get('grp_session'))['user_id']
    email_challenge = citizen_client.post('/api/v1/identity/email/challenges', json={})
    assert email_challenge.status_code == 200
    email_verified = citizen_client.post('/api/v1/identity/email/verify', json={
        'challenge_id':email_challenge.json()['challenge_id'], 'otp':'123456'})
    assert email_verified.status_code == 200
    with patch.object(Request, 'client', new_callable=PropertyMock, return_value=Address('127.0.0.1', 12345)):
        bootstrap = citizen_client.post('/api/v1/admin/bootstrap', headers={'Origin':'http://localhost:8081'})
    assert bootstrap.status_code == 200 and bootstrap.json()['landing'] == 'administrator'
    admin_user_id = identity.principal(citizen_client.cookies.get('grp_session'))['user_id']
    assert admin_user_id == citizen_user_id
    admin_session = citizen_client.cookies.get('grp_session')

    pending_staff = citizen_client.post('/api/v1/admin/staff', json={
        'first_name':'Synthetic', 'last_name':f'Officer {run_tag}', 'mobile':staff_mobile,
        'official_email':staff_email, 'employee_number':f'SYNTH-GRP011-{run_tag}',
        'designation_role_id':10, 'department_id':2, 'application_role':'OFFICER',
        'jurisdiction_area_ids':[areas['village_id']]})
    assert pending_staff.status_code == 200 and pending_staff.json()['status'] == 'pending_verification'
    synthetic_staff_id = int(pending_staff.json()['user_id'])
    for contact in (staff_mobile, staff_email):
        challenge = citizen_client.post('/api/v1/identity/staff-verification/challenges', json={'contact':contact})
        assert challenge.status_code == 200
        verified = citizen_client.post('/api/v1/identity/staff-verification/verify', json={
            'challenge_id':challenge.json()['challenge_id'], 'contact':contact, 'otp':'123456'})
        assert verified.status_code == 200
    staff_login_challenge = citizen_client.post('/api/v1/identity/login/challenges', json={'contact':staff_mobile})
    assert staff_login_challenge.status_code == 200
    staff_login = citizen_client.post('/api/v1/identity/login/verify', json={
        'challenge_id':staff_login_challenge.json()['challenge_id'], 'contact':staff_mobile, 'otp':'123456'})
    assert staff_login.status_code == 200 and staff_login.json()['landing'] == 'officer'
    staff_session = citizen_client.cookies.get('grp_session')
    staff_user_id = identity.principal(staff_session)['user_id']
    assert staff_user_id == synthetic_staff_id
    assert citizen_client.post('/api/v1/staff/availability', json={'status':'AVAILABLE'}).status_code == 200

    # Local-only test fixture: the selected existing reference IDs are connected
    # for this test so the production eligibility query can validate the officer.
    with admin.begin() as connection:
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true),set_config('grp.actor_user_id',:actor,true)"), {
            'id':str(correlation), 'actor':str(admin_user_id)})
        fixture = connection.execute(text('''INSERT INTO grp.department_jurisdictions(department_id,area_id)
          VALUES(2,:area) ON CONFLICT(department_id,area_id) WHERE ends_at IS NULL
          DO NOTHING RETURNING department_jurisdiction_id'''), {'area':areas['village_id']}).scalar_one_or_none()
        if fixture is None:
            fixture = connection.execute(text('''SELECT department_jurisdiction_id FROM grp.department_jurisdictions
              WHERE department_id=2 AND area_id=:area AND ends_at IS NULL'''), {'area':areas['village_id']}).scalar_one()

    citizen_profile = {**citizen_registration, 'first_name':'Synthetic', 'last_name':f'Citizen {run_tag}',
        'mobile':'+120255503' + str(int(run_tag[4:6], 16) % 100).zfill(2),
        'email':f'grp.acceptance.resident.{run_tag}@example.invalid'}
    with TestClient(main.app) as admin_client:
        admin_client.cookies.set('grp_session', admin_session)
        admin_citizen = admin_client.post('/api/v1/admin/citizens', json=citizen_profile)
        assert admin_citizen.status_code == 200 and admin_citizen.json()['status'] == 'pending_verification'

with TestClient(main.app) as resident_client:
    provisioned_mobile = citizen_profile['mobile']
    verify_challenge = resident_client.post('/api/v1/identity/provisioned-citizen/challenges', json={'contact':provisioned_mobile})
    assert verify_challenge.status_code == 200
    activated = resident_client.post('/api/v1/identity/provisioned-citizen/verify', json={
        'challenge_id':verify_challenge.json()['challenge_id'], 'contact':provisioned_mobile, 'otp':'123456'})
    assert activated.status_code == 200 and 'grp_session' not in resident_client.cookies
    resident_login_challenge = resident_client.post('/api/v1/identity/login/challenges', json={'contact':provisioned_mobile})
    assert resident_login_challenge.status_code == 200
    resident_login = resident_client.post('/api/v1/identity/login/verify', json={
        'challenge_id':resident_login_challenge.json()['challenge_id'], 'contact':provisioned_mobile, 'otp':'123456'})
    assert resident_login.status_code == 200 and resident_login.json()['landing'] == 'citizen'
    resident_id = identity.principal(resident_client.cookies.get('grp_session'))['user_id']
    grievance = resident_client.post('/api/v1/grievances', json={
        'idempotency_key':str(uuid.uuid4()), 'title':f'SYNTHETIC GRP-011 water service {run_tag}',
        'description':'Synthetic acceptance report: water service is unavailable near the test building.',
        'language':'en', 'incident_area_id':areas['village_id'], 'location_source':'CITIZEN_SELECTED',
        'input_mode':'TEXT', 'external_ai_consent':True, 'source_channel':'WEB'})
    assert grievance.status_code == 200
    ticket_id = int(grievance.json()['ticket_id'])
    ticket_number = grievance.json()['ticket_number']
    with TestClient(main.app) as officer_client:
        officer_client.cookies.set('grp_session', staff_session)
        dashboard = officer_client.get('/api/v1/staff/dashboard')
        assert dashboard.status_code == 200 and dashboard.json()['availability_status'] == 'AVAILABLE'
        assert any(row['ticket_id'] == ticket_id for row in dashboard.json()['work_queue'])
        case_path = f'/api/v1/staff/cases/{ticket_id}'
        case = officer_client.get(case_path)
        assert case.status_code == 200
        details = case.json()
        assert details['current_status'] == 'ASSIGNED' and details['department_name'] == 'Rural Water Supply'
        assert details['action_plan']['state'] == 'PENDING_OFFICER_REVIEW'
        plan_id = int(details['action_plan']['plan_id'])
        review = officer_client.post(f'{case_path}/action-plans/{plan_id}/review', json={'decision':'APPROVE'})
        assert review.status_code == 200 and review.json()['state'] == 'APPROVED'
        started = officer_client.post(case_path + '/start-work', json={})
        assert started.status_code == 200 and started.json()['current_status'] == 'IN_PROGRESS'
        assert officer_client.post(case_path + '/comments', json={'comment_text':'Synthetic public progress update.',
            'visibility':'PUBLIC'}).status_code == 200
        assert officer_client.post(case_path + '/comments', json={'comment_text':'Synthetic internal coordination note.',
            'visibility':'INTERNAL'}).status_code == 200
        assert resident_client.get(case_path).status_code == 403
        messages = resident_client.get('/api/v1/identity/messages')
        assert messages.status_code == 200
        assert any(row['comment_text'] == 'Synthetic public progress update.' for row in messages.json())
        assert all(row['comment_text'] != 'Synthetic internal coordination note.' for row in messages.json())
        citizen_cases = resident_client.get('/api/v1/grievances?language=en')
        visible_case = next(row for row in citizen_cases.json() if row['ticket_id'] == ticket_id)
        assert visible_case['current_status'] == 'IN_PROGRESS'
        assert visible_case['ticket_number'] == ticket_number

    resident_client.post('/api/v1/identity/logout', json={})
    login_again = resident_client.post('/api/v1/identity/login/challenges', json={'contact':provisioned_mobile})
    assert login_again.status_code == 200
    assert resident_client.post('/api/v1/identity/login/verify', json={
        'challenge_id':login_again.json()['challenge_id'], 'contact':provisioned_mobile, 'otp':'123456'}).status_code == 200
    refreshed_cases = resident_client.get('/api/v1/grievances?language=en')
    assert any(row['ticket_id'] == ticket_id and row['current_status'] == 'IN_PROGRESS'
               for row in refreshed_cases.json())

with admin.connect() as connection:
    proof = connection.execute(text('''SELECT t.ticket_id,t.ticket_number,t.current_status,s.incident_area_id,
      r.state AS routing_state,o.state AS processing_state,p.state AS plan_state,
      (SELECT count(*) FROM grp.ticket_assignments a WHERE a.ticket_id=t.ticket_id AND a.unassigned_at IS NULL) AS assignments,
      (SELECT count(*) FROM grp.ticket_status_history h WHERE h.ticket_id=t.ticket_id) AS status_events,
      (SELECT count(*) FROM grp.ticket_comments c WHERE c.ticket_id=t.ticket_id AND c.visibility='PUBLIC') AS public_updates,
      (SELECT count(*) FROM grp.ticket_comments c WHERE c.ticket_id=t.ticket_id AND c.visibility='INTERNAL') AS internal_updates,
      (SELECT count(*) FROM grp.grievance_ai_assessments a WHERE a.ticket_id=t.ticket_id AND a.workflow='CASE_PROCESSING') AS ai_recommendations
      FROM grp.tickets t JOIN grp.grievance_submissions s USING(ticket_id)
      JOIN grp.grievance_routing_state r USING(ticket_id)
      JOIN grp.grievance_workflow_outbox o USING(ticket_id)
      JOIN grp.ticket_action_plans p USING(ticket_id)
      WHERE t.ticket_number=:number'''), {'number':ticket_number}).mappings().one()
    assert proof['current_status'] == 'IN_PROGRESS' and proof['routing_state'] == 'ASSIGNED'
    assert proof['processing_state'] == 'COMPLETE' and proof['plan_state'] == 'APPROVED'
    assert proof['assignments'] == 1 and proof['status_events'] >= 2
    assert proof['public_updates'] >= 2 and proof['internal_updates'] >= 2 and proof['ai_recommendations'] == 1
    audit_count = connection.execute(text('''SELECT count(*) FROM grp_audit.events
      WHERE correlation_id=:correlation'''), {'correlation':correlation}).scalar_one()
    assert audit_count >= 1

admin.dispose()
main.engine.dispose()
print(json.dumps({'database':'local grp_dev','migrations':int(db_state['migrations']),
    'synthetic_ticket_id':int(proof['ticket_id']),'synthetic_reference':proof['ticket_number'],
    'synthetic_citizen_id':int(resident_id),'synthetic_officer_id':int(staff_user_id),
    'synthetic_department_id':2,'synthetic_department_jurisdiction_id':int(fixture),
    'status':proof['current_status'],'routing':proof['routing_state'],'action_plan':proof['plan_state'],
    'assignments':int(proof['assignments']),'public_updates':int(proof['public_updates']),
    'internal_updates':int(proof['internal_updates']),'live_provider_requests':0}, sort_keys=True))
