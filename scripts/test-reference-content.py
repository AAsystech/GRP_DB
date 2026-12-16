"""Compare legacy-loaded reference fields with generated inputs from seed.sql."""
from datetime import datetime
from decimal import Decimal
from pathlib import Path
import csv
import os
import subprocess
import sys

import psycopg
from sqlalchemy.engine import make_url

root = Path(__file__).resolve().parents[1]
subprocess.run([sys.executable, str(root / 'scripts' / 'materialize-legacy-reference-data.py')],
               cwd=root, check=True, stdout=subprocess.DEVNULL)
sys.path.insert(0, str(root / 'scripts'))
from compare_schema import local_dsn

configuration = {}
for line in (root / '.env').read_text(encoding='utf-8-sig').splitlines():
    if '=' in line and not line.lstrip().startswith('#'):
        key, value = line.split('=', 1)
        configuration[key.strip()] = value.strip()
app_url = make_url(os.environ['DATABASE_URL'])
if app_url.database is None or not app_url.database.startswith(('grp_fresh_test_', 'grp_seed_test_')):
    raise RuntimeError('Reference content test requires a disposable fresh-test database')
migration_url = app_url.set(username='grp_migration', password=configuration['MIGRATION_DB_PASSWORD'])
dsn = local_dsn(migration_url.render_as_string(hide_password=False))

tables = {
    'countries': ('country_id', ['country_id','country_code','country_name','phone_code','currency_code','is_service_country','is_active','created_at']),
    'departments': ('department_id', ['department_id','dept_code','dept_name','is_active']),
    'emp_roles': ('role_id', ['role_id','role_name']),
    'issue_categories': ('category_id', ['category_id','dept_id','category_name','subcategory_name','is_active']),
    'org_units': ('org_unit_id', ['org_unit_id','org_type','org_name','org_code','parent_org_unit_id','latitude','longitude','is_active','created_at']),
    'sys_user_roles': ('id', ['id','role']),
    'user_type': ('user_type_id', ['user_type_id','user_type']),
}
integers = {'country_id','department_id','role_id','category_id','dept_id','org_unit_id','parent_org_unit_id','id'}
booleans = {'is_active','is_service_country'}
decimals = {'latitude','longitude'}

def normalize(name, value):
    if value is None or value == '':
        return '' if name == 'org_name' else None
    if name == 'phone_code' and str(value).startswith("'"):
        value = str(value)[1:]
    if name in integers:
        return int(value)
    if name in booleans:
        if isinstance(value, bool):
            return value
        return {'true': True, 't': True, 'false': False, 'f': False}[str(value).lower()]
    if name in decimals:
        return Decimal(value)
    if name == 'created_at':
        return value if isinstance(value, datetime) else datetime.fromisoformat(value)
    return str(value)

with psycopg.connect(dsn) as connection:
    with connection.cursor() as cursor:
        for table, (pk, columns) in tables.items():
            with (root / 'seed' / f'{table}.csv').open(encoding='utf-8-sig', newline='') as stream:
                expected = {normalize(pk, row[pk]): tuple(normalize(column, row[column]) for column in columns)
                            for row in csv.DictReader(stream)}
            cursor.execute(f"SELECT {','.join(columns)} FROM grp.{table}")
            actual = {normalize(pk, row[0]): tuple(normalize(column, value) for column, value in zip(columns, row))
                      for row in cursor}
            if expected != actual:
                raise AssertionError(f'Reference content mismatch in {table}')
print('Every loaded reference record matches the consolidated seed fields.')
