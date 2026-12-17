"""Verify original seed jurisdiction assignments on an initial test database."""
import os
import psycopg

expected_examples={6:1020,7:1190,8:2845,9:4129}
role_types={11:'LOCAL_BODY',12:'LOCAL_BODY',13:'LOCAL_BODY',20:'SUB_DISTRICT',21:'SUB_DISTRICT',22:'SUB_DISTRICT',23:'SUB_DISTRICT',30:'DISTRICT',31:'DISTRICT',32:'DISTRICT',33:'DISTRICT',40:'STATE',41:'STATE',42:'STATE'}
with psycopg.connect(os.environ['GRP_MIGRATION_DSN']) as c:
    rows=c.execute('SELECT u.user_id,u.role_id,u.org_unit_id,g.org_type FROM grp.users u LEFT JOIN grp.org_units g ON g.org_unit_id=u.org_unit_id WHERE u.user_type_id=2').fetchall()
    assert len(rows)==126
    for user_id,role_id,org_id,org_type in rows:
        assert org_id is not None and org_type==role_types[role_id]
        if user_id in expected_examples:assert org_id==expected_examples[user_id]
    print('All 126 initial employee jurisdictions and owner examples passed.')
