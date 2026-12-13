-- Keep every legacy org unit and code, even when multiple distinct IDs share a
-- code. Identity comes from the source org_unit_id, not the non-unique code.
-- The pre-existing recursive trigger is compiled while this table is initially
-- empty. Force indexed ancestor lookups only in this migration transaction so
-- its cached plan does not repeatedly scan a growing 118k-row table.
SELECT set_config('enable_seqscan','off',true);
-- An INSERT with a fresh primary key and a pre-existing parent cannot make
-- itself an ancestor of that parent. Walk the chain for parent UPDATEs only;
-- inserts still require an active existing same-country parent and all FKs.
CREATE OR REPLACE FUNCTION grp.validate_geo_hierarchy() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $function$
DECLARE current_id bigint; next_id bigint; visited bigint[] := ARRAY[]::bigint[];
BEGIN
  LOCK TABLE grp.geo_areas IN SHARE ROW EXCLUSIVE MODE;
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
ALTER TABLE grp.geo_areas ADD COLUMN source_org_unit_id bigint UNIQUE REFERENCES grp.org_units(org_unit_id);
ALTER TABLE grp.geo_areas DROP CONSTRAINT geo_areas_country_id_source_name_official_code_key;
CREATE UNIQUE INDEX geo_areas_unmapped_code_unique ON grp.geo_areas(country_id,source_name,official_code) WHERE source_org_unit_id IS NULL;
CREATE INDEX geo_areas_source_code_idx ON grp.geo_areas(country_id,official_code);
ALTER TABLE grp.geo_areas DROP CONSTRAINT geo_areas_area_kind_check;
ALTER TABLE grp.geo_areas ADD CONSTRAINT geo_areas_area_kind_check
  CHECK (area_kind IN ('COUNTRY','STATE','DISTRICT','SUB_DISTRICT','LOCAL_BODY','CITY','VILLAGE','OTHER'));

DO $block$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM grp.countries WHERE country_id=1 AND country_code='IND' AND is_active AND is_service_country)
     OR (SELECT count(*) FROM grp.org_units WHERE org_unit_id BETWEEN 1 AND 118133) <> 118133
     OR (SELECT count(*) FROM grp.org_units WHERE org_unit_id BETWEEN 1 AND 118133 AND org_type='STATE' AND parent_org_unit_id IS NULL) <> 1
     OR EXISTS (SELECT 1 FROM grp.org_units WHERE org_unit_id BETWEEN 1 AND 118133 AND org_type NOT IN ('STATE','DISTRICT','SUB_DISTRICT','LOCAL_BODY','VILLAGE'))
     OR EXISTS (SELECT 1 FROM grp.geo_areas WHERE source_name IN ('owner-countries-initial','owner-org-units-initial')) THEN
    RAISE EXCEPTION 'Owner geography mapping preconditions do not match';
  END IF;
END;
$block$;
SELECT set_config('grp.correlation_id','00000000-0000-4000-8000-000000000005',true);
INSERT INTO grp.geo_areas(country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version,is_active)
SELECT country_id,NULL,'COUNTRY',country_code,country_name,'owner-countries-initial','2026-12-13',is_active
FROM grp.countries WHERE country_id=1;

CREATE TEMP TABLE seed_geography_map(org_unit_id bigint PRIMARY KEY, area_id bigint NOT NULL UNIQUE) ON COMMIT DROP;
INSERT INTO seed_geography_map(org_unit_id,area_id)
SELECT org_unit_id,nextval('grp.geo_areas_area_id_seq') FROM grp.org_units WHERE org_unit_id BETWEEN 1 AND 118133 ORDER BY org_unit_id;

INSERT INTO grp.geo_areas(area_id,country_id,parent_area_id,area_kind,official_code,name_en,source_name,source_version,is_active,source_org_unit_id)
OVERRIDING SYSTEM VALUE
SELECT mapping.area_id,1,coalesce(parent_mapping.area_id, country_root.area_id),org.org_type,org.org_code,
  coalesce(org.org_name,''),'owner-org-units-initial','2026-12-13',coalesce(org.is_active,false),org.org_unit_id
FROM grp.org_units org
JOIN seed_geography_map mapping ON mapping.org_unit_id=org.org_unit_id
LEFT JOIN seed_geography_map parent_mapping ON parent_mapping.org_unit_id=org.parent_org_unit_id
JOIN grp.geo_areas country_root ON country_root.country_id=1 AND country_root.source_name='owner-countries-initial'
ORDER BY org.org_unit_id;

DO $block$
BEGIN
  IF (SELECT count(*) FROM grp.geo_areas WHERE source_name='owner-org-units-initial') <> 118133
     OR EXISTS (
       SELECT 1 FROM grp.geo_areas child JOIN grp.org_units org ON org.org_unit_id=child.source_org_unit_id
       LEFT JOIN grp.geo_areas parent ON parent.area_id=child.parent_area_id
       WHERE org.parent_org_unit_id IS NOT NULL AND parent.source_org_unit_id IS DISTINCT FROM org.parent_org_unit_id
     ) THEN
    RAISE EXCEPTION 'Owner geography count or parent mapping mismatch';
  END IF;
END;
$block$;
ANALYZE grp.geo_areas;
