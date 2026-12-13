"""Exercise the actual API against a disposable local database seeded by Liquibase."""
from pathlib import Path
import sys
import runpy

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'GRP_AIENGINE'))
from fastapi.testclient import TestClient
from sqlalchemy import text
from grp_app.main import app, engine

with TestClient(app) as client:
    response = client.get('/api/v1/geography/countries')
    assert response.status_code == 200
    countries = response.json()
    assert [(c['id'], c['code']) for c in countries] == [(1, 'IND')]
    root_response = client.get('/api/v1/geography/areas', params={'country_id': 1})
    assert root_response.status_code == 200
    roots = root_response.json()
    assert len(roots) == 1 and roots[0]['kind'] == 'COUNTRY'
    states_response = client.get('/api/v1/geography/areas', params={'country_id': 1, 'parent_id': roots[0]['id']})
    assert states_response.status_code == 200
    states = states_response.json()
    assert len(states) == 1 and states[0]['kind'] == 'STATE'
    districts_response = client.get('/api/v1/geography/areas', params={'country_id': 1, 'parent_id': states[0]['id'], 'language': 'te'})
    assert districts_response.status_code == 200
    districts = districts_response.json()
    assert len(districts) == 28 and all(d['kind'] == 'DISTRICT' for d in districts)
    with engine.connect() as connection:
        unnamed = connection.execute(text("SELECT area_id,parent_area_id FROM grp.geo_areas WHERE area_kind='LOCAL_BODY' AND name_en='' LIMIT 1")).mappings().one()
    siblings = client.get('/api/v1/geography/areas', params={'country_id': 1, 'parent_id': unnamed['parent_area_id']})
    assert siblings.status_code == 200
    entry = next(item for item in siblings.json() if item['id'] == unnamed['area_id'])
    assert entry['label'] == f"Unnamed area (ID {unnamed['area_id']})"
    children = client.get('/api/v1/geography/areas', params={'country_id': 1, 'parent_id': unnamed['area_id']})
    assert children.status_code == 200 and all(child['kind'] == 'VILLAGE' for child in children.json())
print('Database-backed geography API returned the authorized country, state and 28 districts.')
runpy.run_path(str(Path(__file__).with_name('test-reference-content.py')), run_name='__main__')
