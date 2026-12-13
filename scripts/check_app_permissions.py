"""Verify identity access excludes password data and schema modification."""
import os

import psycopg
from psycopg import errors

try:
    from .compare_schema import local_dsn
except ImportError:  # Support direct execution as a script.
    from compare_schema import local_dsn


def verify(url: str) -> None:
    with psycopg.connect(local_dsn(url)) as connection:
        with connection.cursor() as cursor:
            cursor.execute("SELECT ticket_id, current_status FROM grp.tickets LIMIT 0")
            try:
                cursor.execute("SELECT password_hash FROM grp.users LIMIT 0")
            except errors.InsufficientPrivilege:
                connection.rollback()
            else:
                raise AssertionError("grp_app can read legacy password hashes")
            try:
                cursor.execute("CREATE TABLE grp.app_schema_write_probe(id integer)")
            except errors.InsufficientPrivilege:
                connection.rollback()
            else:
                raise AssertionError("grp_app can modify the business schema")


def main() -> None:
    verify(os.environ["DATABASE_URL"])
    print("Application role reads runtime columns and cannot read password hashes or alter grp.")


if __name__ == "__main__":
    main()
