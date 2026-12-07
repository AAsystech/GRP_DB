"""Derive local-only SQL from the immutable Neon pg_dump baseline."""
from __future__ import annotations

import argparse
import hashlib
import re
from pathlib import Path

EXPECTED_SHA256 = "163ada722f51b7810469dfd91e1e66830bce6279b98e6c3dce12d4c0aca4df98"
ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "baseline" / "schema.sql"


def derive(source: Path = SOURCE) -> str:
    raw = source.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    if digest != EXPECTED_SHA256:
        raise SystemExit(f"Baseline SHA-256 mismatch: {digest}")
    text = raw.decode("utf-8")
    kept: list[str] = []
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("\\restrict ") or stripped.startswith("\\unrestrict "):
            continue
        if stripped == "CREATE SCHEMA grp;":
            continue  # bootstrap creates it with the dedicated migration role as owner
        if re.match(r"ALTER\s+(?:SCHEMA|TABLE|SEQUENCE|VIEW)\s+.*\sOWNER\s+TO\s+", stripped, re.I):
            continue
        if stripped.startswith("ALTER DEFAULT PRIVILEGES FOR ROLE cloud_admin"):
            continue
        if stripped.startswith("COMMENT ON EXTENSION "):
            continue  # extensions remain installed; the migration role does not own them
        # pg_dump session setup is not part of the business schema and varies by server/psql.
        if stripped.startswith(("SET ", "SELECT pg_catalog.set_config(", "\\")):
            continue
        kept.append(line)
    portable = "\n".join(kept).rstrip() + "\n"
    executable_sql = "\n".join(line for line in portable.splitlines() if not line.lstrip().startswith("--"))
    if any(role in executable_sql for role in ("neondb_owner", "cloud_admin", "neon_superuser")):
        raise SystemExit("Neon-specific role references remain in derived SQL")
    return portable


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    sql = derive()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(sql, encoding="utf-8", newline="\n")
    print(f"Verified {EXPECTED_SHA256}; wrote local-only derivation to {args.output}")


if __name__ == "__main__":
    main()
