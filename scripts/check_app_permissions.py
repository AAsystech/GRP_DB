"""Verify the DEV-01 role has only its reviewed runtime read capability."""
import ipaddress
import os
from urllib.parse import urlsplit

import psycopg
from psycopg import errors

url = os.environ["DATABASE_URL"]
parsed = urlsplit(url)
try:
    local = parsed.hostname == "localhost" or ipaddress.ip_address(parsed.hostname or "").is_loopback
except ValueError:
    local = False
if parsed.scheme not in {"postgres", "postgresql", "postgresql+psycopg"} or not local or not parsed.path.strip("/"):
    raise ValueError("DATABASE_URL must target a local loopback PostgreSQL database")
with psycopg.connect(url.replace("postgresql+psycopg://", "postgresql://", 1)) as connection:
    with connection.cursor() as cursor:
        cursor.execute("SELECT ticket_id, current_status FROM grp.tickets LIMIT 0")
        try:
            cursor.execute("SELECT user_id FROM grp.users LIMIT 0")
        except errors.InsufficientPrivilege:
            connection.rollback()
        else:
            raise AssertionError("grp_app can read a protected table")
        try:
            cursor.execute("CREATE TABLE grp.app_schema_write_probe(id integer)")
        except errors.InsufficientPrivilege:
            connection.rollback()
        else:
            raise AssertionError("grp_app can modify the business schema")
print("Application role reads the runtime columns and cannot access protected tables or alter grp.")
