-- Bounded, typed audit context for subsequent workflow functions.
ALTER TABLE grp_audit.events
  ADD COLUMN metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  ADD CONSTRAINT audit_events_metadata_check CHECK (
    jsonb_typeof(metadata)='object' AND pg_column_size(metadata)<=4096
  );
