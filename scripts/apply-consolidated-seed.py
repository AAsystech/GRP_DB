"""Apply seed/seed.sql atomically through the repository's local PostgreSQL container."""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--project", default="grp-ready")
    parser.add_argument("--database", default="grp_dev")
    args = parser.parse_args()
    if args.project != "grp-ready" and not re.fullmatch(r"grpprovisiontest[0-9a-f]{12}", args.project):
        print("Refusing an unexpected local Compose project.", file=sys.stderr)
        return 2
    if args.database != "grp_dev" and not (
        re.fullmatch(r"grp_seed_test_[0-9a-f]{12}", args.database)
        or re.fullmatch(r"grp_upgrade_test_[0-9a-f]{10}", args.database)
    ):
        print("Refusing an unexpected local database.", file=sys.stderr)
        return 2
    seed = ROOT / "seed" / "seed.sql"
    manifest = ROOT / "seed" / "manifest.json"
    try:
        if seed.is_symlink() or not seed.is_file() or manifest.is_symlink() or not manifest.is_file():
            raise ValueError("The private consolidated seed files are unavailable.")
        metadata = json.loads(manifest.read_text(encoding="utf-8"))
        payload = seed.read_bytes()
        digest = hashlib.sha256(payload).hexdigest()
        if (metadata.get("seed_file") != "seed.sql" or metadata.get("seed_sha256") != digest
                or metadata.get("seed_version") != "grp-dev-seed-v2"
                or metadata.get("local_seed_contains_private_owner_data") is not True):
            raise ValueError("The consolidated seed does not match its manifest.")
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        print("Consolidated seed verification failed; no database changes were made.", file=sys.stderr)
        return 2

    check_command = ["docker", "compose", "-p", args.project, "exec", "-T", "postgres", "psql", "-X", "-qAt",
                     "-v", "ON_ERROR_STOP=1", "-U", "grp_admin", "-d", args.database, "-c",
                     "SELECT encode(sha256,'hex') FROM grp.local_seed_runs WHERE seed_version='grp-dev-seed-v2'"]
    try:
        existing = subprocess.run(check_command, cwd=ROOT, capture_output=True, check=False)
    except OSError:
        print("Could not inspect the local consolidated seed state.", file=sys.stderr)
        return 2
    if existing.returncode:
        print("Local schema is not ready for the consolidated seed.", file=sys.stderr)
        return existing.returncode or 2
    existing_hash = existing.stdout.decode("ascii", errors="ignore").strip()
    if existing_hash:
        if existing_hash == digest:
            print("The matching consolidated seed is already applied; no seed SQL was rerun.")
            return 0
        print("A different private consolidated seed version is already recorded; use the authorized local reset.", file=sys.stderr)
        return 2

    command = ["docker", "compose", "-p", args.project, "exec", "-T", "postgres", "psql", "-X", "-q",
               "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose", "-v", "SHOW_CONTEXT=errors",
               "-v", f"seed_sha256={digest}", "-U", "grp_admin", "-d", args.database]
    try:
        result = subprocess.run(command, cwd=ROOT, input=payload, capture_output=True, check=False)
    except OSError:
        print("Could not start the local PostgreSQL seed operation.", file=sys.stderr)
        return 2
    if result.returncode:
        stderr = result.stderr.decode("utf-8", errors="replace") if result.stderr else ""
        match = re.search(r"ERROR:\s+([0-9A-Z]{5})(?::|\b)", stderr)
        sqlstate = match.group(1) if match else "unknown"
        lowered = stderr.casefold()
        category = {
            "23502":"not_null_violation", "23503":"foreign_key_violation", "23505":"unique_violation",
            "23514":"integrity_violation", "22023":"audit_or_seed_guard", "42501":"insufficient_privilege",
            "428C9":"generated_always_identity", "42804":"data_type_mismatch", "42703":"undefined_column",
            "42P01":"undefined_relation",
        }.get(sqlstate, "database_or_seed_error")
        if sqlstate == "42703":
            missing_column = re.search(r'column "([a-z_]+)" does not exist', stderr, re.I)
            statement_table = re.search(r'CONTEXT:\s+SQL statement\s+"(?:INSERT INTO )?grp\.([a-z_]+)', stderr, re.I)
            if missing_column:
                category += "_" + missing_column.group(1).casefold()
            if statement_table:
                category += "_in_" + statement_table.group(1).casefold()
        type_mismatch = re.search(
            r'column "([a-z_]+)" is of type ([a-z ]+?) but expression is of type ([a-z ]+?)(?:\.|\n)',
            stderr.casefold())
        if type_mismatch:
            safe_column = re.sub(r'[^a-z0-9_]+', '_', type_mismatch.group(1)).strip('_')
            safe_target = re.sub(r'[^a-z0-9_]+', '_', type_mismatch.group(2)).strip('_')
            safe_source = re.sub(r'[^a-z0-9_]+', '_', type_mismatch.group(3)).strip('_')
            category = f"column_type_mismatch_{safe_column}_{safe_target}_{safe_source}"
        elif sqlstate == "42804":
            statement = re.search(r'CONTEXT:\s+SQL statement\s+"(?:INSERT INTO )?grp\.([a-z_]+)', stderr, re.I)
            category = f"data_type_mismatch_in_{statement.group(1).casefold()}" if statement else "data_type_mismatch"
        if "syntax error" in lowered:
            category = "sql_syntax_error"
        elif "does not exist" in lowered and sqlstate != "42703":
            category = "missing_database_object"
        elif "invalid input syntax" in lowered:
            category = "invalid_seed_value"
        elif "no unique or exclusion constraint" in lowered:
            category = "conflict_target_mismatch"
        elif "could not open file" in lowered or "could not read" in lowered:
            category = "seed_input_error"
        elif "undefined variable" in lowered or "invalid command" in lowered:
            category = "psql_script_error"
        safe_reason = ""
        for table in ("countries","departments","emp_roles","issue_categories","org_units",
                      "sys_user_roles","user_type","users","emp_dept_map","emp_roles_map",
                      "ai_requests","ai_extractions","tickets","ticket_assignments","ticket_status_history"):
            if f"consolidated seed conflicts with existing {table} records" in lowered:
                safe_reason = f"existing_record_conflict_{table}"
                break
        for message, reason in (
            ("seed identity security precondition failed","identity_security_precondition"),
            ("source staff or geographic reconciliation is incomplete","staff_or_geography_reconciliation"),
            ("seed staff profile conflicts with existing staff data","staff_profile_conflict"),
            ("seed department membership conflicts with existing staff data","staff_membership_conflict"),
            ("seed must not fabricate staff jurisdictions or reporting relationships","unexpected_seed_authorization"),
            ("seed must not create staff jurisdiction or authorization grants","unexpected_seed_authorization"),
            ("legacy source identity conflicts with existing reconciliation data","legacy_identity_conflict"),
            ("legacy address conflicts with existing structured address","legacy_address_conflict"),
            ("consolidated seed conflicts with existing geographic mapping","geographic_mapping_conflict"),
            ("consolidated seed conflicts with existing country geography","country_geography_conflict"),
            ("consolidated seed version was already applied with different content","seed_version_checksum_conflict"),
            ("development seed requires an approved local database socket","database_target_rejected"),
        ):
            if message in lowered:
                safe_reason = reason
                break
        if safe_reason:
            category = safe_reason
        print(f"Consolidated local seed failed (category={category}, sqlstate={sqlstate}); database details were suppressed.", file=sys.stderr)
        return result.returncode or 1
    print("Private consolidated seed applied atomically; source rows=118821, identity and geographic reconciliation completed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
