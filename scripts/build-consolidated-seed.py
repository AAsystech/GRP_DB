"""Build the local consolidated seed from the owner-provided legacy export.

The input and output contain personal and business data. This tool prints only
aggregate verification results; neither file may be committed or shared.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import sys
import unicodedata
from collections import Counter
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
SEED_DIR = ROOT / "seed"
EXPECTED_COUNTS = {
    "countries": 2, "users": 352, "ai_requests": 10, "ai_extractions": 5,
    "alembic_version": 1, "departments": 7, "emp_dept_map": 126,
    "emp_roles": 17, "emp_roles_map": 126, "escalation_rules": 0,
    "issue_categories": 19, "org_units": 118133, "tickets": 5,
    "field_visits": 0, "routing_rules": 0, "sys_user_roles": 5,
    "ticket_assignments": 5, "ticket_attachments": 0, "ticket_comments": 0,
    "ticket_status_history": 5, "user_type": 4, "work_orders": 0,
}
TABLE_ORDER = [
    "countries", "departments", "emp_roles", "issue_categories", "org_units",
    "sys_user_roles", "user_type", "users", "emp_dept_map", "emp_roles_map",
    "ai_requests", "ai_extractions", "tickets", "ticket_assignments",
    "ticket_status_history",
]
SOURCE_TYPE_TO_CURRENT = {
    "citizen": "1", "govt_emp": "2", "system_user": "3", "vendor": "4",
    "1": "1", "2": "2", "3": "3", "4": "4",
}
CASTS = {
    "countries": {"country_id":"bigint","country_code":"varchar(3)","country_name":"varchar(100)","phone_code":"varchar(10)","currency_code":"varchar(3)","is_service_country":"boolean","is_active":"boolean","created_at":"timestamp"},
    "departments": {"department_id":"bigint","dept_code":"varchar(50)","dept_name":"varchar(150)","is_active":"boolean"},
    "emp_roles": {"role_id":"bigint","role_name":"varchar(60)"},
    "issue_categories": {"category_id":"bigint","dept_id":"bigint","category_name":"varchar(150)","subcategory_name":"varchar(150)","is_active":"boolean"},
    "org_units": {"org_unit_id":"bigint","org_type":"varchar(30)","org_name":"varchar(150)","org_code":"varchar(50)","parent_org_unit_id":"bigint","latitude":"numeric(10,6)","longitude":"numeric(10,6)","is_active":"boolean","created_at":"timestamp"},
    "sys_user_roles": {"id":"integer","role":"varchar(100)"},
    "user_type": {"user_type_id":"varchar(100)","user_type":"varchar(100)"},
    "users": {"user_id":"bigint","phone":"varchar(30)","email":"varchar(255)","password_hash":"text","is_verified":"boolean","is_active":"boolean","created_at":"timestamp","display_name":"varchar(100)","first_name":"varchar(100)","last_name":"varchar(100)","address_line1":"varchar(255)","address_line2":"varchar(255)","city":"varchar(100)","state":"varchar(100)","postal_code":"varchar(20)","sub_district":"varchar(100)","district":"varchar(100)","local_body":"varchar(100)","user_type":"varchar(100)","country_id":"bigint"},
    "emp_dept_map": {"user_id":"bigint","department_id":"bigint","is_primary":"boolean"},
    "emp_roles_map": {"user_id":"bigint","role_id":"bigint"},
    "ai_requests": {"ai_request_id":"bigint","created_by_user_id":"bigint","source_channel":"varchar(30)","input_language":"varchar(30)","input_mode":"varchar(20)","raw_text":"text","translated_text":"text","audio_url":"text","created_at":"timestamp"},
    "ai_extractions": {"extraction_id":"bigint","ai_request_id":"bigint","model_name":"varchar(100)","prompt_version":"varchar(50)","extracted_json":"jsonb","confidence":"numeric(5,2)","validation_errors":"jsonb","created_at":"timestamp"},
    "tickets": {"ticket_id":"bigint","ticket_number":"varchar(40)","created_by_user_id":"bigint","org_unit_id":"bigint","address_text":"text","ward_no":"varchar(30)","landmark":"varchar(200)","latitude":"numeric(10,6)","longitude":"numeric(10,6)","department_id":"bigint","category_id":"bigint","priority":"varchar(15)","title":"varchar(200)","description":"text","source_channel":"varchar(30)","current_status":"varchar(30)","reopened_count":"integer","sla_due_at":"timestamp","resolved_at":"timestamp","closed_at":"timestamp","ai_confidence":"numeric(5,2)","ai_used":"boolean","created_at":"timestamp","updated_at":"timestamp"},
    "ticket_assignments": {"assignment_id":"bigint","ticket_id":"bigint","assigned_to_user_id":"bigint","assigned_to_org_unit_id":"bigint","assigned_dept_id":"bigint","assigned_role":"varchar(60)","assigned_by_user_id":"bigint","assigned_at":"timestamp","unassigned_at":"timestamp","assignment_type":"varchar(30)"},
    "ticket_status_history": {"status_hist_id":"bigint","ticket_id":"bigint","old_status":"varchar(30)","new_status":"varchar(30)","changed_by":"bigint","change_reason":"text","changed_at":"timestamp"},
    "legacy_identity": {"user_id":"bigint","source_is_active":"boolean","source_is_verified":"boolean","source_fingerprint":"varchar(64)"},
    "user_addresses": {"user_id":"bigint","country_id":"bigint","state_org_unit_id":"bigint","district_org_unit_id":"bigint","sub_district_org_unit_id":"bigint","local_body_org_unit_id":"bigint","city_org_unit_id":"bigint","address_line1":"varchar(255)","address_line2":"varchar(255)","postal_code":"varchar(20)"},
}
PK = {
    "countries": ("country_id",), "departments": ("department_id",),
    "emp_roles": ("role_id",), "issue_categories": ("category_id",),
    "org_units": ("org_unit_id",), "sys_user_roles": ("id",),
    "user_type": ("user_type_id",), "users": ("user_id",),
    "emp_dept_map": ("user_id", "department_id"),
    "emp_roles_map": ("user_id", "role_id"),
    "ai_requests": ("ai_request_id",), "ai_extractions": ("extraction_id",),
    "tickets": ("ticket_id",), "ticket_assignments": ("assignment_id",),
    "ticket_status_history": ("status_hist_id",),
}


def pg_unescape(value: str) -> str | None:
    if value == r"\N":
        return None
    out: list[str] = []
    i = 0
    escapes = {"b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t", "v": "\v", "\\": "\\"}
    while i < len(value):
        if value[i] != "\\":
            out.append(value[i])
            i += 1
            continue
        i += 1
        if i >= len(value):
            raise ValueError("incomplete PostgreSQL COPY escape")
        ch = value[i]
        if ch in escapes:
            out.append(escapes[ch])
            i += 1
        elif ch == "x" and i + 2 < len(value) and re.fullmatch(r"[0-9A-Fa-f]{2}", value[i + 1:i + 3]):
            out.append(chr(int(value[i + 1:i + 3], 16)))
            i += 3
        elif ch in "01234567":
            match = re.match(r"[0-7]{1,3}", value[i:])
            assert match
            out.append(chr(int(match.group(0), 8)))
            i += len(match.group(0))
        else:
            # PostgreSQL accepts backslash quoting of any other character.
            out.append(ch)
            i += 1
    return "".join(out)


def pg_escape(value: str | None) -> str:
    if value is None:
        return r"\N"
    return (value.replace("\\", "\\\\").replace("\b", "\\b").replace("\f", "\\f")
            .replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")
            .replace("\v", "\\v"))


def read_dump(path: Path) -> dict[str, list[dict[str, str | None]]]:
    if not path.is_file() or path.is_symlink():
        raise ValueError("Protected source dump is missing or is not a regular file.")
    text = path.read_text(encoding="utf-8")
    tables: dict[str, list[dict[str, str | None]]] = {}
    pattern = re.compile(r"^COPY grp\.([a-z_]+) \((.*?)\) FROM stdin\s*;?$", re.M)
    for match in pattern.finditer(text):
        table = match.group(1)
        columns = match.group(2).split(", ")
        end = text.find("\n\\.\n", match.end())
        if end < 0:
            raise ValueError("A PostgreSQL COPY section is incomplete.")
        block = text[match.end() + 1:end].rstrip("\n")
        rows: list[dict[str, str | None]] = []
        for line in block.split("\n") if block else []:
            fields = line.split("\t")
            if len(fields) != len(columns):
                raise ValueError("A PostgreSQL COPY row has an unexpected field count.")
            rows.append(dict(zip(columns, (pg_unescape(value) for value in fields))))
        tables[table] = rows
    if set(tables) != set(EXPECTED_COUNTS):
        raise ValueError("The source dump table set differs from the approved inventory.")
    if {name: len(rows) for name, rows in tables.items()} != EXPECTED_COUNTS:
        raise ValueError("The source dump row counts differ from the approved inventory.")
    return tables


def require(value: str | None, label: str) -> str:
    if value is None:
        raise ValueError(f"A required source field is missing ({label}).")
    return value


def assert_unique(rows: list[dict[str, str | None]], columns: tuple[str, ...], label: str) -> None:
    keys = [tuple(row[column] for column in columns) for row in rows]
    if len(keys) != len(set(keys)):
        raise ValueError(f"The source contains duplicate {label} keys.")


def verify_source(tables: dict[str, list[dict[str, str | None]]]) -> dict[str, Any]:
    for table, columns in PK.items():
        assert_unique(tables[table], columns, table)
    users = tables["users"]
    user_ids = {require(row["user_id"], "user id") for row in users}
    country_ids = {require(row["country_id"], "country id") for row in tables["countries"]}
    dept_ids = {require(row["department_id"], "department id") for row in tables["departments"]}
    role_ids = {require(row["role_id"], "designation id") for row in tables["emp_roles"]}
    org_ids = {require(row["org_unit_id"], "organization id") for row in tables["org_units"]}
    category_ids = {require(row["category_id"], "category id") for row in tables["issue_categories"]}
    request_ids = {require(row["ai_request_id"], "AI request id") for row in tables["ai_requests"]}
    ticket_ids = {require(row["ticket_id"], "ticket id") for row in tables["tickets"]}
    if any(row["country_id"] not in country_ids for row in users):
        raise ValueError("A source user references a missing country.")
    org_by_id = {require(row["org_unit_id"], "organization id"): row for row in tables["org_units"]}
    if any(row["parent_org_unit_id"] is not None and row["parent_org_unit_id"] not in org_ids
           for row in tables["org_units"]):
        raise ValueError("An organizational parent reference is missing.")
    if any(row["dept_id"] not in dept_ids for row in tables["issue_categories"]):
        raise ValueError("A category references a missing department.")
    for table, target, key in (("emp_dept_map", user_ids, "user_id"),
                               ("emp_roles_map", user_ids, "user_id"),
                               ("ai_requests", user_ids, "created_by_user_id"),
                               ("tickets", user_ids, "created_by_user_id"),
                               ("ticket_assignments", ticket_ids, "ticket_id"),
                               ("ticket_status_history", ticket_ids, "ticket_id")):
        if any(row[key] is not None and row[key] not in target for row in tables[table]):
            raise ValueError(f"A source {table} relationship references a missing record.")
    if any(row["department_id"] not in dept_ids for row in tables["emp_dept_map"]):
        raise ValueError("An employee department relationship references missing data.")
    if any(row["role_id"] not in role_ids for row in tables["emp_roles_map"]):
        raise ValueError("An employee designation relationship references missing data.")
    if any(row["org_unit_id"] is not None and row["org_unit_id"] not in org_ids for row in tables["tickets"]):
        raise ValueError("A grievance references a missing organizational unit.")
    if any(row["category_id"] is not None and row["category_id"] not in category_ids for row in tables["tickets"]):
        raise ValueError("A grievance references a missing issue category.")
    if any(row["created_by_user_id"] is not None and row["created_by_user_id"] not in user_ids for row in tables["ai_requests"]):
        raise ValueError("An AI request references a missing user.")
    if any(row["ai_request_id"] is not None and row["ai_request_id"] not in request_ids for row in tables["ai_extractions"]):
        raise ValueError("An AI extraction references a missing request.")
    for row in tables["ticket_assignments"]:
        for key, target in (("assigned_to_user_id", user_ids), ("assigned_by_user_id", user_ids),
                            ("assigned_to_org_unit_id", org_ids), ("assigned_dept_id", dept_ids)):
            if row[key] is not None and row[key] not in target:
                raise ValueError("A ticket assignment references missing source data.")
    if any(row["changed_by"] is not None and row["changed_by"] not in user_ids
           for row in tables["ticket_status_history"]):
        raise ValueError("A ticket history event references a missing user.")

    source_type_to_current = {
        "citizen": "1", "govt_emp": "2", "system_user": "3", "vendor": "4",
        "1": "1", "2": "2", "3": "3", "4": "4",
    }
    normalized_types: Counter[str] = Counter()
    for row in users:
        value = require(row["user_type"], "user type").strip().casefold()
        if value not in source_type_to_current:
            raise ValueError("A source user has an unknown user type.")
        normalized_types[source_type_to_current[value]] += 1
    if normalized_types != Counter({"1": 226, "2": 126}):
        raise ValueError("The source user-type distribution differs from the approved dataset.")

    employee_ids = {row["user_id"] for row in users if source_type_to_current[require(row["user_type"], "user type").strip().casefold()] == "2"}
    department_counts = Counter(row["user_id"] for row in tables["emp_dept_map"])
    designation_counts = Counter(row["user_id"] for row in tables["emp_roles_map"])
    if set(department_counts) != employee_ids or set(designation_counts) != employee_ids:
        raise ValueError("Employee relationship coverage differs from the source identities.")
    if any(count != 1 for count in designation_counts.values()):
        raise ValueError("The current single-designation profile cannot represent source designation multiplicity.")
    if len(tables["emp_dept_map"]) != 126 or len(tables["emp_roles_map"]) != 126:
        raise ValueError("Employee relationship counts differ from the approved dataset.")
    state_roots = [row for row in tables["org_units"]
                   if row["org_type"] == "STATE" and row["parent_org_unit_id"] is None]
    if len(state_roots) != 1:
        raise ValueError("The development jurisdiction fixture requires exactly one source state root.")

    codes = Counter(row["org_code"] for row in tables["org_units"] if row["org_code"] is not None)
    duplicate_contact_values = 0
    for field in ("phone", "email"):
        values = [row[field].strip().casefold() for row in users if row[field] and row[field].strip()]
        duplicate_contact_values += len(values) - len(set(values))
    return {
        "source_row_counts": EXPECTED_COUNTS,
        "source_rows_total": sum(EXPECTED_COUNTS.values()),
        "source_rows_loaded": sum(EXPECTED_COUNTS.values()) - EXPECTED_COUNTS["alembic_version"],
        "excluded_rows": {"alembic_version": 1},
        "normalized_user_type_counts": dict(sorted(normalized_types.items())),
        "employee_department_links": len(tables["emp_dept_map"]),
        "employee_designation_links": len(tables["emp_roles_map"]),
        "employee_unique_department_links": len(department_counts),
        "employee_unique_designation_links": len(designation_counts),
        "org_unit_ids": len(org_ids),
        "org_unit_duplicate_code_groups": sum(1 for count in codes.values() if count > 1),
        "source_contact_duplicate_values": duplicate_contact_values,
    }


def transform(tables: dict[str, list[dict[str, str | None]]]) -> dict[str, list[dict[str, str | None]]]:
    """Retain valid source business fields and map only identity types/status safely."""
    result = {table: [dict(row) for row in tables[table]] for table in TABLE_ORDER}
    for row in result["users"]:
        value = require(row["user_type"], "user type").strip().casefold()
        if value not in SOURCE_TYPE_TO_CURRENT:
            raise ValueError("A source user has an unknown user type.")
        row["user_type"] = SOURCE_TYPE_TO_CURRENT[value]
        # Legacy flags are captured in the protected reconciliation map. They do
        # not verify current contacts or activate application access.
        row["is_verified"] = "f"
        row["is_active"] = "f"
    return result


def normalized_name(value: str | None) -> str:
    return " ".join(unicodedata.normalize("NFKC", value or "").casefold().split())


def address_rows(tables: dict[str, list[dict[str, str | None]]]) -> tuple[list[dict[str, str | None]], dict[str, int]]:
    """Map only unique exact address paths; unresolved addresses remain in users."""
    units = {require(row["org_unit_id"], "org unit id"): row for row in tables["org_units"]}
    by_name: dict[tuple[str, str], list[dict[str, str | None]]] = {}
    for row in tables["org_units"]:
        if row["is_active"] == "t" and row["org_name"] and row["org_name"].strip():
            by_name.setdefault((require(row["org_type"], "org type"), normalized_name(row["org_name"])), []).append(row)

    def ancestor(ancestor_id: str, descendant_id: str) -> bool:
        current: str | None = descendant_id
        visited: set[str] = set()
        while current is not None and current in units and current not in visited:
            if current == ancestor_id:
                return True
            visited.add(current)
            current = units[current]["parent_org_unit_id"]
        return False

    def matches(kind: str, name: str | None, predicate: Any = None) -> list[dict[str, str | None]]:
        rows = by_name.get((kind, normalized_name(name)), [])
        return [row for row in rows if predicate is None or predicate(row)]

    mapped: list[dict[str, str | None]] = []
    skipped = {"citizen": 0, "govt_emp": 0, "other": 0}
    for user in tables["users"]:
        state = matches("STATE", user["state"])
        state = state if len(state) == 1 else []
        district = matches("DISTRICT", user["district"], lambda row: bool(state) and ancestor(state[0]["org_unit_id"], row["org_unit_id"]))
        district = district if len(district) == 1 else []
        subdistrict = matches("SUB_DISTRICT", user["sub_district"], lambda row: bool(district) and ancestor(district[0]["org_unit_id"], row["org_unit_id"]))
        subdistrict = subdistrict if len(subdistrict) == 1 else []
        local_body = matches("LOCAL_BODY", user["local_body"], lambda row: bool(subdistrict) and ancestor(subdistrict[0]["org_unit_id"], row["org_unit_id"]))
        local_body = local_body if len(local_body) == 1 else []
        settlement: list[dict[str, str | None]] = []
        for kind in ("CITY", "VILLAGE"):
            settlement.extend(matches(kind, user["city"], lambda row: bool(subdistrict)
                and ancestor(subdistrict[0]["org_unit_id"], row["org_unit_id"])
                and (kind != "VILLAGE" or (bool(local_body) and ancestor(local_body[0]["org_unit_id"], row["org_unit_id"])))))
        settlement = settlement if len(settlement) == 1 else []
        if not all((state, district, subdistrict, local_body, settlement)):
            source_type = (user["user_type"] or "").strip().casefold()
            bucket = "citizen" if source_type in {"citizen", "1"} else "govt_emp" if source_type in {"govt_emp", "2"} else "other"
            skipped[bucket] += 1
            continue
        mapped.append({
            "user_id": user["user_id"], "country_id": user["country_id"],
            "state_org_unit_id": state[0]["org_unit_id"], "district_org_unit_id": district[0]["org_unit_id"],
            "sub_district_org_unit_id": subdistrict[0]["org_unit_id"], "local_body_org_unit_id": local_body[0]["org_unit_id"],
            "city_org_unit_id": settlement[0]["org_unit_id"], "address_line1": user["address_line1"],
            "address_line2": user["address_line2"], "postal_code": user["postal_code"],
        })
    return mapped, skipped


def legacy_identity_rows(source_users: list[dict[str, str | None]]) -> list[dict[str, str | None]]:
    rows = []
    for user in source_users:
        payload = json.dumps(user, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
        rows.append({"user_id": user["user_id"], "source_is_active": user["is_active"],
                     "source_is_verified": user["is_verified"], "source_fingerprint": hashlib.sha256(payload).hexdigest()})
    return rows


def content_hash(rows: list[dict[str, str | None]]) -> str:
    columns = list(rows[0]) if rows else []
    values = [[row[column] for column in columns] for row in rows]
    payload = json.dumps({"columns": columns, "rows": values}, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def copy_sql(table: str, rows: list[dict[str, str | None]]) -> str:
    columns = list(rows[0]) if rows else []
    if not columns:
        return ""
    lines = [f"CREATE TEMP TABLE stg_{table} (" + ",".join(f'"{column}" {CASTS[table][column]}' for column in columns) + ") ON COMMIT DROP;",
             f"COPY stg_{table} ({','.join(chr(34)+column+chr(34) for column in columns)}) FROM STDIN;"]
    lines.extend("\t".join(pg_escape(row[column]) for column in columns) for row in rows)
    lines.append(r"\.")
    return "\n".join(lines)


def row_values_sql(stage_alias: str, columns: list[str], casts: dict[str, str] | None = None) -> str:
    casts = casts or {}
    return ",".join(f"{stage_alias}.\"{column}\"::{casts[column]}" if column in casts
                     else f"{stage_alias}.\"{column}\"" for column in columns)


def merge_sql(table: str, source_rows: list[dict[str, str | None]]) -> str:
    columns = list(source_rows[0]) if source_rows else []
    if not columns:
        return ""
    pk = list(PK[table])
    col_target = ",".join(f'"{column}"' for column in columns)
    equality = " AND ".join(f't."{column}" IS NOT DISTINCT FROM s."{column}"' for column in columns)
    conflict = " AND ".join(f't."{key}"=s."{key}"' for key in pk)
    return f"""
