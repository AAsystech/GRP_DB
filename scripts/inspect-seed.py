"""Show validated aggregate seed counts without displaying record contents."""
from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

result = subprocess.run([sys.executable, str(ROOT / "scripts" / "verify-seed.py")],
                        cwd=ROOT, check=False)
if result.returncode:
    raise SystemExit(result.returncode)
manifest = json.loads((ROOT / "seed" / "manifest.json").read_text(encoding="utf-8"))
for table, count in manifest["loaded_table_counts"].items():
    print(f"{table}: {count}")
print(f"source_rows_loaded: {manifest['source_rows_loaded']}")
print(f"employee_department_links: {manifest['employee_department_links']}")
print(f"employee_designation_links: {manifest['employee_designation_links']}")
print(f"org_unit_duplicate_code_groups: {manifest['org_unit_duplicate_code_groups']}")
print("seed identity values and source records are not displayed")
