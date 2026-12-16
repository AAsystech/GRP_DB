"""Materialize immutable loadData inputs from seed.sql for applied legacy Liquibase history."""
from __future__ import annotations

import csv
import hashlib
import io
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SEED = ROOT / "seed" / "seed.sql"
LEGACY = {
    "countries.csv": ("countries", ("country_id", "country_code", "country_name", "phone_code", "currency_code", "is_service_country", "is_active", "created_at"), 2, "49c450877dc9ee5a43bfd026b5fe5ddff5e343d2ac4aa6bc787f80aa33b3b6e2", "\r\n"),
    "departments.csv": ("departments", ("department_id", "dept_code", "dept_name", "is_active"), 7, "e9d79bede3d3efee2b271ab9cafe1ccee159dc5dc97617fcec50c4ed55f7006c", "\r\n"),
    "emp_roles.csv": ("emp_roles", ("role_id", "role_name"), 17, "708cf7000febe298fa8d80cd5c363f9082bed6b16ca41a1bd82cc45c01458e44", "\r\n"),
    "issue_categories.csv": ("issue_categories", ("category_id", "dept_id", "category_name", "subcategory_name", "is_active"), 19, "b929d573366b892e6e5c8d6c61274cb28c776be852bbbe6e8d7dd5bf13a5f666", "\r\n"),
    "org_units.csv": ("org_units", ("org_unit_id", "org_type", "org_name", "org_code", "parent_org_unit_id", "latitude", "longitude", "is_active", "created_at"), 118133, "7778eb27ecf26ed1623d1433777dd48924fcd610b91c898405da63e5355968c2", "\n"),
    "sys_user_roles.csv": ("sys_user_roles", ("id", "role"), 5, "7ce89fa7ae80c783bade02d2ec82382ce93efe51e85c5164755b462533e0d753", "\r\n"),
    "user_type.csv": ("user_type", ("user_type_id", "user_type"), 4, "ca5e3dd9a37c7017e57dcd366252037aba2d3e91a3e8d470eb10eb46adc94f2d", "\r\n"),
}


def pg_unescape(value: str) -> str | None:
    if value == r"\N":
        return None
    out: list[str] = []
    i = 0
    escapes = {"b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t", "v": "\v", "\\": "\\"}
    while i < len(value):
        if value[i] == "\\" and i + 1 < len(value):
            i += 1
            out.append(escapes.get(value[i], value[i]))
        else:
            out.append(value[i])
        i += 1
    return "".join(out)


def copy_rows(text: str, table: str, columns: tuple[str, ...]) -> list[list[str | None]]:
    expression = re.compile(rf"^COPY stg_{re.escape(table)} \((.*?)\) FROM STDIN;$", re.M)
    match = expression.search(text)
    if not match or tuple(match.group(1).replace('"', '').split(',')) != columns:
        raise ValueError("A historical reference-data staging section is missing or reordered.")
    end = text.find("\n\\.\n", match.end())
    if end < 0:
        raise ValueError("A historical reference-data staging section is incomplete.")
    body = text[match.end() + 1:end].rstrip("\n")
    rows = []
    for line in body.split("\n") if body else []:
        fields = line.split("\t")
        if len(fields) != len(columns):
            raise ValueError("A historical reference-data record has an unexpected width.")
        rows.append([pg_unescape(value) for value in fields])
    return rows


def copy_csv_field(value: str | None) -> str:
    if value is None:
        return ""
    if value == "" or any(char in value for char in ',"\r\n'):
        return '"' + value.replace('"', '""') + '"'
    return value


def main() -> int:
    try:
        text = SEED.read_text(encoding="utf-8")
        for filename, (table, columns, row_count, expected_hash, line_ending) in LEGACY.items():
            rows = copy_rows(text, table, columns)
            if len(rows) != row_count:
                raise ValueError("A historical reference-data row count changed; a new Liquibase migration is required.")
            if filename != "org_units.csv":
                rows.sort(key=lambda row: int(row[0]) if row[0] not in (None, "") else -1)
                if filename == "countries.csv":
                    rows = [[("'" + value if column == "phone_code" and value else value)
                             for column, value in zip(columns, row)] for row in rows]
                rows = [[({"t":"true","f":"false"}.get(value, value)
                          if column in {"is_active","is_service_country"} else value)
                         for column, value in zip(columns, row)] for row in rows]
                stream = io.StringIO(newline="")
                writer = csv.writer(stream, lineterminator=line_ending, quoting=csv.QUOTE_ALL)
                writer.writerow(columns)
                writer.writerows(rows)
                payload = stream.getvalue().encode("utf-8")
            else:
                payload = (",".join(columns) + line_ending + "".join(
                    ",".join(copy_csv_field(value) for value in row) + line_ending for row in rows
                )).encode("utf-8")
            digest = hashlib.sha256(payload).hexdigest()
            if digest != expected_hash:
                raise ValueError(f"Historical Liquibase resource content differs: {filename}.")
            path = ROOT / "seed" / filename
            if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() != expected_hash:
                raise ValueError(f"Refusing to overwrite a non-matching historical resource: {filename}.")
            path.write_bytes(payload)
        print("Materialized seven checksum-compatible reference resources from seed.sql.")
        return 0
    except (OSError, UnicodeError, ValueError) as exc:
        print(f"Liquibase compatibility materialization failed: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