DO $seed_check$
BEGIN
  IF EXISTS (SELECT 1 FROM grp.{table} t JOIN stg_{table} s ON {conflict} WHERE NOT ({equality})) THEN
    RAISE EXCEPTION 'consolidated seed conflicts with existing {table} records';
  END IF;
END;
$seed_check$;
INSERT INTO grp.{table} ({col_target}) OVERRIDING SYSTEM VALUE
SELECT {row_values_sql('s', columns, CASTS[table])} FROM stg_{table} s
ON CONFLICT DO NOTHING;
""".strip()


def build_sql(clean: dict[str, list[dict[str, str | None]]], provenance: dict[str, Any],
              legacy_rows: list[dict[str, str | None]], addresses: list[dict[str, str | None]]) -> str:
    chunks = [
        "\\set ON_ERROR_STOP on",
        "-- Private local FixZup seed v2; contains owner-supplied legacy business and personal data.",
        "-- Apply only via scripts/local-db.ps1 after Liquibase. This file uses psql COPY input.",
        "BEGIN;",
        "SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000016',true);",
        "DO $seed_guard$ BEGIN IF (current_database()<>'grp_dev' AND current_database() !~ '^grp_seed_test_[0-9a-f]{12}$' AND current_database() !~ '^grp_upgrade_test_[0-9a-f]{10}$') OR inet_server_addr() IS NOT NULL THEN RAISE EXCEPTION 'development seed requires an approved local database socket'; END IF; END $seed_guard$;",
    ]
    for table in TABLE_ORDER:
        chunks.append(copy_sql(table, clean[table]))
    chunks.append(copy_sql("legacy_identity", legacy_rows))
    if addresses:
        chunks.append(copy_sql("user_addresses", addresses))
    for table in TABLE_ORDER:
        chunks.append(merge_sql(table, clean[table]))
    chunks.append(r"""
