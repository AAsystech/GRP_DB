"""Synthetic OTP provider, real FastAPI and disposable PostgreSQL integration."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import base64
import json
import os
import sys
import time
import uuid
from unittest.mock import PropertyMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'GRP_AIENGINE'))
from fastapi.testclient import TestClient
from starlette.datastructures import Address
from starlette.requests import Request
from sqlalchemy import URL, create_engine, text
from pydantic import SecretStr
import grp_app.main as main
from grp_app.citizen_identity import CitizenIdentity, IdentityFailure
from grp_app.providers import ProviderError
from grp_app.intake_ai import CaseProcessingRecommendation
from grp_app.agents.contracts import SupervisorPlan
from grp_app.identity_contracts import session_digest

synthetic_staff_id = None


def build_test_admin_engine():
    admin_url = os.environ.get('GRP_TEST_ADMIN_DATABASE_URL')
    if admin_url is None:
        from dotenv import dotenv_values
        config = dotenv_values(Path(__file__).resolve().parents[1] / '.env')
        admin_url = URL.create('postgresql+psycopg', username=config['POSTGRES_ADMIN_USER'],
                               password=config['POSTGRES_ADMIN_PASSWORD'], host='127.0.0.1',
                               port=main.engine.url.port, database=main.engine.url.database)
    test_admin = create_engine(admin_url)
    assert test_admin.url.database.startswith(('grp_fresh_test_', 'grp_seed_test_'))
    return test_admin


admin = build_test_admin_engine()


class SyntheticProvider:
    def __init__(self):
        self.sent = []

    def send(self, identifier):
        self.sent.append(identifier)
        return 'synthetic:' + identifier

    def verify(self, request_id, otp):
        if not request_id.startswith('synthetic:') or otp != '123456':
            raise ProviderError('Synthetic verification failed')
        return request_id

    def verify_access_token(self, token, expected_identifier):
        expected = expected_identifier[1:] if expected_identifier.startswith('+') else expected_identifier
        if token != 'synthetic:' + expected:
            raise ProviderError('Synthetic identifier mismatch')


with main.engine.connect() as connection:
    assert connection.engine.url.database.startswith(('grp_fresh_test_', 'grp_seed_test_'))
    areas = connection.execute(text('''SELECT state.area_id AS state_id,district.area_id AS district_id,
        subdistrict.area_id AS sub_id,localbody.area_id AS local_id,village.area_id AS village_id
        FROM grp.geo_areas village JOIN grp.geo_areas localbody ON localbody.area_id=village.parent_area_id
        JOIN grp.geo_areas subdistrict ON subdistrict.area_id=localbody.parent_area_id
        JOIN grp.geo_areas district ON district.area_id=subdistrict.parent_area_id
        JOIN grp.geo_areas state ON state.area_id=district.parent_area_id
        WHERE village.area_kind='VILLAGE' AND localbody.area_kind='LOCAL_BODY'
          AND subdistrict.area_kind='SUB_DISTRICT' AND district.area_kind='DISTRICT'
          AND state.area_kind='STATE' LIMIT 1''')).mappings().one()

provider = SyntheticProvider()
service = CitizenIdentity(main.engine, provider, bytes([1])*32, bytes([2])*32, bytes([3])*32)
main.identity_service = lambda: service
run_suffix = uuid.uuid4().hex[:12]
profile = {'first_name':'FlowTest', 'last_name':'Synthetic',
           'mobile':'+1202'+f'{uuid.uuid4().int % 10_000_000:07d}',
           'email':f'flow-{run_suffix}@example.invalid',
           'country_id':1, 'state_area_id':areas['state_id'], 'district_area_id':areas['district_id'],
           'sub_district_area_id':areas['sub_id'], 'local_body_area_id':areas['local_id'],
           'city_area_id':areas['village_id'], 'address_line1':'Synthetic address', 'postal_code':'500001', 'language':'en'}
unprivileged_mobile = '+1202'+f'{uuid.uuid4().int % 10_000_000:07d}'
unprivileged_email = f'unprivileged-{run_suffix}@example.invalid'
with admin.begin() as connection:
    unprivileged_id = connection.execute(text("SELECT nextval('grp.users_user_id_seq')")).scalar_one()
    connection.execute(text("SELECT set_config('grp.correlation_id',:id,true),set_config('grp.actor_user_id',:actor,true)"),
                       {'id':str(uuid.uuid4()),'actor':str(unprivileged_id)})
    connection.execute(text('''INSERT INTO grp.users(user_id,first_name,last_name,is_active,account_state,preferred_language,user_type)
        OVERRIDING SYSTEM VALUE VALUES (:user,'Synthetic','Unprivileged',true,'ACTIVE','en','3')'''),
        {'user':unprivileged_id})
    connection.execute(text("INSERT INTO grp.user_contacts(user_id,channel,normalized_value,verified_at) VALUES (:user,'SMS',:mobile,now()),(:user,'EMAIL',:email,now())"),
                       {'user':unprivileged_id,'mobile':unprivileged_mobile,'email':unprivileged_email})
    connection.execute(text('''INSERT INTO grp.user_addresses
        (user_id,country_id,state_area_id,district_area_id,sub_district_area_id,local_body_area_id,city_area_id,address_line1,postal_code)
        VALUES (:user,1,:state,:district,:sub,:local,:city,'Synthetic unprivileged address','500001')'''),
        {'user':unprivileged_id,'state':areas['state_id'],'district':areas['district_id'],
         'sub':areas['sub_id'],'local':areas['local_id'],'city':areas['village_id']})

with TestClient(main.app) as client:
    unprivileged_challenge = client.post('/api/v1/identity/login/challenges',json={'contact':unprivileged_mobile})
    assert unprivileged_challenge.status_code == 200
    unprivileged_login = client.post('/api/v1/identity/login/verify',json={
        'challenge_id':unprivileged_challenge.json()['challenge_id'],'contact':unprivileged_mobile,'otp':'123456'})
    assert unprivileged_login.status_code == 400 and 'grp_session' not in client.cookies
    with admin.connect() as connection:
        unprivileged_access = connection.execute(text('''SELECT
          (SELECT count(*) FROM grp.user_application_role_grants WHERE user_id=:user AND revoked_at IS NULL),
          (SELECT count(*) FROM grp.auth_sessions WHERE user_id=:user AND revoked_at IS NULL)'''),
          {'user':unprivileged_id}).one()
        assert unprivileged_access == (0,0)
    invalid_staff = client.post('/api/v1/admin/staff',json={'mobile':'synthetic-mobile-marker','official_email':'private@example.invalid'})
    assert invalid_staff.status_code == 422
    assert 'synthetic-mobile-marker' not in invalid_staff.text and 'private@example.invalid' not in invalid_staff.text
    invalid = client.post('/api/v1/identity/login/verify', json={'challenge_id':'invalid', 'contact':profile['mobile'], 'otp':'sensitive-otp'})
    assert invalid.status_code == 422 and 'sensitive-otp' not in invalid.text and profile['mobile'] not in invalid.text
    started = client.post('/api/v1/identity/registration/challenges', json=profile)
    assert started.status_code == 200, started.status_code
    challenge = started.json()['challenge_id']
    registered = client.post('/api/v1/identity/registration/verify', json={'challenge_id':challenge,'profile':profile,'otp':'123456'})
    assert registered.status_code == 200, registered.status_code
    assert registered.json() == {'status':'registered','next_step':'sign_in'}
    assert 'grp_session' not in client.cookies
    assert client.get('/api/v1/identity/me').status_code == 401
    assert client.post('/api/v1/identity/registration/verify', json={'challenge_id':challenge,'profile':profile,'otp':'123456'}).status_code == 400
    started = client.post('/api/v1/identity/login/challenges', json={'contact':profile['mobile']})
    assert started.status_code == 200
    login_id = started.json()['challenge_id']
    verified = client.post('/api/v1/identity/login/verify', json={'challenge_id':login_id,'contact':profile['mobile'],'otp':'123456'})
    assert verified.status_code == 200, verified.status_code
    assert 'httponly' in verified.headers['set-cookie'].lower()
    result = client.get('/api/v1/identity/me')
    assert result.status_code == 200 and result.json()['first_name'] == 'FlowTest'
    flow_actor_id = result.json()['user_id']
    assert result.json()['email_verified'] is False
    access = client.get('/api/v1/identity/access')
    assert access.status_code == 200 and access.json() == {
        'roles':['CITIZEN'],
        'permissions':['CITIZEN_DASHBOARD','CITIZEN_GRIEVANCE_READ','CITIZEN_GRIEVANCE_SUBMIT',
                      'CITIZEN_PROFILE_READ','CITIZEN_PROFILE_UPDATE']}
    assert client.get('/api/v1/admin/staff/options').status_code == 403
    from grp_app.intake_ai import IntakeUnderstanding
    class SyntheticOpenRouter:
        def __init__(self, *args, **kwargs):
            pass
        def structured_chat(self, model, messages, output_type, providers):
            assert providers == []
            if output_type is SupervisorPlan:
                workflow = json.loads(messages[1]['content'])
                return SupervisorPlan(delegations=workflow['required_specialists'],
                    completion_reason='ALL_REQUIRED_WORK')
            if output_type is CaseProcessingRecommendation:
                body = json.loads(messages[1]['content'])
                context = body['database_context']
                assert context['active_department_candidates']
                assert any(item['user_id'] == synthetic_staff_id for item in context['eligible_staff_candidates'])
                return CaseProcessingRecommendation(lead_department_id=2, officer_user_id=synthetic_staff_id,
                    priority='MEDIUM', proposed_actions=[{'description':'Inspect the reported water service area.',
                    'evidence_to_collect':['Service inspection note']}],
                    citizen_message='Your report has been assigned for review.',
                    officer_message='Review the synthetic water service report.', requires_human_review=False)
            if output_type.__name__ == 'IntakeUnderstanding':
                body = json.loads(messages[1]['content'])
                if body.get('reference_context', {}).get('language_hint') == 'te':
                    return output_type(language='te', subject='\u0c28\u0c40\u0c1f\u0c3f \u0c38\u0c30\u0c2b\u0c30\u0c3e \u0c38\u0c2e\u0c38\u0c4d\u0c2f',
                        summary='\u0c28\u0c40\u0c1f\u0c3f \u0c38\u0c30\u0c2b\u0c30\u0c3e \u0c05\u0c02\u0c24\u0c30\u0c3e\u0c2f\u0c3e\u0c28\u0c4d\u0c28\u0c3f \u0c2a\u0c4c\u0c30\u0c41\u0c21\u0c41 \u0c28\u0c3f\u0c35\u0c47\u0c26\u0c3f\u0c02\u0c1a\u0c3e\u0c30\u0c41.',
                        clarification_question=None, uncertainty=None)
                return output_type(language='en', subject='Water interruption',
                    summary='The citizen reports a water interruption.', clarification_question=None,
                    uncertainty=None, issue_category_id=None, location_query=None)
            if output_type.__name__ == 'Match':
                body = json.loads(messages[1]['content'])
                candidate = body['authoritative_candidates'][0]
                return output_type(selected_area_id=candidate.get('area_id', candidate.get('id')),
                                   confidence=0.95)
            if output_type.__name__ == '_ResolutionOutput':
                return output_type(proposed_actions=[{'description':'Inspect the reported water service area.',
                    'evidence_to_collect':['Service inspection note']}], uncertainty_codes=[])
            body = messages[1]['content'].casefold()
            assert 'synthetic water interruption' in body or 'నీటి సరఫరా నిలిచిపోయింది' in body
            if 'నీటి సరఫరా నిలిచిపోయింది' in body:
                return IntakeUnderstanding(language='te', subject='నీటి సరఫరా సమస్య',
                    summary='నీటి సరఫరా అంతరాయాన్ని పౌరుడు నివేదించారు.',
                    clarification_question='ఇది ఎప్పుడు ప్రారంభమైంది?', uncertainty=None)
            return IntakeUnderstanding(language='en', subject='Water interruption',
                summary='The citizen reports a water interruption.',
                clarification_question='When did it begin?', uncertainty=None)
        def transcribe(self, model, audio, audio_format, language, providers):
            assert audio == b'synthetic-audio-only' and audio_format == 'webm'
            assert language == 'te' and providers == []
            return 'మా ప్రాంతంలో నీటి సరఫరా నిలిచిపోయింది'
    main.OpenRouterClient = SyntheticOpenRouter
    main.settings.openrouter_enabled = True
    main.settings.openrouter_api_key = SecretStr('synthetic-key')
    main.settings.openrouter_allowed_providers = ''
    main.settings.openrouter_grievance_content_approved = True
    main.settings.openrouter_grievance_approval_reference = 'synthetic-test-only'
    ai = client.post('/api/v1/ai/intake/understanding', json={
        'text':'Synthetic water interruption near the test building.', 'language':'en',
        'external_ai_consent':True})
    assert ai.status_code == 200, ai.status_code
    assert ai.json()['subject'] == 'Water interruption'
    voice = client.post('/api/v1/ai/intake/voice', json={
        'audio_base64':base64.b64encode(b'synthetic-audio-only').decode('ascii'),
        'audio_format':'webm','language':'te','external_ai_consent':True})
    assert voice.status_code == 200, voice.status_code
    assert voice.json()['language'] == 'te'
    assert voice.json()['transcript'] == 'మా ప్రాంతంలో నీటి సరఫరా నిలిచిపోయింది'
    submission = {'idempotency_key':str(uuid.uuid4()), 'title':'Synthetic water interruption',
        'description':'Synthetic water interruption near the test building.', 'language':'en',
        'incident_area_id':areas['village_id'], 'source_channel':'WEB'}
    created = client.post('/api/v1/grievances', json=submission)
    assert created.status_code == 200, created.status_code
    assert created.json()['created'] is True and created.json()['status'] == 'OPEN'
    duplicate = client.post('/api/v1/grievances', json=submission)
    assert duplicate.status_code == 200 and duplicate.json()['created'] is False
    assert duplicate.json()['ticket_number'] == created.json()['ticket_number']
    conflict = client.post('/api/v1/grievances', json={**submission, 'title':'Different content'})
    assert conflict.status_code == 409
    cases = client.get('/api/v1/grievances?language=en')
    assert cases.status_code == 200 and len(cases.json()) == 1
    assert cases.json()[0]['description'] == submission['description']
    assert cases.json()[0]['incident_area_id'] == areas['village_id']
    assert isinstance(cases.json()[0]['area_label'], str) and cases.json()[0]['area_label']
    concurrent_key = str(uuid.uuid4())
    concurrent = {**submission, 'idempotency_key':concurrent_key, 'title':'Concurrent synthetic report'}
    cookies = dict(client.cookies)
    def submit_concurrently():
        with TestClient(main.app, cookies=cookies) as parallel_client:
            return parallel_client.post('/api/v1/grievances', json=concurrent)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda _: submit_concurrently(), range(2)))
    assert all(result.status_code == 200 for result in results), [result.status_code for result in results]
    assert sum(result.json()['created'] is True for result in results) == 1
    assert len({result.json()['ticket_number'] for result in results}) == 1
    other_id = service.begin('LOGIN', profile['mobile'], 'synthetic-second-device')
    other_session = service.login(other_id, profile['mobile'], '123456')
    started = client.post('/api/v1/identity/email/challenges', json={})
    assert started.status_code == 200
    email_id = started.json()['challenge_id']
    try:
        service.verify_email(other_session, uuid.UUID(email_id), '123456')
        raise AssertionError('Another session used a bound email challenge')
    except IdentityFailure as exc:
        assert exc.code == 'invalid'
    assert client.post('/api/v1/identity/email/verify', json={'challenge_id':email_id,'otp':'123456'}).status_code == 200
    assert client.get('/api/v1/identity/me').json()['email_verified'] is True
    assert client.post('/api/v1/identity/email/verify', json={'challenge_id':email_id,'otp':'123456'}).status_code == 400
    update = {'first_name':'Updated', 'last_name':'Synthetic', 'address_line1':'Updated address',
              'address_line2':None, 'postal_code':'500002', 'language':'te'}
    assert client.post('/api/v1/identity/me', json={**update, 'user_id': 999999}).status_code == 422
    assert client.post('/api/v1/identity/me', json=update, headers={'Origin':'https://untrusted.example'}).status_code == 403
    assert client.post('/api/v1/identity/me', json=update).status_code == 200
    result = client.get('/api/v1/identity/me')
    assert result.status_code == 200 and result.json()['first_name'] == 'Updated'
    assert result.json()['address_line1'] == 'Updated address' and result.json()['preferred_language'] == 'te'
    def bootstrap_request(peer, origin='http://localhost:8081'):
        with patch.object(Request, 'client', new_callable=PropertyMock, return_value=Address(peer, 12345)):
            return client.post('/api/v1/admin/bootstrap', headers={'Origin':origin})
    assert bootstrap_request('127.0.0.1', 'https://untrusted.example').status_code == 403
    bootstrap = bootstrap_request('127.0.0.1')
    assert bootstrap.status_code == 200 and bootstrap.json() == {'status':'administrator_ready','landing':'administrator'}
    assert 'no-store' in bootstrap.headers.get('cache-control','')
    bootstrap_user_id = service.principal(client.cookies.get('grp_session'))['user_id']
    with main.engine.connect() as connection:
        bootstrap_identity = connection.execute(text('''SELECT u.user_type,
          EXISTS(SELECT 1 FROM grp.staff_profiles s WHERE s.user_id=u.user_id)
          FROM grp.users u WHERE u.user_id=:user'''), {'user':bootstrap_user_id}).one()
        assert bootstrap_identity.user_type == '3' and bootstrap_identity[1] is False
    with TestClient(main.app) as administrator_login:
        admin_challenge = administrator_login.post('/api/v1/identity/login/challenges',
            json={'contact':profile['email']})
        assert admin_challenge.status_code == 200
        admin_login_result = administrator_login.post('/api/v1/identity/login/verify', json={
            'challenge_id':admin_challenge.json()['challenge_id'],'contact':profile['email'],'otp':'123456'})
        assert admin_login_result.status_code == 200
        assert admin_login_result.json()['landing'] == 'administrator'
        assert administrator_login.get('/api/v1/identity/access').json()['roles'] == ['ADMINISTRATOR']
        assert administrator_login.get('/api/v1/staff/dashboard').status_code == 200
    with main.engine.begin() as connection:
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true),set_config('grp.actor_user_id',:actor,true)"),
                           {'id':str(uuid.uuid4()),'actor':str(bootstrap_user_id)})
        assert connection.execute(text('SELECT grp_api.bootstrap_first_application_admin(:actor)'),
                                  {'actor':bootstrap_user_id}).scalar_one() is False
    admin_access = client.get('/api/v1/identity/access')
    assert admin_access.status_code == 200
    assert admin_access.json() == {'roles':['ADMINISTRATOR'],'permissions':['ADMIN_DASHBOARD','CITIZEN_PROVISION','STAFF_PROVISION']}
    assert client.get('/api/v1/grievances').status_code == 403
    assert client.get('/api/v1/identity/messages').status_code == 403
    assert client.get('/api/v1/geography/search', params={'query':'road'}).status_code == 403
    citizen_mobile = '+12025550202'
    citizen_profile = {**profile, 'first_name':'AdminCreated', 'last_name':'Citizen', 'mobile':citizen_mobile,
                       'email':'admin.created@example.invalid'}
    sends_before_citizen_provisioning = len(provider.sent)
    provisioned_citizen = client.post('/api/v1/admin/citizens', json=citizen_profile)
    assert provisioned_citizen.status_code == 200, provisioned_citizen.text
    assert provisioned_citizen.json()['status'] == 'pending_verification'
    assert len(provider.sent) == sends_before_citizen_provisioning
    citizen_challenge = client.post('/api/v1/identity/provisioned-citizen/challenges', json={'contact':citizen_mobile})
    assert citizen_challenge.status_code == 200
    citizen_verified = client.post('/api/v1/identity/provisioned-citizen/verify', json={
        'challenge_id':citizen_challenge.json()['challenge_id'],'contact':citizen_mobile,'otp':'123456'})
    assert citizen_verified.status_code == 200 and citizen_verified.json() == {'status':'verified','next_step':'sign_in'}
    with TestClient(main.app) as unauthenticated:
        assert unauthenticated.get('/api/v1/identity/me').status_code == 401
        citizen_login = unauthenticated.post('/api/v1/identity/login/challenges', json={'contact':citizen_mobile})
        assert citizen_login.status_code == 200
        citizen_login_result = unauthenticated.post('/api/v1/identity/login/verify', json={
            'challenge_id':citizen_login.json()['challenge_id'],'contact':citizen_mobile,'otp':'123456'})
        assert citizen_login_result.status_code == 200 and citizen_login_result.json()['landing'] == 'citizen'
        assert unauthenticated.cookies.get('grp_session')
        citizen_me = unauthenticated.get('/api/v1/identity/me')
        assert citizen_me.status_code == 200 and citizen_me.json()['first_name'] == 'AdminCreated'
        assert citizen_me.json()['address_line1'] == citizen_profile['address_line1']
        citizen_session_token = unauthenticated.cookies.get('grp_session')
    admin_home = client.get('/api/v1/staff/dashboard')
    assert admin_home.status_code == 200 and admin_home.json()['designation'] == 'Administrator'
    assert admin_home.json()['roles'] == ['ADMINISTRATOR']
    assert bootstrap_request('127.0.0.1').status_code == 403
    assert bootstrap_request('192.0.2.23').status_code == 404
    options = client.get('/api/v1/admin/staff/options')
    assert options.status_code == 200
    assert any(row['option_id']==2 and row['label']=='Rural Water Supply' for row in options.json()['departments'])
    assert any(row['option_id']==10 and row['label']=='SARPANCH' for row in options.json()['designations'])
    assert client.post('/api/v1/admin/staff', json={'application_role':'ADMINISTRATOR'}).status_code == 422
    staff_mobile = '+12025550199'
    staff_email = 'synthetic.staff@example.invalid'
    sends_before_provisioning = len(provider.sent)
    provisioned = client.post('/api/v1/admin/staff', json={
        'first_name':'Synthetic','last_name':'Officer','mobile':staff_mobile,'official_email':staff_email,
        'employee_number':'SYNTH-FLOW-1','designation_role_id':10,'department_id':2,
        'application_role':'OFFICER','jurisdiction_area_ids':[areas['village_id']]})
    assert provisioned.status_code == 200 and provisioned.json()['status'] == 'pending_verification'
    assert len(provider.sent) == sends_before_provisioning
    staff_id = provisioned.json()['user_id']
    synthetic_staff_id = staff_id
    sms_challenge = client.post('/api/v1/identity/staff-verification/challenges',json={'contact':staff_mobile})
    assert sms_challenge.status_code == 200
    sms_verified = client.post('/api/v1/identity/staff-verification/verify',json={
        'challenge_id':sms_challenge.json()['challenge_id'],'contact':staff_mobile,'otp':'123456'})
    assert sms_verified.status_code == 200 and sms_verified.json()['account_ready'] is False
    premature_login = client.post('/api/v1/identity/login/challenges',json={'contact':staff_mobile})
    assert premature_login.status_code == 200
    assert client.post('/api/v1/identity/login/verify',json={
        'challenge_id':premature_login.json()['challenge_id'],'contact':staff_mobile,'otp':'123456'}).status_code == 400
    email_challenge = client.post('/api/v1/identity/staff-verification/challenges',json={'contact':staff_email})
    assert email_challenge.status_code == 200
    email_verified = client.post('/api/v1/identity/staff-verification/verify',json={
        'challenge_id':email_challenge.json()['challenge_id'],'contact':staff_email,'otp':'123456'})
    assert email_verified.status_code == 200 and email_verified.json()['account_ready'] is True
    supervisor_mobile = '+12025550198'
    supervisor_email = 'synthetic.supervisor@example.invalid'
    supervisor_provision = client.post('/api/v1/admin/staff', json={
        'first_name':'Synthetic','last_name':'Supervisor','mobile':supervisor_mobile,
        'official_email':supervisor_email,'employee_number':'SYNTH-FLOW-2',
        'designation_role_id':10,'department_id':2,'application_role':'SUPERVISOR',
        'jurisdiction_area_ids':[areas['village_id']]})
    assert supervisor_provision.status_code == 200
    supervisor_id = supervisor_provision.json()['user_id']
    for contact in (supervisor_mobile, supervisor_email):
        verification = client.post('/api/v1/identity/staff-verification/challenges',json={'contact':contact})
        assert verification.status_code == 200
        verified_contact = client.post('/api/v1/identity/staff-verification/verify',json={
            'challenge_id':verification.json()['challenge_id'],'contact':contact,'otp':'123456'})
        assert verified_contact.status_code == 200
        if contact == supervisor_email:
            assert verified_contact.json()['account_ready'] is True
    with admin.connect() as connection:
        assert connection.execute(text('''SELECT u.account_state,s.employment_status,
          (SELECT count(*) FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.verified_at IS NOT NULL)
          FROM grp.users u JOIN grp.staff_profiles s USING(user_id) WHERE u.user_id=:user'''),
          {'user':supervisor_id}).one() == ('ACTIVE','ACTIVE',2)
    with main.engine.begin() as connection:
        connection.execute(text("SELECT set_config('grp.actor_user_id',:actor,true)"), {'actor':str(supervisor_id)})
        assert connection.execute(text('SELECT count(*) FROM grp_api.current_application_access()')).scalar_one() == 0
    with admin.begin() as connection:
        connection.execute(text("SELECT set_config('grp.correlation_id',:correlation,true),set_config('grp.actor_user_id',:actor,true)"), {
            'correlation':str(uuid.uuid4()), 'actor':str(bootstrap_user_id)})
        connection.execute(text('INSERT INTO grp.department_jurisdictions(department_id,area_id) VALUES (2,:area)'),
                           {'area':areas['village_id']})
    with TestClient(main.app) as supervisor_client:
        supervisor_login = supervisor_client.post('/api/v1/identity/login/challenges',json={'contact':supervisor_mobile})
        assert supervisor_login.status_code == 200
        supervisor_authenticated = supervisor_client.post('/api/v1/identity/login/verify',json={
            'challenge_id':supervisor_login.json()['challenge_id'],'contact':supervisor_mobile,'otp':'123456'})
        assert supervisor_authenticated.status_code == 200 and supervisor_authenticated.json()['landing'] == 'supervisor'
        assert supervisor_client.post('/api/v1/staff/availability',json={'status':'AVAILABLE'}).status_code == 200
    assert client.post('/api/v1/identity/login/verify', json={'challenge_id':login_id,'contact':profile['mobile'],'otp':'123456'}).status_code == 400
    assert client.post('/api/v1/identity/logout', json={}).status_code == 200
    assert client.get('/api/v1/identity/me').status_code == 401
    assert client.post('/api/v1/identity/me', json=update).status_code == 401
    started = client.post('/api/v1/identity/login/challenges', json={'contact':profile['email']})
    assert started.status_code == 200
    assert client.post('/api/v1/identity/login/verify', json={'challenge_id':started.json()['challenge_id'],'contact':profile['email'],'otp':'123456'}).status_code == 200
    assert client.post('/api/v1/identity/logout', json={}).status_code == 200
    started = client.post('/api/v1/identity/login/challenges', json={'contact':profile['mobile']})
    assert started.status_code == 200
    concurrent_id = uuid.UUID(started.json()['challenge_id'])
    def attempt():
        try:
            return service.login(concurrent_id, profile['mobile'], '123456')
        except IdentityFailure:
            return None
    with ThreadPoolExecutor(max_workers=2) as pool:
        tokens = list(pool.map(lambda _: attempt(), range(2)))
    assert sum(token is not None for token in tokens) == 1
    token = next(token for token in tokens if token is not None)
    for _ in range(1):
        assert client.post('/api/v1/identity/login/challenges', json={'contact':profile['mobile']}).status_code == 200
    assert client.post('/api/v1/identity/login/challenges', json={'contact':profile['mobile']}).status_code == 429
    with admin.begin() as connection:
        # Audit storage is deliberately invisible to the application role.
        # Inspect it only through the test administrator connection.
        # This disposable-only synthetic department scope lets the test exercise
        # officer authorization; it is never part of the shared seed or grp_dev.
        connection.execute(text("SELECT set_config('grp.correlation_id',:correlation,true),set_config('grp.actor_user_id',:actor,true)"), {
            'correlation':str(uuid.uuid4()), 'actor':str(bootstrap_user_id)})
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='CREATE' AND subject_type='GRIEVANCE'"), {'actor':flow_actor_id}).scalar_one() == 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.ai_executions WHERE actor_user_id=:actor AND workflow='INTAKE_UNDERSTANDING' AND outcome='SUCCESS' AND completed_at IS NOT NULL"), {'actor':flow_actor_id}).scalar_one() == 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='AI_INTAKE_UNDERSTANDING_SUCCESS'"), {'actor':flow_actor_id}).scalar_one() == 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='AI_VOICE_TRANSCRIPTION_SUCCESS'"), {'actor':flow_actor_id}).scalar_one() == 1
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true)"), {'id':str(uuid.uuid4())})
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE action='AUTH_FAILURE'")).scalar_one() >= 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE action='AUTH_FAILURE' AND outcome='UNAUTHORIZED'")).scalar_one() >= 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE action='AUTH_FAILURE' AND outcome='OTHER'")).scalar_one() >= 1
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE subject_type IN ('staff_profiles','user_application_role_grants') AND action='INSERT'")).scalar_one() >= 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE subject_type='user_addresses' AND action='UPDATE'")).scalar_one() >= 1
        provisioned_staff = connection.execute(text('''SELECT u.account_state,s.employment_status,
            (SELECT count(*) FROM grp.user_contacts c WHERE c.user_id=u.user_id AND c.verified_at IS NOT NULL),
            (SELECT count(*) FROM grp.staff_jurisdictions j JOIN grp.staff_department_memberships m USING(membership_id) WHERE m.user_id=u.user_id)
            FROM grp.users u JOIN grp.staff_profiles s USING(user_id) WHERE u.user_id=:id'''), {'id':staff_id}).one()
        assert tuple(provisioned_staff) == ('ACTIVE','ACTIVE',2,1), tuple(provisioned_staff)
    staff_challenge = client.post('/api/v1/identity/login/challenges', json={'contact':staff_mobile})
    assert staff_challenge.status_code == 200
    staff_login = client.post('/api/v1/identity/login/verify', json={'challenge_id':staff_challenge.json()['challenge_id'],'contact':staff_mobile,'otp':'123456'})
    assert staff_login.status_code == 200 and staff_login.json()['landing'] == 'officer'
    staff_access = client.get('/api/v1/identity/access')
    assert staff_access.status_code == 200 and staff_access.json() == {'roles':['OFFICER'],'permissions':['OFFICER_DASHBOARD']}
    staff_home = client.get('/api/v1/staff/dashboard')
    assert staff_home.status_code == 200
    assert staff_home.json()['designation'] == 'SARPANCH' and staff_home.json()['department_names'] == ['Rural Water Supply']
    assert staff_home.json()['roles'] == ['OFFICER'] and staff_home.json()['work_queue'] == []
    assert staff_home.json()['availability_status'] == 'UNKNOWN'
    assert client.post('/api/v1/identity/language', json={'language':'te'}).json()['preferred_language'] == 'te'
    assert client.get('/api/v1/staff/cases/' + str(created.json()['ticket_id'])).status_code == 404
    assert client.post('/api/v1/staff/availability', json={'status':'AVAILABLE'}).json() == {'availability_status':'AVAILABLE'}

    routed_actor_id = service.principal(citizen_session_token)['user_id']
    assert service.principal(citizen_session_token)['user_type'] == '1'
    with TestClient(main.app) as citizen_client:
        citizen_client.cookies.set('grp_session', citizen_session_token)
        assert citizen_client.get('/api/v1/identity/me').status_code == 200
        routed = citizen_client.post('/api/v1/grievances', json={
            'idempotency_key':str(uuid.uuid4()), 'title':'Synthetic water interruption acceptance case',
            'description':'Synthetic acceptance case: water is not reaching the test building.', 'language':'en',
            'incident_area_id':areas['village_id'], 'location_source':'CITIZEN_SELECTED',
            'input_mode':'TEXT', 'external_ai_consent':True, 'source_channel':'WEB'})
        assert routed.status_code == 200, (routed.status_code, routed.json())
        ticket_id = routed.json()['ticket_id']
        def claim_case():
            lease_id = uuid.uuid4()
            with main.engine.begin() as connection:
                claim = connection.execute(text('''SELECT * FROM grp_api.claim_case_processing_job(
                  :actor,:ticket,:lease)'''), {'actor':routed_actor_id,'ticket':ticket_id,'lease':lease_id}).first()
                if claim:
                    time.sleep(0.2)
            return lease_id if claim else None
        with ThreadPoolExecutor(max_workers=2) as pool:
            leases = list(pool.map(lambda _index: claim_case(), range(2)))
        claimed_leases = [lease_id for lease_id in leases if lease_id]
        assert len(claimed_leases) == 1, 'concurrent grievance claims did not yield exactly one winner'
        lease_id = claimed_leases[0]
        with main.engine.begin() as connection:
            connection.execute(text('''SELECT grp_api.release_case_processing_job(
              :actor,:ticket,:lease,'rate_limit')'''), {'actor':routed_actor_id,'ticket':ticket_id,'lease':lease_id})
        with admin.begin() as connection:
            connection.execute(text("SELECT set_config('grp.correlation_id',:id,true),set_config('grp.actor_user_id',:actor,true)"),
                {'id':str(uuid.uuid4()),'actor':str(routed_actor_id)})
            connection.execute(text('''UPDATE grp.grievance_workflow_outbox SET state='PENDING',attempt_count=0,
              available_at=now(),lease_id=NULL,lease_until=NULL,last_error_category=NULL
              WHERE ticket_id=:ticket AND workflow='CASE_PROCESSING' '''), {'ticket':ticket_id})
        main.process_case_processing(routed_actor_id, ticket_id)
        main.process_case_processing(routed_actor_id, ticket_id)
        with admin.connect() as connection:
            assert connection.execute(text('''SELECT count(*) FROM grp.grievance_ai_assessments
              WHERE ticket_id=:ticket AND workflow='CASE_PROCESSING' '''), {'ticket':ticket_id}).scalar_one() == 1
            assert connection.execute(text('''SELECT count(*) FROM grp.ticket_assignments
              WHERE ticket_id=:ticket AND unassigned_at IS NULL '''), {'ticket':ticket_id}).scalar_one() == 1
        assert client.get('/api/v1/staff/dashboard').json()['work_queue'][0]['ticket_id'] == ticket_id
        case_path = f'/api/v1/staff/cases/{ticket_id}'
        staff_case = client.get(case_path)
        assert staff_case.status_code == 200, staff_case.text
        details = staff_case.json()
        assert details['current_status'] == 'ASSIGNED'
        assert details['department_name'] == 'Rural Water Supply'
        assert details['action_plan']['state'] == 'PENDING_OFFICER_REVIEW'
        assert len(details['action_plan']['actions']) == 1
        plan_id = details['action_plan']['plan_id']
        review = client.post(f'{case_path}/action-plans/{plan_id}/review', json={'decision':'APPROVE'})
        assert review.status_code == 200 and review.json()['state'] == 'APPROVED'
        started_work = client.post(case_path + '/start-work', json={})
        assert started_work.status_code == 200 and started_work.json()['current_status'] == 'IN_PROGRESS'
        assert client.post(case_path + '/comments', json={
            'comment_text':'Synthetic public update.', 'visibility':'PUBLIC'}).status_code == 200
        assert client.post(case_path + '/comments', json={
            'comment_text':'Synthetic internal note.', 'visibility':'INTERNAL'}).status_code == 200
        assert citizen_client.get(case_path).status_code == 403
        citizen_messages = citizen_client.get('/api/v1/identity/messages')
        assert citizen_messages.status_code == 200
        assert any(row['comment_text'] == 'Synthetic public update.' for row in citizen_messages.json())
        assert all(row['comment_text'] != 'Synthetic internal note.' for row in citizen_messages.json())
        citizen_cases = citizen_client.get('/api/v1/grievances?language=en')
        assert citizen_cases.status_code == 200
        citizen_case = next(row for row in citizen_cases.json() if row['ticket_id'] == ticket_id)
        assert citizen_case['current_status'] == 'IN_PROGRESS'
        assert client.get(case_path).json()['action_plan']['state'] == 'APPROVED'
        assert client.post('/api/v1/staff/availability',json={'status':'UNAVAILABLE'}).json() == {'availability_status':'UNAVAILABLE'}
        synthetic_staff_id = supervisor_id
        supervisor_case = citizen_client.post('/api/v1/grievances', json={
            'idempotency_key':str(uuid.uuid4()),'title':'Synthetic supervisor fallback case',
            'description':'Synthetic acceptance case: a service issue needs a supervisor fallback.',
            'language':'en','incident_area_id':areas['village_id'],'location_source':'CITIZEN_SELECTED',
            'input_mode':'TEXT','external_ai_consent':True,'source_channel':'WEB'})
        assert supervisor_case.status_code == 200
        supervisor_ticket_id = supervisor_case.json()['ticket_id']
        main.process_case_processing(routed_actor_id, supervisor_ticket_id)
        with admin.connect() as connection:
            assignment = connection.execute(text('''SELECT assigned_to_user_id,assigned_role
              FROM grp.ticket_assignments WHERE ticket_id=:ticket AND unassigned_at IS NULL'''),
              {'ticket':supervisor_ticket_id}).one()
            assert tuple(assignment) == (supervisor_id,'SUPERVISOR')
        with TestClient(main.app) as supervisor_client:
            supervisor_login = supervisor_client.post('/api/v1/identity/login/challenges',json={'contact':supervisor_mobile})
            assert supervisor_login.status_code == 200
            supervisor_authenticated = supervisor_client.post('/api/v1/identity/login/verify',json={
                'challenge_id':supervisor_login.json()['challenge_id'],'contact':supervisor_mobile,'otp':'123456'})
            assert supervisor_authenticated.status_code == 200 and supervisor_authenticated.json()['landing'] == 'supervisor'
            supervisor_access = supervisor_client.get('/api/v1/identity/access')
            assert supervisor_access.status_code == 200 and supervisor_access.json()['roles'] == ['SUPERVISOR']
            queue = supervisor_client.get('/api/v1/staff/dashboard')
            assert queue.status_code == 200
            assert any(item['ticket_id'] == supervisor_ticket_id for item in queue.json()['work_queue'])
            supervisor_case_path = f'/api/v1/staff/cases/{supervisor_ticket_id}'
            supervisor_case_detail = supervisor_client.get(supervisor_case_path)
            assert supervisor_case_detail.status_code == 200
            supervisor_plan_id = supervisor_case_detail.json()['action_plan']['plan_id']
            supervisor_review = supervisor_client.post(
                f'{supervisor_case_path}/action-plans/{supervisor_plan_id}/review',json={'decision':'APPROVE'})
            assert supervisor_review.status_code == 200 and supervisor_review.json()['state'] == 'APPROVED'
            supervisor_work = supervisor_client.post(supervisor_case_path + '/start-work',json={})
            assert supervisor_work.status_code == 200 and supervisor_work.json()['current_status'] == 'IN_PROGRESS'
    assert client.get('/api/v1/staff/dashboard').json()['preferred_language'] == 'te'
    assert client.get('/api/v1/identity/me').status_code == 401
    assert client.post('/api/v1/identity/logout', json={}).status_code == 200
    with admin.begin() as connection:
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true)"), {'id':str(uuid.uuid4())})
        connection.execute(text("UPDATE grp.auth_sessions SET created_at=now()-interval '9 hours', expires_at=now()-interval '1 hour' WHERE token_digest=:digest"), {'digest':session_digest(token, bytes([3])*32)})
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='GRIEVANCE_ACTION_PLAN_REVIEWED'"), {'actor':staff_id}).scalar_one() == 1
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='GRIEVANCE_WORK_STARTED'"), {'actor':staff_id}).scalar_one() == 1
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='GRIEVANCE_STAFF_UPDATE_ADDED'"), {'actor':staff_id}).scalar_one() == 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='STAFF_AVAILABILITY_CHANGED'"), {'actor':staff_id}).scalar_one() == 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE actor_user_id=:actor AND action='PREFERRED_LANGUAGE_CHANGED'"), {'actor':staff_id}).scalar_one() == 1
    admin.dispose()
    try:
        service.profile(token)
        raise AssertionError('Expired session was accepted')
    except IdentityFailure as exc:
        assert exc.code == 'unauthorized'
print('Synthetic-provider citizen identity, one-submit processing, Officer-first routing, Supervisor fallback, role dashboards, case lifecycle, administrator provisioning, staff authorization, audit, concurrency, rate limiting and session expiration passed against disposable PostgreSQL.')
