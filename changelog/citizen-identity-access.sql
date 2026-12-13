-- The shared backend role is trusted to enforce account ownership; these grants
-- do not themselves authorize end users. No privilege or role administration is granted.
GRANT SELECT (user_id, phone, email, is_active, account_state, first_name, last_name, preferred_language, user_type) ON grp.users TO grp_app;
GRANT INSERT (first_name,last_name,is_active,account_state,preferred_language,user_type) ON grp.users TO grp_app;
GRANT UPDATE (account_state) ON grp.users TO grp_app;
GRANT SELECT, INSERT ON grp.user_contacts, grp.user_addresses TO grp_app;
GRANT SELECT, INSERT ON grp.auth_challenges, grp.auth_sessions, grp.auth_rate_limits TO grp_app;
GRANT UPDATE (state,attempts,provider_request_ciphertext,consumed_at) ON grp.auth_challenges TO grp_app;
GRANT UPDATE (revoked_at) ON grp.auth_sessions TO grp_app;
GRANT UPDATE (attempts,blocked_until) ON grp.auth_rate_limits TO grp_app;
GRANT SELECT (user_id) ON grp.staff_profiles TO grp_app;
GRANT USAGE, SELECT ON SEQUENCE grp.users_user_id_seq, grp.user_contacts_contact_id_seq, grp.user_addresses_address_id_seq TO grp_app;
