-- Owner decision 2026-12-13: a village may satisfy the required settlement
-- for rural addresses without reclassifying it as a city or town.
CREATE OR REPLACE FUNCTION grp.validate_user_address() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
DECLARE settlement_kind text;
BEGIN
  SELECT area_kind INTO settlement_kind FROM grp.geo_areas
    WHERE area_id=NEW.city_area_id AND country_id=NEW.country_id AND is_active;
  IF NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.state_area_id AND country_id=NEW.country_id AND area_kind='STATE' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.district_area_id AND country_id=NEW.country_id AND area_kind='DISTRICT' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.sub_district_area_id AND country_id=NEW.country_id AND area_kind='SUB_DISTRICT' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.local_body_area_id AND country_id=NEW.country_id AND area_kind='LOCAL_BODY' AND is_active)
    OR settlement_kind IS NULL OR settlement_kind NOT IN ('CITY','VILLAGE')
    OR NOT grp.geo_is_ancestor(NEW.state_area_id, NEW.district_area_id)
    OR NOT grp.geo_is_ancestor(NEW.district_area_id, NEW.sub_district_area_id)
    OR NOT grp.geo_is_ancestor(NEW.sub_district_area_id, NEW.local_body_area_id)
    OR NOT grp.geo_is_ancestor(NEW.sub_district_area_id, NEW.city_area_id)
    OR (settlement_kind='VILLAGE' AND NOT grp.geo_is_ancestor(NEW.local_body_area_id, NEW.city_area_id)) THEN
    RAISE EXCEPTION 'address has inconsistent administrative areas' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END;
$function$;
