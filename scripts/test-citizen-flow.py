"""Synthetic OTP provider, real FastAPI and disposable PostgreSQL integration."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os
import sys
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
from grp_app.identity_contracts import session_digest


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
    assert connection.engine.url.database.startswith('grp_fresh_test_')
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
profile = {'first_name':'FlowTest', 'last_name':'Synthetic', 'mobile':'+12025550198', 'email':'synthetic@example.invalid',
           'country_id':1, 'state_area_id':areas['state_id'], 'district_area_id':areas['district_id'],
           'sub_district_area_id':areas['sub_id'], 'local_body_area_id':areas['local_id'],
           'city_area_id':areas['village_id'], 'address_line1':'Synthetic address', 'postal_code':'500001', 'language':'en'}

with TestClient(main.app) as client:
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
    assert result.json()['email_verified'] is False
    access = client.get('/api/v1/identity/access')
    assert access.status_code == 200 and access.json() == {'roles': [], 'permissions': []}
    assert client.get('/api/v1/admin/staff/options').status_code == 403
    from grp_app.intake_ai import IntakeUnderstanding
    class SyntheticOpenRouter:
        def __init__(self, *args, **kwargs):
            pass
        def structured_chat(self, model, messages, output_type, providers):
            assert providers == []
            assert 'synthetic water interruption' in messages[1]['content'].casefold()
            return IntakeUnderstanding(language='en', subject='Water interruption',
                summary='The citizen reports a water interruption.',
                clarification_question='When did it begin?', uncertainty=None)
    main.OpenRouterClient = SyntheticOpenRouter
    main.settings.openrouter_enabled = True
    main.settings.openrouter_api_key = SecretStr('synthetic-key')
    main.settings.openrouter_allowed_providers = ''
    ai = client.post('/api/v1/ai/intake/understanding', json={
        'text':'Synthetic water interruption near the test building.', 'language':'en'})
    assert ai.status_code == 200, ai.status_code
    assert ai.json()['subject'] == 'Water interruption'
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
    with main.engine.begin() as connection:
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true),set_config('grp.actor_user_id',:actor,true)"),
                           {'id':str(uuid.uuid4()),'actor':str(bootstrap_user_id)})
        assert connection.execute(text('SELECT grp_api.bootstrap_first_application_admin(:actor)'),
                                  {'actor':bootstrap_user_id}).scalar_one() is False
    admin_access = client.get('/api/v1/identity/access')
    assert admin_access.status_code == 200
    assert admin_access.json() == {'roles':['ADMINISTRATOR'],'permissions':['ADMIN_DASHBOARD','CITIZEN_PROVISION','STAFF_PROVISION']}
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
        assert unauthenticated.post('/api/v1/identity/login/verify', json={
            'challenge_id':citizen_login.json()['challenge_id'],'contact':citizen_mobile,'otp':'123456'}).status_code == 200
        citizen_me = unauthenticated.get('/api/v1/identity/me')
        assert citizen_me.status_code == 200 and citizen_me.json()['first_name'] == 'AdminCreated'
        assert citizen_me.json()['address_line1'] == citizen_profile['address_line1']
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
    admin_url = os.environ.get('GRP_TEST_ADMIN_DATABASE_URL')
    if admin_url is None:
        # Also support direct invocation against an explicitly disposable database.
        from dotenv import dotenv_values
        config = dotenv_values(Path(__file__).resolve().parents[1] / '.env')
        admin_url = URL.create('postgresql+psycopg', username=config['POSTGRES_ADMIN_USER'],
                               password=config['POSTGRES_ADMIN_PASSWORD'], host='127.0.0.1',
                               port=main.engine.url.port, database=main.engine.url.database)
    admin = create_engine(admin_url)
    assert admin.url.database.startswith('grp_fresh_test_')
    with admin.begin() as connection:
        # Audit storage is deliberately invisible to the application role.
        # Inspect it only through the test administrator connection.
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE action='CREATE' AND subject_type='GRIEVANCE'")).scalar_one() == 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.ai_executions WHERE workflow='INTAKE_UNDERSTANDING' AND outcome='SUCCESS' AND completed_at IS NOT NULL")).scalar_one() == 1
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE action='AI_INTAKE_SUCCESS'")).scalar_one() == 1
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true)"), {'id':str(uuid.uuid4())})
        connection.execute(text("UPDATE grp.auth_sessions SET created_at=now()-interval '9 hours', expires_at=now()-interval '1 hour' WHERE token_digest=:digest"), {'digest':session_digest(token, bytes([3])*32)})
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
    assert client.get('/api/v1/identity/me').status_code == 401
    assert client.post('/api/v1/identity/logout', json={}).status_code == 200
    admin.dispose()
    try:
        service.profile(token)
        raise AssertionError('Expired session was accepted')
    except IdentityFailure as exc:
        assert exc.code == 'unauthorized'
print('Synthetic-provider citizen registration/login/profile, verified first-administrator bootstrap, administrator staff provisioning, independent mobile/email activation, role authorization/dashboard, replay rejection, concurrency, rate limiting and logout passed against PostgreSQL.')
