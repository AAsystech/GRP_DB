-- Retain source authentication flags only as reconciliation evidence; neither
-- flag establishes current account or contact verification.
ALTER TABLE grp.legacy_source_user_map ADD COLUMN source_is_verified boolean;

-- The owner export has no employee-number field. Preserve that absence instead
-- of manufacturing a value merely to satisfy the old column constraint.
ALTER TABLE grp.staff_profiles ALTER COLUMN employee_number DROP NOT NULL;
