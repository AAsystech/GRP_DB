-- Final-state checks are deferred to permit creating a verified contact, profile,
-- and active account atomically. Staff email provenance remains an application
-- provisioning requirement; an email domain never grants a role.
CREATE FUNCTION grp.prevent_identity_owner_change() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog AS $function$
BEGIN
  IF OLD.user_id IS DISTINCT FROM NEW.user_id THEN
    RAISE EXCEPTION 'identity record owner cannot be changed' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp.prevent_identity_owner_change() FROM PUBLIC;
CREATE TRIGGER prevent_contact_owner_change BEFORE UPDATE ON grp.user_contacts
  FOR EACH ROW EXECUTE FUNCTION grp.prevent_identity_owner_change();
CREATE TRIGGER prevent_address_owner_change BEFORE UPDATE ON grp.user_addresses
  FOR EACH ROW EXECUTE FUNCTION grp.prevent_identity_owner_change();
CREATE TRIGGER prevent_staff_owner_change BEFORE UPDATE ON grp.staff_profiles
  FOR EACH ROW EXECUTE FUNCTION grp.prevent_identity_owner_change();

CREATE FUNCTION grp.check_active_identity() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
DECLARE
  subject_id bigint;
  subject_state text;
  legacy_active boolean;
BEGIN
  subject_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.user_id ELSE NEW.user_id END;
  SELECT account_state, is_active INTO subject_state, legacy_active
    FROM grp.users WHERE user_id = subject_id FOR UPDATE;
  IF NOT FOUND OR subject_state <> 'ACTIVE' THEN RETURN NULL; END IF;
  IF legacy_active IS DISTINCT FROM true OR NOT EXISTS (
      SELECT 1 FROM grp.user_contacts WHERE user_id = subject_id AND channel = 'SMS'
        AND retired_at IS NULL AND verified_at IS NOT NULL) THEN
    RAISE EXCEPTION 'active identity requires a verified mobile contact' USING ERRCODE='23514';
  END IF;
  IF EXISTS (SELECT 1 FROM grp.staff_profiles WHERE user_id = subject_id) THEN
    IF NOT EXISTS (SELECT 1 FROM grp.staff_profiles WHERE user_id = subject_id AND employment_status='ACTIVE')
       OR NOT EXISTS (SELECT 1 FROM grp.user_contacts WHERE user_id = subject_id AND channel = 'EMAIL'
                      AND retired_at IS NULL AND verified_at IS NOT NULL) THEN
      RAISE EXCEPTION 'active staff identity requires active employment and verified email' USING ERRCODE='23514';
    END IF;
  ELSIF NOT EXISTS (SELECT 1 FROM grp.user_addresses WHERE user_id = subject_id AND valid_to IS NULL) THEN
    RAISE EXCEPTION 'active citizen identity requires a current address' USING ERRCODE='23514';
  END IF;
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION grp.check_active_identity() FROM PUBLIC;
CREATE CONSTRAINT TRIGGER active_identity_users AFTER INSERT OR UPDATE ON grp.users
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION grp.check_active_identity();
CREATE CONSTRAINT TRIGGER active_identity_contacts AFTER INSERT OR UPDATE OR DELETE ON grp.user_contacts
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION grp.check_active_identity();
CREATE CONSTRAINT TRIGGER active_identity_staff AFTER INSERT OR UPDATE OR DELETE ON grp.staff_profiles
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION grp.check_active_identity();
CREATE CONSTRAINT TRIGGER active_identity_addresses AFTER INSERT OR UPDATE OR DELETE ON grp.user_addresses
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION grp.check_active_identity();

CREATE FUNCTION grp.revoke_deactivated_sessions() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
BEGIN
  IF NEW.account_state = 'DEACTIVATED' AND OLD.account_state IS DISTINCT FROM 'DEACTIVATED' THEN
    UPDATE grp.auth_sessions SET revoked_at = now() WHERE user_id = NEW.user_id AND revoked_at IS NULL;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp.revoke_deactivated_sessions() FROM PUBLIC;
CREATE TRIGGER revoke_deactivated_sessions AFTER UPDATE OF account_state ON grp.users
  FOR EACH ROW EXECUTE FUNCTION grp.revoke_deactivated_sessions();
