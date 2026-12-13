"""Synthetic OTP provider, real FastAPI and disposable PostgreSQL integration."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'GRP_AIENGINE'))
from fastapi.testclient import TestClient
from sqlalchemy import URL, create_engine, text
import grp_app.main as main
from grp_app.citizen_identity import CitizenIdentity, IdentityFailure
from grp_app.providers import ProviderError
from grp_app.identity_contracts import session_digest


class SyntheticProvider:
    def send(self, identifier):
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

service = CitizenIdentity(main.engine, SyntheticProvider(), bytes([1])*32, bytes([2])*32, bytes([3])*32)
main.identity_service = lambda: service
profile = {'first_name':'FlowTest', 'last_name':'Synthetic', 'mobile':'+12025550198', 'email':'synthetic@example.invalid',
           'country_id':1, 'state_area_id':areas['state_id'], 'district_area_id':areas['district_id'],
           'sub_district_area_id':areas['sub_id'], 'local_body_area_id':areas['local_id'],
           'city_area_id':areas['village_id'], 'address_line1':'Synthetic address', 'postal_code':'500001', 'language':'en'}

with TestClient(main.app) as client:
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
    other_id = service.begin('LOGIN', profile['mobile'], 'synthetic-second-device')
    other_session = service.login(other_id, profile['mobile'], '123456')
    started = client.post('/api/v1/identity/email/challenges', json={})
    assert started.status_code == 200
    email_id = started.json()['challenge_id']
    import uuid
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
        connection.execute(text("SELECT set_config('grp.correlation_id',:id,true)"), {'id':str(uuid.uuid4())})
        connection.execute(text("UPDATE grp.auth_sessions SET created_at=now()-interval '9 hours', expires_at=now()-interval '1 hour' WHERE token_digest=:digest"), {'digest':session_digest(token, bytes([3])*32)})
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE action='AUTH_FAILURE'")).scalar_one() >= 2
        assert connection.execute(text("SELECT count(*) FROM grp_audit.events WHERE subject_type='user_addresses' AND action='UPDATE'")).scalar_one() >= 1
    admin.dispose()
    try:
        service.profile(token)
        raise AssertionError('Expired session was accepted')
    except IdentityFailure as exc:
        assert exc.code == 'unauthorized'
print('Synthetic-provider registration, mobile and email verification/login, profile updates, replay rejection, concurrent consumption, rate limiting and logout passed against PostgreSQL.')