DO $seed_geo_root_check$
BEGIN
  IF EXISTS (SELECT 1 FROM grp.geo_areas g JOIN grp.countries c USING(country_id)
    WHERE g.country_id=1 AND g.source_name='owner-countries-initial'
      AND ROW(g.area_kind,g.official_code,g.name_en,g.is_active)
        IS DISTINCT FROM ROW('COUNTRY',c.country_code,c.country_name,c.is_active)) THEN
    RAISE EXCEPTION 'consolidated seed conflicts with existing country geography';
  END IF;
END;
$seed_geo_root_check$;
INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version,is_active)
SELECT country_id,NULL,'COUNTRY',country_code,country_name,'owner-countries-initial','2026-12-16',is_active
  FROM grp.countries WHERE country_id=1
  AND NOT EXISTS (SELECT 1 FROM grp.geo_areas g WHERE g.country_id=1 AND g.source_name='owner-countries-initial');
CREATE TEMP TABLE seed_geography_map(org_unit_id bigint PRIMARY KEY,area_id bigint NOT NULL UNIQUE) ON COMMIT DROP;
INSERT INTO seed_geography_map(org_unit_id,area_id)
SELECT source_org_unit_id,area_id FROM grp.geo_areas
 WHERE source_name='owner-org-units-initial' AND source_org_unit_id IS NOT NULL;
