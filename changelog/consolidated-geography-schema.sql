-- Keep the geography structure previously bundled with a data-loading
-- changeset. The consolidated seed owns data; Liquibase owns this schema.
-- A new primary-key row cannot already occur in its parent's ancestor chain.
-- Keep indexed parent validation on INSERT and walk the chain on UPDATE.
-- This preserves the integrity checks while avoiding one recursive scan for
-- every one of the owner's 118k validated source records.
CREATE OR REPLACE FUNCTION grp.lock_geo_hierarchy_statement() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
BEGIN
  LOCK TABLE grp.geo_areas IN SHARE ROW EXCLUSIVE MODE;
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION grp.lock_geo_hierarchy_statement() FROM PUBLIC;
DROP TRIGGER IF EXISTS lock_geo_hierarchy_statement ON grp.geo_areas;
CREATE TRIGGER lock_geo_hierarchy_statement
  BEFORE INSERT OR UPDATE OF parent_area_id,country_id ON grp.geo_areas
  FOR EACH STATEMENT EXECUTE FUNCTION grp.lock_geo_hierarchy_statement();

CREATE OR REPLACE FUNCTION grp.validate_geo_hierarchy() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
DECLARE current_id bigint; next_id bigint; visited bigint[] := ARRAY[]::bigint[];
BEGIN
  IF NEW.parent_area_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM grp.geo_areas WHERE area_id=NEW.parent_area_id
                   AND country_id=NEW.country_id AND is_active) THEN
      RAISE EXCEPTION 'geographic parent is missing or inactive' USING ERRCODE='23514';
    END IF;
    IF TG_OP = 'UPDATE' THEN
      current_id := NEW.parent_area_id;
      WHILE current_id IS NOT NULL LOOP
        IF current_id = NEW.area_id OR current_id = ANY(visited) THEN
          RAISE EXCEPTION 'geographic hierarchy cannot contain a cycle' USING ERRCODE='23514';
        END IF;
        visited := array_append(visited,current_id);
        SELECT parent_area_id INTO next_id FROM grp.geo_areas WHERE area_id=current_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'geographic ancestor is missing' USING ERRCODE='23514'; END IF;
        current_id := next_id;
      END LOOP;
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION grp.validate_geo_hierarchy() FROM PUBLIC;

ALTER TABLE grp.geo_areas
  ADD COLUMN IF NOT EXISTS source_org_unit_id bigint UNIQUE REFERENCES grp.org_units(org_unit_id);

ALTER TABLE grp.geo_areas
  DROP CONSTRAINT IF EXISTS geo_areas_country_id_source_name_official_code_key;

CREATE UNIQUE INDEX IF NOT EXISTS geo_areas_unmapped_code_unique
  ON grp.geo_areas(country_id,source_name,official_code)
  WHERE source_org_unit_id IS NULL;
CREATE INDEX IF NOT EXISTS geo_areas_source_code_idx
  ON grp.geo_areas(country_id,official_code);

ALTER TABLE grp.geo_areas DROP CONSTRAINT IF EXISTS geo_areas_area_kind_check;
ALTER TABLE grp.geo_areas ADD CONSTRAINT geo_areas_area_kind_check
  CHECK (area_kind IN ('COUNTRY','STATE','DISTRICT','SUB_DISTRICT','LOCAL_BODY','CITY','VILLAGE','OTHER'));
