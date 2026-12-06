import hashlib
import re
import unittest
from pathlib import Path

from scripts.derive_portable_baseline import EXPECTED_SHA256, SOURCE, derive


class BaselineTests(unittest.TestCase):
    def test_authoritative_checksum(self):
        self.assertEqual(hashlib.sha256(SOURCE.read_bytes()).hexdigest(), EXPECTED_SHA256)
        self.assertEqual(SOURCE.stat().st_size, 43073)
        self.assertEqual(len(SOURCE.read_text(encoding="utf-8").splitlines()), 1537)

    def test_local_derivation_removes_only_provider_specific_lines(self):
        sql = derive()
        executable = "\n".join(line for line in sql.splitlines() if not line.lstrip().startswith("--"))
        self.assertNotRegex(executable, r"(?i)neondb_owner|cloud_admin|neon_superuser|\\restrict")
        self.assertEqual(len(re.findall(r"(?m)^CREATE TABLE grp\.", sql)), 22)
        self.assertEqual(len(re.findall(r"(?m)^CREATE VIEW grp\.", sql)), 3)
        self.assertEqual(len(re.findall(r"(?m)^CREATE INDEX ", sql)), 12)
        self.assertIn("CREATE EXTENSION IF NOT EXISTS pg_trgm", sql)
        self.assertIn("CREATE EXTENSION IF NOT EXISTS pgcrypto", sql)
        self.assertIn("grp.alembic_version", sql)


if __name__ == "__main__":
    unittest.main()
