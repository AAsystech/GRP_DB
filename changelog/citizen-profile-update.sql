-- The API validates session ownership and supplies transaction-local audit context.
-- Contacts, account state and geographic associations are not editable here.
GRANT UPDATE (first_name,last_name,preferred_language) ON grp.users TO grp_app;
GRANT UPDATE (address_line1,address_line2,postal_code) ON grp.user_addresses TO grp_app;