INSERT INTO seed_geography_map(org_unit_id,area_id)
SELECT o.org_unit_id,nextval('grp.geo_areas_area_id_seq') FROM grp.org_units o
 WHERE NOT EXISTS (SELECT 1 FROM seed_geography_map m WHERE m.org_unit_id=o.org_unit_id)
 ORDER BY o.org_unit_id;
DO $seed_geo_conflicts$
BEGIN
  IF EXISTS (SELECT 1 FROM grp.geo_areas g
    JOIN seed_geography_map m ON m.org_unit_id=g.source_org_unit_id
    JOIN grp.org_units o ON o.org_unit_id=m.org_unit_id
    LEFT JOIN seed_geography_map pm ON pm.org_unit_id=o.parent_org_unit_id
    LEFT JOIN grp.geo_areas country_root ON country_root.country_id=1 AND country_root.source_name='owner-countries-initial'
    WHERE g.source_name='owner-org-units-initial'
      AND ROW(g.area_kind,g.official_code,g.name_en,g.is_active,g.parent_area_id)
       IS DISTINCT FROM ROW(o.org_type,o.org_code,coalesce(o.org_name,''),coalesce(o.is_active,false),coalesce(pm.area_id,country_root.area_id))) THEN
    RAISE EXCEPTION 'consolidated seed conflicts with existing geographic mapping';
  END IF;
