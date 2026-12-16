"""Validate the Git-safe consolidated development seed without a source dump."""
from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SEED_DIR = ROOT / "seed"
EXPECTED = {
    "countries": 2, "departments": 7, "emp_roles": 17, "issue_categories": 19,
    "org_units": 118133, "sys_user_roles": 5, "user_type": 4, "users": 352,
    "emp_dept_map": 126, "emp_roles_map": 126, "ai_requests": 10,
    "ai_extractions": 5, "tickets": 5, "ticket_assignments": 5,
    "ticket_status_history": 5,
}


def unescape(value: str) -> str | None:
    if value == r"\N":
        return None
    out: list[str] = []
    i = 0
    substitutions = {"b":"\b", "f":"\f", "n":"\n", "r":"\r", "t":"\t", "v":"\v", "\\":"\\"}
    while i < len(value):
        if value[i] == "\\" and i + 1 < len(value):
            i += 1
            out.append(substitutions.get(value[i], value[i]))
        else:
            out.append(value[i])
        i += 1
    return "".join(out)


def sections(content: str) -> dict[str, tuple[list[str], list[list[str | None]]]]:
    result: dict[str, tuple[list[str], list[list[str | None]]]] = {}
    pattern = re.compile(r'^COPY stg_([a-z_]+) \((.*?)\) FROM STDIN;$', re.M)
    for match in pattern.finditer(content):
        table = match.group(1)
        columns = match.group(2).replace('"', '').split(',')
        end = content.find("\n\\.\n", match.end())
        if end < 0:
            raise ValueError("A consolidated COPY section is incomplete.")
        data = content[match.end() + 1:end].rstrip("\n")
        rows = []
        for line in data.split("\n") if data else []:
            fields = line.split("\t")
            if len(fields) != len(columns):
                raise ValueError("A consolidated seed record has an invalid width.")
            rows.append([unescape(field) for field in fields])
        result[table] = (columns, rows)
    return result


def main() -> int:
    try:
        path = SEED_DIR / "seed.sql"
        if path.is_symlink() or not path.is_file():
            raise ValueError("seed.sql is missing or not a regular file")
        payload = path.read_bytes()
        digest = hashlib.sha256(payload).hexdigest()
        manifest = json.loads((SEED_DIR / "manifest.json").read_text(encoding="utf-8"))
        if manifest.get("seed_file") != "seed.sql" or manifest.get("seed_version") != "grp-dev-seed-v1" or manifest.get("seed_sha256") != digest:
            raise ValueError("seed manifest checksum or version mismatch")
        text = payload.decode("utf-8")
        staged = sections(text)
        if set(staged) != set(EXPECTED):
            raise ValueError("the seed has a missing or unexpected data section")
        counts = {table: len(staged[table][1]) for table in EXPECTED}
        if counts != EXPECTED or manifest.get("loaded_table_counts") != EXPECTED:
            raise ValueError("the consolidated row counts differ from the manifest")
        users_columns, users = staged["users"]
        users_idx = {column: users_columns.index(column) for column in users_columns}
        if len(users_columns) != 20:
            raise ValueError("sanitized identity fields are invalid")
        for row in users:
            if (row[users_idx["phone"]] is not None or row[users_idx["email"]] is not None or
                row[users_idx["password_hash"]] is not None or row[users_idx["is_verified"]] != "f" or
                row[users_idx["is_active"]] != "f" or any(row[users_idx[field]] is not None for field in
                    ("address_line1","address_line2","city","state","postal_code","sub_district","district","local_body")) or
                row[users_idx["first_name"]] != "Development" or
                not (row[users_idx["last_name"]] or "").startswith("User ") or
                not (row[users_idx["display_name"]] or "").startswith("Development User ") or
                row[users_idx["user_type"]] not in {"1","2","3","4"}):
                raise ValueError("sanitized identity fields are invalid")
        if text.count("alembic_version") > 0 or "password_hash\t" in text or "CREATE TABLE" in text:
            raise ValueError("the seed includes migration history, credentials, or schema DDL")
        if manifest.get("source_rows_total") != 118822 or manifest.get("source_rows_loaded") != 118821 or manifest.get("excluded_rows") != {"alembic_version":1}:
            raise ValueError("source row reconciliation is incomplete")
        if manifest.get("employee_department_links") != 126 or manifest.get("employee_designation_links") != 126:
            raise ValueError("employee relationship reconciliation is incomplete")
        if manifest.get("jurisdiction_fixture", {}).get("is_synthetic") is not True or manifest.get("jurisdiction_fixture", {}).get("effective") is not False:
            raise ValueError("synthetic jurisdiction fixture is not clearly constrained")
        print(f"Sanitized consolidated seed verified: {sum(counts.values())} rows, {len(counts)} tables, SHA-256 {digest}.")
        return 0
    except (OSError, UnicodeError, ValueError, KeyError, TypeError, json.JSONDecodeError) as exc:
        print(f"Consolidated seed verification failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
