-- Administrative geography is separate from the government organization tree.
-- Serialize hierarchy changes; conflicting concurrent writers must retry.
CREATE FUNCTION grp.validate_geo_hierarchy() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
BEGIN
  LOCK TABLE grp.geo_areas IN SHARE ROW EXCLUSIVE MODE;
  IF NEW.parent_area_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.parent_area_id
                   AND country_id=NEW.country_id AND is_active) THEN
      RAISE EXCEPTION 'geographic parent is missing or inactive' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
      WITH RECURSIVE parents AS (
        SELECT area_id, parent_area_id FROM grp.geo_areas WHERE area_id=NEW.parent_area_id
        UNION
        SELECT p.area_id,p.parent_area_id FROM grp.geo_areas p JOIN parents c ON p.area_id=c.parent_area_id
      ) SELECT 1 FROM parents WHERE area_id=NEW.area_id
    ) THEN
      RAISE EXCEPTION 'geographic hierarchy cannot contain a cycle' USING ERRCODE='23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp.validate_geo_hierarchy() FROM PUBLIC;
CREATE TRIGGER validate_geo_hierarchy BEFORE INSERT OR UPDATE OF parent_area_id,country_id ON grp.geo_areas
  FOR EACH ROW EXECUTE FUNCTION grp.validate_geo_hierarchy();

CREATE FUNCTION grp.geo_is_ancestor(ancestor_id bigint, descendant_id bigint) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $function$
  WITH RECURSIVE parents AS (
    SELECT area_id,parent_area_id FROM grp.geo_areas WHERE area_id=descendant_id AND is_active
    UNION
    SELECT p.area_id,p.parent_area_id FROM grp.geo_areas p JOIN parents c ON p.area_id=c.parent_area_id WHERE p.is_active
  ) SELECT EXISTS(SELECT 1 FROM parents WHERE area_id=ancestor_id);
$function$;
REVOKE ALL ON FUNCTION grp.geo_is_ancestor(bigint,bigint) FROM PUBLIC;

CREATE FUNCTION grp.validate_user_address() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.state_area_id AND country_id=NEW.country_id AND area_kind='STATE' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.district_area_id AND country_id=NEW.country_id AND area_kind='DISTRICT' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.sub_district_area_id AND country_id=NEW.country_id AND area_kind='SUB_DISTRICT' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.local_body_area_id AND country_id=NEW.country_id AND area_kind='LOCAL_BODY' AND is_active)
    OR NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.city_area_id AND country_id=NEW.country_id AND area_kind='CITY' AND is_active)
    OR NOT grp.geo_is_ancestor(NEW.state_area_id, NEW.district_area_id)
    OR NOT grp.geo_is_ancestor(NEW.district_area_id, NEW.sub_district_area_id)
    OR NOT grp.geo_is_ancestor(NEW.sub_district_area_id, NEW.local_body_area_id)
    OR NOT grp.geo_is_ancestor(NEW.sub_district_area_id, NEW.city_area_id) THEN
    RAISE EXCEPTION 'address has inconsistent administrative areas' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp.validate_user_address() FROM PUBLIC;
CREATE TRIGGER validate_user_address BEFORE INSERT OR UPDATE ON grp.user_addresses
  FOR EACH ROW EXECUTE FUNCTION grp.validate_user_address();