END;
$seed_geo_conflicts$;
-- The integrity trigger's cached parent lookup must use the parent indexes
-- while this transaction grows the 118k-row hierarchy.
SELECT set_config('enable_seqscan','off',true);
INSERT INTO grp.geo_areas(area_id,country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version,is_active,source_org_unit_id)
OVERRIDING SYSTEM VALUE
SELECT m.area_id,1,coalesce(pm.area_id,root.area_id),o.org_type,o.org_code,coalesce(o.org_name,''),
       'owner-org-units-initial','2026-12-16',coalesce(o.is_active,false),o.org_unit_id
  FROM grp.org_units o JOIN seed_geography_map m ON m.org_unit_id=o.org_unit_id
  LEFT JOIN seed_geography_map pm ON pm.org_unit_id=o.parent_org_unit_id
  JOIN grp.geo_areas root ON root.country_id=1 AND root.source_name='owner-countries-initial'
 WHERE NOT EXISTS (SELECT 1 FROM grp.geo_areas g WHERE g.source_org_unit_id=o.org_unit_id)
 ORDER BY o.org_unit_id;
-- Switch back to cost-based plans for the set-based full-dataset reconciliation.
ANALYZE grp.geo_areas;
SELECT set_config('enable_seqscan','on',true);
DO $seed_geo_complete$
BEGIN
  IF (SELECT count(*) FROM grp.geo_areas WHERE source_name='owner-org-units-initial') < 118133
     OR EXISTS (SELECT 1 FROM grp.org_units o JOIN seed_geography_map m USING(org_unit_id)
       JOIN grp.geo_areas g ON g.area_id=m.area_id
       LEFT JOIN seed_geography_map pm ON pm.org_unit_id=o.parent_org_unit_id
       LEFT JOIN grp.geo_areas root ON root.country_id=1 AND root.source_name='owner-countries-initial'
       WHERE g.source_org_unit_id IS DISTINCT FROM o.org_unit_id
          OR g.parent_area_id IS DISTINCT FROM coalesce(pm.area_id,root.area_id)) THEN
    RAISE EXCEPTION 'consolidated seed geographic relationship reconciliation failed';
  END IF;
