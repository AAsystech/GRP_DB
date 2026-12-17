"""Verify the private consolidated seed without displaying record values."""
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


def rows_hash(columns: list[str], rows: list[list[str | None]]) -> str:
    payload = json.dumps({"columns": columns, "rows": rows}, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def main() -> int:
    try:
        path = SEED_DIR / "seed.sql"
        manifest_path = SEED_DIR / "manifest.json"
        if path.is_symlink() or not path.is_file() or manifest_path.is_symlink() or not manifest_path.is_file():
            raise ValueError("seed.sql or its manifest is missing or not a regular file")
        payload = path.read_bytes()
        digest = hashlib.sha256(payload).hexdigest()
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if (manifest.get("seed_file") != "seed.sql" or manifest.get("seed_version") != "grp-dev-seed-v2"
                or manifest.get("seed_sha256") != digest or manifest.get("local_seed_contains_private_owner_data") is not True):
            raise ValueError("seed manifest checksum, version, or private-data marker mismatch")
        text = payload.decode("utf-8")
        staged = sections(text)
        expected_stages = set(EXPECTED) | {"legacy_identity", "user_addresses"}
        if set(staged) != expected_stages:
            raise ValueError("the seed has a missing or unexpected data section")
        counts = {table: len(staged[table][1]) for table in EXPECTED}
        extra_counts = {"legacy_source_user_map": len(staged["legacy_identity"][1]),
                        "user_addresses": len(staged["user_addresses"][1])}
        if counts != EXPECTED or manifest.get("loaded_table_counts") != EXPECTED:
            raise ValueError("the consolidated source table counts differ from the manifest")
        if extra_counts != manifest.get("loaded_additional_table_counts"):
            raise ValueError("the transformed identity or address counts differ from the manifest")
        actual_hashes = {table: rows_hash(*staged[table]) for table in expected_stages}
        if actual_hashes != manifest.get("staged_content_sha256"):
            raise ValueError("one or more source-derived table payloads differ from the manifest")
        users_columns, users = staged["users"]
        idx = {column: users_columns.index(column) for column in users_columns}
        if len(users_columns) != 20:
            raise ValueError("legacy user field mapping is incomplete")
        preserved = ("phone", "email", "password_hash", "display_name", "first_name", "last_name",
                     "address_line1", "city", "state", "postal_code", "sub_district", "district", "local_body")
        for row in users:
            if any(row[idx[column]] is None or not row[idx[column]].strip() for column in preserved):
                raise ValueError("owner-supplied identity or geographic values were lost")
            if row[idx["is_verified"]] != "f" or row[idx["is_active"]] != "f" or row[idx["user_type"]] not in {"1", "2", "3", "4"}:
                raise ValueError("legacy flags or account types were not safely reconciled")
        types = {kind: sum(row[idx["user_type"]] == kind for row in users) for kind in ("1", "2", "3", "4")}
        if types != {"1":226,"2":126,"3":0,"4":0}:
            raise ValueError("normalized legacy user type counts differ from the approved source")
        identity_columns, identities = staged["legacy_identity"]
        identity_idx = {column: identity_columns.index(column) for column in identity_columns}
        if len(identities) != 352 or any(len(row[identity_idx["source_fingerprint"]] or "") != 64 for row in identities):
            raise ValueError("source identity reconciliation is incomplete")
        if "INSERT INTO grp.user_application_role_grants" in text or "INSERT INTO grp.system_role_grants" in text:
            raise ValueError("the seed contains an authorization grant")
        if "INSERT INTO grp.staff_jurisdictions" in text or "INSERT INTO grp.department_jurisdictions" in text:
            raise ValueError("the seed fabricates a staff jurisdiction")
        if manifest.get("source_rows_total") != 118822 or manifest.get("source_rows_loaded") != 118821 or manifest.get("excluded_rows") != {"alembic_version":1}:
            raise ValueError("source row reconciliation is incomplete")
        if manifest.get("employee_department_links") != 126 or manifest.get("employee_designation_links") != 126:
            raise ValueError("employee department or designation reconciliation is incomplete")
        address_meta = manifest.get("address_mapping", {})
        if address_meta.get("mapped") != len(staged["user_addresses"][1]) or address_meta.get("unmapped") != manifest.get("unmapped_structured_personal_addresses"):
            raise ValueError("structured address mapping totals differ from the manifest")
        total = sum(counts.values()) + sum(extra_counts.values())
        print(f"Private consolidated seed verified: {total} rows, {len(expected_stages)} staged tables, SHA-256 {digest}; record values suppressed.")
        return 0
    except (OSError, UnicodeError, ValueError, KeyError, TypeError, json.JSONDecodeError) as exc:
        print(f"Consolidated seed verification failed: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
