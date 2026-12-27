-- ============================================================
-- 015_series_image_sync.sql
-- Jay Polymers — Keep variant images synced to parent series hero image
-- ============================================================

-- 1. When a series hero_image_url is updated, propagate it to all child variants
CREATE OR REPLACE FUNCTION sync_variants_image_on_series_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.hero_image_url IS DISTINCT FROM NEW.hero_image_url THEN
    UPDATE variants
    SET image_url = NEW.hero_image_url
    WHERE series_id = NEW.id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_variants_image_on_series_update ON series;
CREATE TRIGGER trg_sync_variants_image_on_series_update
  AFTER UPDATE OF hero_image_url ON series
  FOR EACH ROW
  EXECUTE FUNCTION sync_variants_image_on_series_update();

-- 2. When a new variant is inserted without a custom image, inherit its series hero image
CREATE OR REPLACE FUNCTION inherit_series_image_on_variant_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.image_url IS NULL OR BTRIM(NEW.image_url) = '' THEN
    SELECT hero_image_url
    INTO NEW.image_url
    FROM series
    WHERE id = NEW.series_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_inherit_series_image_on_variant_insert ON variants;
CREATE TRIGGER trg_inherit_series_image_on_variant_insert
  BEFORE INSERT ON variants
  FOR EACH ROW
  EXECUTE FUNCTION inherit_series_image_on_variant_insert();