END;
$seed_geo_complete$;
SELECT setval('grp.geo_areas_area_id_seq',GREATEST((SELECT max(area_id) FROM grp.geo_areas),(SELECT last_value FROM grp.geo_areas_area_id_seq)),true);
""")
    chunks.append(r"""
DO $seed_employee_reconcile$
BEGIN
  IF (SELECT count(*) FROM grp.users WHERE user_id IN (SELECT user_id FROM stg_emp_dept_map)) <> 126
     OR EXISTS (SELECT 1 FROM grp.users u JOIN stg_users s USING(user_id)
       WHERE u.account_state<>'PENDING' OR u.is_active IS DISTINCT FROM false OR u.is_verified IS DISTINCT FROM false)
     OR EXISTS (SELECT 1 FROM grp.user_contacts c JOIN stg_users s USING(user_id))
     OR EXISTS (SELECT 1 FROM grp.user_application_role_grants g JOIN stg_users s USING(user_id) WHERE g.revoked_at IS NULL)
     OR EXISTS (SELECT 1 FROM grp.system_role_grants g JOIN stg_users s USING(user_id) WHERE g.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'seed identity security precondition failed';
  END IF;
  IF (SELECT count(*) FROM grp.emp_roles_map WHERE user_id IN (SELECT user_id FROM stg_emp_roles_map))<>126 THEN
    RAISE EXCEPTION 'source staff or geographic reconciliation is incomplete';
  END IF;
  INSERT INTO grp.staff_profiles(user_id,employee_number,designation,employment_status,designation_role_id)
  SELECT e.user_id,NULL,r.role_name,'PENDING',r.role_id
    FROM stg_emp_roles_map e JOIN grp.emp_roles r ON r.role_id=e.role_id
    JOIN grp.users u ON u.user_id=e.user_id AND u.user_type='2'
   WHERE NOT EXISTS (SELECT 1 FROM grp.staff_profiles p WHERE p.user_id=e.user_id);
  IF EXISTS (SELECT 1 FROM stg_emp_roles_map e JOIN grp.staff_profiles p ON p.user_id=e.user_id
       JOIN grp.emp_roles r ON r.role_id=e.role_id
      WHERE p.designation IS DISTINCT FROM r.role_name OR p.designation_role_id IS DISTINCT FROM r.role_id
        OR p.employment_status<>'PENDING') THEN
    RAISE EXCEPTION 'seed staff profile conflicts with existing staff data';
  END IF;
  INSERT INTO grp.staff_department_memberships(user_id,department_id,is_primary,starts_at)
  SELECT m.user_id,m.department_id,m.is_primary,now()
    FROM stg_emp_dept_map m
   WHERE NOT EXISTS (SELECT 1 FROM grp.staff_department_memberships x
       WHERE x.user_id=m.user_id AND x.department_id=m.department_id AND x.ends_at IS NULL);
  IF EXISTS (SELECT 1 FROM stg_emp_dept_map m JOIN grp.staff_department_memberships x
       ON x.user_id=m.user_id AND x.department_id=m.department_id AND x.ends_at IS NULL
      WHERE x.is_primary IS DISTINCT FROM m.is_primary) THEN
    RAISE EXCEPTION 'seed department membership conflicts with existing staff data';
  END IF;
  IF EXISTS (SELECT 1 FROM grp.staff_jurisdictions j JOIN grp.staff_department_memberships m USING(membership_id)
       JOIN stg_emp_dept_map s ON s.user_id=m.user_id AND s.department_id=m.department_id WHERE j.is_synthetic IS TRUE)
     OR EXISTS (SELECT 1 FROM grp.staff_reporting_lines r
      WHERE r.subordinate_id IN (SELECT user_id FROM stg_emp_dept_map)
         OR r.supervisor_id IN (SELECT user_id FROM stg_emp_dept_map)) THEN
    RAISE EXCEPTION 'seed must not fabricate staff jurisdictions or reporting relationships';
  END IF;
  IF EXISTS (SELECT 1 FROM grp.legacy_source_user_map l JOIN stg_legacy_identity s ON s.user_id=l.source_user_id
      WHERE l.source_system='neon-dev-legacy' AND ROW(l.local_user_id,l.source_is_active,l.source_is_verified,l.source_fingerprint)
        IS DISTINCT FROM ROW(s.user_id,s.source_is_active,s.source_is_verified,decode(s.source_fingerprint,'hex'))) THEN
    RAISE EXCEPTION 'legacy source identity conflicts with existing reconciliation data';
  END IF;
  INSERT INTO grp.legacy_source_user_map(source_system,source_user_id,local_user_id,source_is_active,source_is_verified,source_fingerprint)
  SELECT 'neon-dev-legacy',s.user_id,s.user_id,s.source_is_active,s.source_is_verified,decode(s.source_fingerprint,'hex')
    FROM stg_legacy_identity s WHERE NOT EXISTS (SELECT 1 FROM grp.legacy_source_user_map l
      WHERE l.source_system='neon-dev-legacy' AND l.source_user_id=s.user_id);
  IF EXISTS (SELECT 1 FROM grp.user_addresses a JOIN stg_user_addresses s USING(user_id)
       JOIN grp.geo_areas st ON st.source_org_unit_id=s.state_org_unit_id
       JOIN grp.geo_areas di ON di.source_org_unit_id=s.district_org_unit_id
       JOIN grp.geo_areas su ON su.source_org_unit_id=s.sub_district_org_unit_id
       JOIN grp.geo_areas lb ON lb.source_org_unit_id=s.local_body_org_unit_id
       JOIN grp.geo_areas ci ON ci.source_org_unit_id=s.city_org_unit_id
      WHERE a.valid_to IS NULL AND ROW(a.country_id,a.state_area_id,a.district_area_id,a.sub_district_area_id,
        a.local_body_area_id,a.city_area_id,a.address_line1,a.address_line2,a.postal_code)
       IS DISTINCT FROM ROW(s.country_id,st.area_id,di.area_id,su.area_id,lb.area_id,ci.area_id,
        s.address_line1,s.address_line2,s.postal_code)) THEN
    RAISE EXCEPTION 'legacy address conflicts with existing structured address';
  END IF;
  INSERT INTO grp.user_addresses(user_id,country_id,state_area_id,district_area_id,sub_district_area_id,
    local_body_area_id,city_area_id,address_line1,address_line2,postal_code)
  SELECT s.user_id,s.country_id,st.area_id,di.area_id,su.area_id,lb.area_id,ci.area_id,
    s.address_line1,s.address_line2,s.postal_code FROM stg_user_addresses s
    JOIN grp.geo_areas st ON st.source_org_unit_id=s.state_org_unit_id
    JOIN grp.geo_areas di ON di.source_org_unit_id=s.district_org_unit_id
    JOIN grp.geo_areas su ON su.source_org_unit_id=s.sub_district_org_unit_id
    JOIN grp.geo_areas lb ON lb.source_org_unit_id=s.local_body_org_unit_id
    JOIN grp.geo_areas ci ON ci.source_org_unit_id=s.city_org_unit_id
   WHERE NOT EXISTS (SELECT 1 FROM grp.user_addresses a WHERE a.user_id=s.user_id AND a.valid_to IS NULL);
  IF EXISTS (SELECT 1 FROM grp.staff_jurisdictions j JOIN grp.staff_department_memberships m USING(membership_id)
       JOIN stg_emp_dept_map s ON s.user_id=m.user_id AND s.department_id=m.department_id WHERE j.ends_at IS NULL)
     OR EXISTS (SELECT 1 FROM grp.user_application_role_grants g JOIN stg_users s USING(user_id) WHERE g.revoked_at IS NULL)
     OR EXISTS (SELECT 1 FROM grp.system_role_grants g JOIN stg_users s USING(user_id) WHERE g.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'seed must not create staff jurisdiction or authorization grants';
  END IF;
  IF (SELECT count(*) FROM grp.user_addresses WHERE user_id IN (SELECT user_id FROM stg_user_addresses) AND valid_to IS NULL)
      <> (SELECT count(*) FROM stg_user_addresses) THEN
    RAISE EXCEPTION 'legacy structured address reconciliation is incomplete';
  END IF;
  IF (SELECT count(*) FROM grp.legacy_source_user_map WHERE source_system='neon-dev-legacy') <> 352 THEN
    RAISE EXCEPTION 'legacy identity reconciliation is incomplete';
  END IF;
END;
$seed_employee_reconcile$;
""")
    # Explicit-ID inserts must never move a sequence backwards.  Preserve the
    # source dump's next-id safety values and any higher local runtime value.
    source_sequence_values = {
        "ai_extractions_extraction_id_seq": 13, "ai_requests_ai_request_id_seq": 28,
        "countries_country_id_seq": 2, "departments_department_id_seq": 5,
        "escalation_rules_escalation_rule_id_seq": 1, "field_visits_visit_id_seq": 1,
        "issue_categories_category_id_seq": 1, "org_units_org_unit_id_seq": 118133,
        "routing_rules_rule_id_seq": 1, "sys_user_roles_id_seq": 1,
        "ticket_assignments_assignment_id_seq": 11,
        "ticket_attachments_attachment_id_seq": 1, "ticket_comments_comment_id_seq": 1,
        "ticket_status_history_status_hist_id_seq": 11, "tickets_ticket_id_seq": 11,
        "users_user_id_seq": 81343, "work_orders_work_order_id_seq": 1,
    }
    seq_to_table_column = {
        "ai_extractions_extraction_id_seq": ("ai_extractions", "extraction_id"),
        "ai_requests_ai_request_id_seq": ("ai_requests", "ai_request_id"),
        "countries_country_id_seq": ("countries", "country_id"),
        "departments_department_id_seq": ("departments", "department_id"),
        "roles_role_id_seq": ("emp_roles", "role_id"),
        "issue_categories_category_id_seq": ("issue_categories", "category_id"),
        "org_units_org_unit_id_seq": ("org_units", "org_unit_id"),
        "sys_user_roles_id_seq": ("sys_user_roles", "id"),
        "ticket_assignments_assignment_id_seq": ("ticket_assignments", "assignment_id"),
        "ticket_status_history_status_hist_id_seq": ("ticket_status_history", "status_hist_id"),
        "tickets_ticket_id_seq": ("tickets", "ticket_id"),
        "users_user_id_seq": ("users", "user_id"),
    }
    for sequence, maximum in source_sequence_values.items():
        if sequence in seq_to_table_column:
            table, column = seq_to_table_column[sequence]
            chunks.append(f"SELECT setval('grp.{sequence}',GREATEST((SELECT last_value FROM grp.{sequence}),{maximum},COALESCE((SELECT max({column}) FROM grp.{table}),1)),true);")
    chunks.append("""
INSERT INTO grp.local_seed_runs(seed_version,sha256,applied_at,source_rows)
VALUES ('grp-dev-seed-v2',decode(:'seed_sha256','hex'),now(),118821)
ON CONFLICT (seed_version) DO NOTHING;
SELECT EXISTS (SELECT 1 FROM grp.local_seed_runs WHERE seed_version='grp-dev-seed-v2'
  AND sha256=decode(:'seed_sha256','hex')) AS seed_hash_matches \\gset
\\if :seed_hash_matches
\\else
  \\echo 'Consolidated seed version was already applied with different content.'
  \\quit 3
\\endif
INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome,metadata)
VALUES(NULL,'LOCAL_SEED_APPLIED','DATABASE_SEED','grp-dev-seed-v1',
  '00000000-0000-4000-8000-000000000016','SUCCESS',
  jsonb_build_object('source_rows',118821,'seed_version','grp-dev-seed-v2','private_source',true));
COMMIT;
""")
    chunks[-1] = chunks[-1].replace("'grp-dev-seed-v1'", "'grp-dev-seed-v2'")
    return "\n\n".join(chunks)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, required=True, help="protected source dump path")
    args = parser.parse_args()
    try:
        tables = read_dump(args.source)
        provenance = verify_source(tables)
        clean = transform(tables)
        legacy_rows = legacy_identity_rows(tables["users"])
        addresses, unmapped_addresses = address_rows(tables)
        sql = build_sql(clean, provenance, legacy_rows, addresses)
        SEED_DIR.mkdir(exist_ok=True)
        output = SEED_DIR / "seed.sql"
        output.write_text(sql, encoding="utf-8", newline="\n")
        digest = hashlib.sha256(output.read_bytes()).hexdigest()
        provenance.update({
            "seed_version": "grp-dev-seed-v2", "seed_file": "seed.sql", "seed_sha256": digest,
            "source_dump_sha256": hashlib.sha256(args.source.read_bytes()).hexdigest(),
            "local_seed_contains_private_owner_data": True,
            "loaded_table_counts": {table: len(rows) for table, rows in clean.items()},
            "loaded_additional_table_counts": {"legacy_source_user_map": len(legacy_rows), "user_addresses": len(addresses)},
            "staged_content_sha256": {**{table: content_hash(rows) for table, rows in clean.items()},
                                      "legacy_identity": content_hash(legacy_rows), "user_addresses": content_hash(addresses)},
            "unmapped_structured_personal_addresses": unmapped_addresses,
            "identity_policy": {
                "source_ids_and_names_contacts_password_hashes_and_textual_addresses": "preserved in grp.users",
                "account_state": "PENDING; legacy activation and verification flags do not authorize sign-in",
                "source_activation_and_verification_flags": "preserved only in protected grp.legacy_source_user_map",
                "contacts": "no verified contact is inferred or inserted; legacy phone and email remain in grp.users",
                "password_hash_access": "source hashes preserved; grp_app has no SELECT permission on users.password_hash",
                "role_grants": "none imported",
            },
            "staff_mapping": {
                "department_links": "all source links mapped to staff_department_memberships",
                "designation_links": "all source links mapped to emp_roles_map and staff_profiles.designation_role_id",
                "employee_number": "source has none; current column made nullable rather than inventing one",
                "official_jurisdictions": "none imported; source has no designated work-office/jurisdiction field",
                "reporting_lines": "none imported; source has no reporting relationships",
                "application_permissions": "none imported; staff profiles remain PENDING",
            },
            "address_mapping": {
                "method": "unique exact normalized name and valid source hierarchy; no ambiguous matches selected",
                "settlement": "CITY or VILLAGE only; village records keep VILLAGE type",
                "mapped": len(addresses),
                "unmapped": unmapped_addresses,
                "unmapped_policy": "original textual address and geographic values remain in grp.users; no missing geography is invented",
            },
            "source_to_current_mapping": {
                "countries": ["grp.countries", "grp.geo_areas country root"],
                "departments": ["grp.departments"], "emp_roles": ["grp.emp_roles", "grp.staff_profiles.designation_role_id"],
                "issue_categories": ["grp.issue_categories"], "org_units": ["grp.org_units", "grp.geo_areas"],
                "sys_user_roles": ["grp.sys_user_roles; no grants"], "user_type": ["grp.users.user_type canonical numeric value"],
                "users": ["grp.users", "grp.legacy_source_user_map", "grp.user_addresses where strict hierarchy is uniquely mappable"],
                "emp_dept_map": ["grp.emp_dept_map", "grp.staff_department_memberships"],
                "emp_roles_map": ["grp.emp_roles_map", "grp.staff_profiles"],
                "ai_requests": ["grp.ai_requests"], "ai_extractions": ["grp.ai_extractions"],
                "tickets": ["grp.tickets"], "ticket_assignments": ["grp.ticket_assignments"],
                "ticket_status_history": ["grp.ticket_status_history"],
                "empty_source_tables": ["escalation_rules", "field_visits", "routing_rules", "ticket_attachments", "ticket_comments", "work_orders; zero rows"],
                "alembic_version": ["excluded migration metadata; Liquibase is authoritative"],
            },
            "authoritative_relationships": {
                "source_designation_snapshot": "grp.emp_roles_map",
                "current_designation": "grp.staff_profiles.designation",
                "source_department_snapshot": "grp.emp_dept_map",
                "current_department_membership": "grp.staff_department_memberships",
                "official_work_jurisdiction": "grp.staff_jurisdictions and grp.department_jurisdictions; no authoritative source assignment supplied",
                "reporting": "grp.staff_reporting_lines; no source reporting relationships supplied",
                "employment_and_availability": "grp.staff_profiles; imported profiles remain PENDING",
                "application_permissions": "grp.user_application_role_grants; seed creates none",
            },
        })
        (SEED_DIR / "manifest.json").write_text(json.dumps(provenance, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"Built private local seed: {sum(len(rows) for rows in clean.values()) + len(legacy_rows) + len(addresses)} rows across {len(clean) + 2} tables; SHA-256 {digest}; no source values emitted.")
        return 0
    except (OSError, UnicodeError, ValueError, KeyError, TypeError) as exc:
        print(f"Seed build failed: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
