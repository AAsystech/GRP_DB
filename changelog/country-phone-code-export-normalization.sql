-- GRP-018: remove the complete leading apostrophe used by the historic CSV
-- export. The raw owner source contains the phone code without this marker.
UPDATE grp.countries
   SET phone_code=substring(phone_code FROM 2)
 WHERE left(phone_code,1)=chr(39);
DO $phone_code_check$
BEGIN
  IF EXISTS (SELECT 1 FROM grp.countries WHERE left(phone_code,1)=chr(39)) THEN
    RAISE EXCEPTION 'country phone-code export marker remains';
  END IF;
END;
$phone_code_check$;

