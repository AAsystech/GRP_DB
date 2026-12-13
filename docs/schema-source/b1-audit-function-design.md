# B1 transactional audit function — candidate amendment

This design is **not executable migration material and not a complete B1 approval package**. It supersedes the separate-connection recommendation for audit writes in `target-architecture-design.md`; the earlier B1 SQL must be revised to remove grants to the unused `grp_audit_writer` before approval. The migration owner must be a member of `grp_audit_function_owner` while setting ownership, and must revoke that membership after installation. Exact role provisioning and hosted role capabilities require validation. The function role must not own the table/schema and must not be a login.

The same connection and transaction as a protected business change must call the function; any insert error propagates and the business transaction rolls back. Denials and failed authentication do not have a committed business transaction: after rolling back the attempted operation, write their audit event in a separate transaction before returning a generic failure. If that event cannot be committed, return service unavailable, alert operations and do not create a session. Do not log OTP, provider response, contact, token, IP, request body or other uncontrolled metadata. Persisted abuse counters and authentication attempt audit should be coordinated in the same short transaction. Outage handling and retry must not duplicate successful state transitions.

```sql
CREATE ROLE grp_audit_function_owner NOLOGIN NOINHERIT;
GRANT USAGE ON SCHEMA grp_audit TO grp_audit_function_owner;
GRANT INSERT ON grp_audit.events TO grp_audit_function_owner;
GRANT USAGE ON SEQUENCE grp_audit.events_event_id_seq TO grp_audit_function_owner;

CREATE FUNCTION grp_audit.append_event(
  p_actor_user_id bigint,
  p_action text,
  p_subject_type text,
  p_subject_id text,
  p_correlation_id uuid,
  p_outcome text,
  p_metadata jsonb DEFAULT '{}'::jsonb
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog
AS $function$
BEGIN
  IF p_action IS NULL OR p_subject_type IS NULL OR p_outcome IS NULL
      OR p_action NOT IN ('AUTH_CHALLENGE','AUTH_VERIFY','AUTH_LOGOUT','ACCOUNT_CREATE',
      'ACCOUNT_ACTIVATE','ACCOUNT_DEACTIVATE','CONTACT_CHANGE','PROFILE_CHANGE',
      'ROLE_CHANGE','DEPARTMENT_CHANGE','JURISDICTION_CHANGE','REFERENCE_CHANGE',
      'BOOTSTRAP_ADMIN') OR p_subject_type NOT IN ('ACCOUNT','CHALLENGE','SESSION',
      'REFERENCE','BOOTSTRAP') OR p_outcome NOT IN ('SUCCESS','DENIED','FAILURE')
      OR p_correlation_id IS NULL OR p_metadata IS NULL
      OR jsonb_typeof(p_metadata) <> 'object'
      OR octet_length(p_metadata::text) > 512
      OR (p_subject_id IS NOT NULL AND p_subject_id !~ '^[0-9a-fA-F-]{1,64}$')
      OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_metadata) AS k
                 WHERE k NOT IN ('channel','reason_code'))
      OR (p_metadata ? 'channel' AND (jsonb_typeof(p_metadata->'channel') IS DISTINCT FROM 'string'
          OR p_metadata->>'channel' NOT IN ('SMS','EMAIL')))
      OR (p_metadata ? 'reason_code' AND (jsonb_typeof(p_metadata->'reason_code') IS DISTINCT FROM 'string'
          OR p_metadata->>'reason_code' NOT IN
          ('INVALID','EXPIRED','LIMIT','PROVIDER','UNAUTHORIZED','OTHER')))
      OR NOT CASE
        WHEN p_action IN ('AUTH_CHALLENGE','AUTH_VERIFY') THEN p_subject_type = 'CHALLENGE' AND p_outcome IN ('SUCCESS','DENIED','FAILURE')
        WHEN p_action = 'AUTH_LOGOUT' THEN p_subject_type = 'SESSION' AND p_outcome IN ('SUCCESS','DENIED','FAILURE')
        WHEN p_action = 'REFERENCE_CHANGE' THEN p_subject_type = 'REFERENCE' AND p_outcome IN ('SUCCESS','DENIED','FAILURE')
        WHEN p_action = 'BOOTSTRAP_ADMIN' THEN p_subject_type = 'BOOTSTRAP' AND p_outcome IN ('SUCCESS','DENIED','FAILURE')
        ELSE p_subject_type = 'ACCOUNT' AND p_outcome IN ('SUCCESS','DENIED','FAILURE')
      END
  THEN
    RAISE EXCEPTION 'invalid audit event' USING ERRCODE = '22023';
  END IF;
  INSERT INTO grp_audit.events(actor_user_id, action, subject_type, subject_id,
                               correlation_id, outcome, metadata)
  VALUES (p_actor_user_id, p_action, p_subject_type, p_subject_id,
          p_correlation_id, p_outcome, p_metadata);
END;
$function$;
ALTER FUNCTION grp_audit.append_event(bigint,text,text,text,uuid,text,jsonb)
  OWNER TO grp_audit_function_owner;
REVOKE ALL ON FUNCTION grp_audit.append_event(bigint,text,text,text,uuid,text,jsonb) FROM PUBLIC;
GRANT USAGE ON SCHEMA grp_audit TO grp_app;
GRANT EXECUTE ON FUNCTION grp_audit.append_event(bigint,text,text,text,uuid,text,jsonb) TO grp_app;
```

`grp_app` receives no direct audit table or sequence access. Audit-reader access is separately granted and reviewed. Owner/superuser remains capable of tampering; independently controlled export and backup are required. The function cannot authenticate the supplied actor when requests share a database login; a compromised or buggy backend could forge actor IDs, so the backend must bind session and actor and authorize operations. There is no claim of end-user database-level authorization.

An append function does not force other writes to use it. The proposed design must revoke direct runtime writes to protected business tables and expose narrowly scoped same-transaction security-definer operations or audited triggers; those operations/triggers and ownership are not yet specified. This draft therefore does not guarantee every business change is audited and is not an approval-ready B1 migration. Before ownership can be transferred, a privileged installer must explicitly grant temporary membership in `grp_audit_function_owner` to the actual migration principal, perform the transfer under a validated role/ownership setup, and revoke that membership. Exact environment-specific installer role grants cannot be inferred from the baseline.

Before any approval, test using disposable PostgreSQL: function owner is NOLOGIN and non-owner of table/schema; `PUBLIC` and app cannot directly insert/read/update/delete/truncate; app can execute only the function; unexpected action/metadata/subject is rejected; fixed search path defeats shadow objects; audit failure aborts a business update; failed verification creates a durable event separately without a session; authorized reader can read but cannot mutate; migrations revoke installer membership; app cannot become function owner; logs exclude secrets. Account deactivation must atomically revoke sessions and append the event. Full structured bootstrap, first-admin identity proof and privileges must be specified separately before B1 approval.
