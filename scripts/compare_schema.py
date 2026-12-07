"""Compare the deterministic grp business-schema signature of two local databases."""
from __future__ import annotations

import ipaddress
import os
import sys
from urllib.parse import urlsplit, urlunsplit

import psycopg


POSTGRES_TARGET_ENV = (
    "PGHOST",
    "PGHOSTADDR",
    "PGPORT",
    "PGDATABASE",
    "PGSERVICE",
    "PGSERVICEFILE",
    "PGSYSCONFDIR",
    "PGLOADBALANCEHOSTS",
    "PGTARGETSESSIONATTRS",
)


def local_dsn(url: str) -> str:
    try:
        parsed = urlsplit(url)
        host = (parsed.hostname or "").rstrip(".").lower()
        allowed = host == "localhost" or ipaddress.ip_address(host).is_loopback
        port = parsed.port
        configured_overrides = [name for name in POSTGRES_TARGET_ENV if name in os.environ]
        valid = (
            parsed.scheme in {"postgres", "postgresql", "postgresql+psycopg"}
            and allowed
            and bool(parsed.path.strip("/"))
            and (port is None or 1 <= port <= 65535)
            and not parsed.query
            and not parsed.fragment
            and not configured_overrides
        )
    except ValueError:
        valid = False
    if not valid:
        raise ValueError("Schema comparison accepts only a local loopback PostgreSQL URL.")
    scheme = "postgresql" if parsed.scheme.endswith("+psycopg") else parsed.scheme
    return urlunsplit((scheme, parsed.netloc, parsed.path, "", ""))


QUERIES = {
    "relations": """SELECT c.relname, c.relkind, pg_get_userbyid(c.relowner) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='grp' AND c.relkind IN ('r','p','v','m','S') ORDER BY c.relname""",
    "columns": """SELECT c.relname, a.attnum, a.attname, format_type(a.atttypid,a.atttypmod), a.attnotnull,
        COALESCE(pg_get_expr(d.adbin,d.adrelid),''), a.attidentity, a.attgenerated
        FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid JOIN pg_namespace n ON n.oid=c.relnamespace
        LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum
        WHERE n.nspname='grp' AND c.relkind IN ('r','p') AND a.attnum>0 AND NOT a.attisdropped
        ORDER BY c.relname,a.attnum""",
    "constraints": """SELECT c.conrelid::regclass::text,c.conname,c.contype,pg_get_constraintdef(c.oid,true),
        c.convalidated,c.condeferrable,c.condeferred FROM pg_constraint c JOIN pg_namespace n ON n.oid=c.connamespace
        WHERE n.nspname='grp' ORDER BY 1,2""",
    "indexes": """SELECT t.relname,i.relname,pg_get_indexdef(i.oid),x.indisvalid,x.indisunique
        FROM pg_index x JOIN pg_class i ON i.oid=x.indexrelid JOIN pg_class t ON t.oid=x.indrelid
        JOIN pg_namespace n ON n.oid=t.relnamespace WHERE n.nspname='grp' ORDER BY 1,2""",
    "sequences": """SELECT s.relname,pg_get_userbyid(s.relowner),format_type(q.seqtypid,NULL),q.seqstart,q.seqmin,q.seqmax,q.seqincrement,q.seqcache,q.seqcycle,
        COALESCE(t.relname,'') AS owned_table,COALESCE(a.attname,'') AS owned_column
        FROM pg_class s JOIN pg_namespace n ON n.oid=s.relnamespace JOIN pg_sequence q ON q.seqrelid=s.oid
        LEFT JOIN pg_depend dep ON dep.objid=s.oid AND dep.classid='pg_class'::regclass AND dep.deptype IN ('a','i')
        LEFT JOIN pg_class t ON t.oid=dep.refobjid LEFT JOIN pg_attribute a ON a.attrelid=t.oid AND a.attnum=dep.refobjsubid
        WHERE n.nspname='grp' AND s.relkind='S' ORDER BY 1""",
    "views": """SELECT c.relname,regexp_replace(pg_get_viewdef(c.oid,true),'\\s+',' ','g')
        FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='grp' AND c.relkind IN ('v','m') ORDER BY 1""",
    "extensions": """SELECT e.extname,e.extversion,n.nspname,pg_get_userbyid(e.extowner) FROM pg_extension e JOIN pg_namespace n ON n.oid=e.extnamespace
        WHERE e.extname IN ('pg_trgm','pgcrypto') ORDER BY 1""",
}


def signature(url: str) -> dict[str, list[tuple]]:
    # Owners are compared as names. OIDs are never selected; baseline derivation
    # remaps provider-specific owners to the dedicated local migration role.
    # Data and sequence runtime values are excluded; definitions and sequence ownership are compared.
    with psycopg.connect(local_dsn(url)) as conn:
        with conn.cursor() as cur:
            cur.execute("SET search_path TO pg_catalog, grp")
            return {name: cur.execute(sql).fetchall() for name, sql in QUERIES.items()}


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: compare_schema.py LOCAL_REFERENCE_URL LOCAL_CANDIDATE_URL", file=sys.stderr)
        return 2
    reference, candidate = signature(sys.argv[1]), signature(sys.argv[2])
    if reference != candidate:
        for name in reference:
            if reference[name] != candidate[name]:
                before = set(reference[name])
                after = set(candidate[name])
                removed = sorted(before - after, key=str)
                added = sorted(after - before, key=str)
                print(f"Schema mismatch in {name}: removed={removed[:3]} added={added[:3]}", file=sys.stderr)
        return 1
    print("Structural signatures match (grp objects; data and sequence runtime values excluded).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
