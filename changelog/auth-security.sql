-- Shared counters support atomic throttling across API workers. Keys are HMACs,
-- never raw contact values or addresses. No app grant is made until the service
-- using these counters and its cleanup policy are implemented and tested.
CREATE TABLE grp.auth_rate_limits (
  scope varchar(16) NOT NULL CHECK (scope IN ('CONTACT','IP','GLOBAL')),
  key_hmac bytea NOT NULL CHECK (octet_length(key_hmac)=32),
  window_start timestamptz NOT NULL,
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  blocked_until timestamptz,
  PRIMARY KEY(scope,key_hmac,window_start)
);
CREATE INDEX auth_rate_limits_cleanup_idx ON grp.auth_rate_limits(window_start);

-- A failed verification has no successful business transaction to attach
-- its audit to. The service must commit this event before returning a failure;
-- a failure to persist it must never lead to an issued session.
CREATE FUNCTION grp_audit.record_auth_failure(p_correlation_id uuid, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
BEGIN
  IF p_correlation_id IS NULL OR p_reason IS NULL OR p_reason NOT IN
      ('INVALID','EXPIRED','RATE_LIMIT','PROVIDER','UNAUTHORIZED','OTHER') THEN
    RAISE EXCEPTION 'invalid authentication audit event' USING ERRCODE='22023';
  END IF;
  INSERT INTO grp_audit.events(actor_user_id,action,subject_type,subject_id,correlation_id,outcome)
  VALUES (NULL,'AUTH_FAILURE','AUTHENTICATION',NULL,p_correlation_id,p_reason);
END;
$function$;
REVOKE ALL ON FUNCTION grp_audit.record_auth_failure(uuid,text) FROM PUBLIC;
GRANT USAGE ON SCHEMA grp_audit TO grp_app;
GRANT EXECUTE ON FUNCTION grp_audit.record_auth_failure(uuid,text) TO grp_app;
