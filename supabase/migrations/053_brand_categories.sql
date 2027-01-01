-- ============================================================
-- 053_brand_categories.sql
-- Brand-specific Catalog Category Segmentation (forward-only)
--   1. public.catalog_categories (independent per brand; system
--      keys ALL, PIPES, FITTINGS + unlimited custom categories)
--   2. public.catalog_category_products (many-to-many membership,
--      same-brand enforced, zero duplicate products)
--   3. Safe triggers for system-category protection, cross-brand
--      rejection, audit logging, and catalog_revision locking
--   4. Auto-creation of default categories on new brands
--   5. Idempotent backfill for existing brands and variants
-- ============================================================

BEGIN;

-- ── 1. Brand-Owned Categories Table ──────────────────────────

CREATE TABLE IF NOT EXISTS public.catalog_categories (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  brand_id        uuid NOT NULL REFERENCES public.brands(id),
  system_key      text,
  name            text NOT NULL,
  normalized_name text GENERATED ALWAYS AS (
    LOWER(REGEXP_REPLACE(TRIM(name), '[[:space:]]+', ' ', 'g'))
  ) STORED,
  description     text,
  image_url       text,
  icon_key        text,
  sort_order      int NOT NULL DEFAULT 100,
  is_published    boolean NOT NULL DEFAULT TRUE,
  archived_at     timestamptz,
  catalog_version bigint NOT NULL DEFAULT 1,
  created_by      uuid REFERENCES auth.users(id),
  updated_by      uuid REFERENCES auth.users(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT catalog_categories_name_nonempty
    CHECK (NULLIF(TRIM(name), '') IS NOT NULL),
  CONSTRAINT catalog_categories_system_key_chk
    CHECK (system_key IS NULL OR system_key IN ('ALL', 'PIPES', 'FITTINGS')),
  CONSTRAINT catalog_categories_all_published_chk
    CHECK (system_key IS DISTINCT FROM 'ALL' OR (is_published IS TRUE AND archived_at IS NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_catalog_categories_brand_syskey
  ON public.catalog_categories (brand_id, system_key)
  WHERE system_key IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_catalog_categories_brand_norm_active
  ON public.catalog_categories (brand_id, normalized_name)
  WHERE archived_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_catalog_categories_brand_order
  ON public.catalog_categories (brand_id, sort_order, name, id)
  WHERE archived_at IS NULL;

-- ── 2. Category <-> Product Membership Table ─────────────────

CREATE TABLE IF NOT EXISTS public.catalog_category_products (
  category_id uuid NOT NULL REFERENCES public.catalog_categories(id),
  variant_id  uuid NOT NULL REFERENCES public.variants(id),
  created_by  uuid REFERENCES auth.users(id),
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (category_id, variant_id)
);

CREATE INDEX IF NOT EXISTS idx_cat_prod_variant
  ON public.catalog_category_products (variant_id, category_id);

CREATE INDEX IF NOT EXISTS idx_cat_prod_category
  ON public.catalog_category_products (category_id, variant_id);

-- ── 3. RLS & Privilege Lockdown ──────────────────────────────

ALTER TABLE public.catalog_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.catalog_category_products ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.catalog_categories FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.catalog_category_products FROM PUBLIC, anon, authenticated;

GRANT SELECT ON public.catalog_categories TO authenticated;
GRANT SELECT ON public.catalog_category_products TO authenticated;

DROP POLICY IF EXISTS catalog_categories_select ON public.catalog_categories;
CREATE POLICY catalog_categories_select ON public.catalog_categories
  FOR SELECT TO authenticated
  USING (
    public.is_active_user() AND (
      public.is_admin()
      OR (is_published IS TRUE AND archived_at IS NULL)
    )
  );

DROP POLICY IF EXISTS catalog_category_products_select ON public.catalog_category_products;
CREATE POLICY catalog_category_products_select ON public.catalog_category_products
  FOR SELECT TO authenticated
  USING (
    public.is_active_user() AND EXISTS (
      SELECT 1 FROM public.catalog_categories c
      WHERE c.id = catalog_category_products.category_id
        AND (public.is_admin() OR (c.is_published IS TRUE AND c.archived_at IS NULL))
    )
  );

-- ── 4. Integrity & Protection Triggers ───────────────────────

CREATE OR REPLACE FUNCTION public.guard_catalog_category()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Archive categories instead of deleting them';
  END IF;

  NEW.name := TRIM(NEW.name);
  IF NULLIF(NEW.name, '') IS NULL THEN
    RAISE EXCEPTION 'Category name cannot be empty';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'Cannot insert an archived category directly';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.brands WHERE id = NEW.brand_id) THEN
      RAISE EXCEPTION 'Brand not found for category';
    END IF;
    NEW.updated_at := clock_timestamp();
    RETURN NEW;
  END IF;

  -- UPDATE guards
  IF NEW.brand_id IS DISTINCT FROM OLD.brand_id THEN
    RAISE EXCEPTION 'Category brand cannot be changed';
  END IF;
  IF NEW.system_key IS DISTINCT FROM OLD.system_key THEN
    RAISE EXCEPTION 'System category identity cannot be changed';
  END IF;

  IF OLD.system_key = 'ALL' THEN
    IF NEW.archived_at IS NOT NULL THEN
      RAISE EXCEPTION 'All Products category cannot be archived or deleted';
    END IF;
    IF NEW.is_published IS NOT TRUE THEN
      RAISE EXCEPTION 'All Products category cannot be hidden';
    END IF;
  END IF;

  IF NEW.archived_at IS NOT NULL AND OLD.archived_at IS NULL
     AND current_setting('app.catalog_archive', TRUE) IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Use archive_catalog_category to archive a category';
  END IF;

  IF NEW.archived_at IS NULL AND OLD.archived_at IS NOT NULL
     AND current_setting('app.catalog_restore', TRUE) IS DISTINCT FROM '1' THEN
    RAISE EXCEPTION 'Use restore_catalog_category to restore an archived category';
  END IF;

  NEW.catalog_version := OLD.catalog_version + 1;
  NEW.updated_at := clock_timestamp();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_catalog_categories ON public.catalog_categories;
CREATE TRIGGER protect_catalog_categories
  BEFORE INSERT OR UPDATE OR DELETE ON public.catalog_categories
  FOR EACH ROW EXECUTE FUNCTION public.guard_catalog_category();

CREATE OR REPLACE FUNCTION public.guard_category_product_membership()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cat public.catalog_categories%ROWTYPE;
  v_brand_id uuid;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'Category memberships are immutable; remove and re-add instead';
  END IF;

  SELECT * INTO v_cat FROM public.catalog_categories WHERE id = NEW.category_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Category not found';
  END IF;
  IF v_cat.archived_at IS NOT NULL THEN
    RAISE EXCEPTION 'Cannot assign product to an archived category';
  END IF;
  IF v_cat.system_key = 'ALL' THEN
    RAISE EXCEPTION 'All Products membership is automatic and cannot be stored explicitly';
  END IF;

  SELECT s.brand_id INTO v_brand_id
  FROM public.variants v
  JOIN public.series s ON s.id = v.series_id
  WHERE v.id = NEW.variant_id;

  IF v_brand_id IS NULL THEN
    RAISE EXCEPTION 'Variant not found for category assignment';
  END IF;
  IF v_brand_id IS DISTINCT FROM v_cat.brand_id THEN
    RAISE EXCEPTION 'CROSS_BRAND_CATEGORY: Product belongs to a different brand than category "%"', v_cat.name;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_category_product_membership ON public.catalog_category_products;
CREATE TRIGGER protect_category_product_membership
  BEFORE INSERT OR UPDATE ON public.catalog_category_products
  FOR EACH ROW EXECUTE FUNCTION public.guard_category_product_membership();

-- Dedicated audit logger for composite-key membership table (no `id` column).
CREATE OR REPLACE FUNCTION public.catalog_category_product_log()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.catalog_audit(actor, entity, entity_id, previous, replacement, preview_id)
  VALUES (
    auth.uid(),
    'catalog_category_products',
    COALESCE(NEW.variant_id, OLD.variant_id),
    CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN to_jsonb(OLD) ELSE NULL END,
    CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN to_jsonb(NEW) ELSE NULL END,
    NULLIF(current_setting('app.catalog_preview', TRUE), '')::uuid
  );
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS catalog_revision_write ON public.catalog_categories;
CREATE TRIGGER catalog_revision_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.catalog_categories
  FOR EACH STATEMENT EXECUTE FUNCTION public.catalog_bump();

DROP TRIGGER IF EXISTS catalog_log_write ON public.catalog_categories;
CREATE TRIGGER catalog_log_write
  AFTER INSERT OR UPDATE OR DELETE ON public.catalog_categories
  FOR EACH ROW EXECUTE FUNCTION public.catalog_log();

DROP TRIGGER IF EXISTS catalog_revision_write ON public.catalog_category_products;
CREATE TRIGGER catalog_revision_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.catalog_category_products
  FOR EACH STATEMENT EXECUTE FUNCTION public.catalog_bump();

DROP TRIGGER IF EXISTS catalog_log_write ON public.catalog_category_products;
CREATE TRIGGER catalog_log_write
  AFTER INSERT OR UPDATE OR DELETE ON public.catalog_category_products
  FOR EACH ROW EXECUTE FUNCTION public.catalog_category_product_log();

-- ── 5. Default Category Provisioner for New & Existing Brands ─

CREATE OR REPLACE FUNCTION public.ensure_brand_default_categories(p_brand_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.catalog_categories (brand_id, system_key, name, description, icon_key, sort_order, is_published)
  VALUES
    (p_brand_id, 'ALL',      'All Products', 'All eligible products in this brand', 'apps', 0, TRUE),
    (p_brand_id, 'PIPES',    'Pipes',        'Pipes and tubing',                    'pipes', 10, TRUE),
    (p_brand_id, 'FITTINGS', 'Fittings',     'Fittings, valves, and accessories',   'fittings', 20, TRUE)
  ON CONFLICT DO NOTHING;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_brand_default_categories(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.trg_brand_create_default_categories()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.ensure_brand_default_categories(NEW.id);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS brand_default_categories ON public.brands;
CREATE TRIGGER brand_default_categories
  AFTER INSERT ON public.brands
  FOR EACH ROW EXECUTE FUNCTION public.trg_brand_create_default_categories();

-- ── 6. Safe Idempotent Backfill for Existing Catalog ─────────

DO $$
DECLARE
  v_brand record;
BEGIN
  FOR v_brand IN SELECT id FROM public.brands LOOP
    PERFORM public.ensure_brand_default_categories(v_brand.id);
  END LOOP;
END $$;

-- Assign every existing variant to its brand's PIPES or FITTINGS category
-- matching the existing series.category classification. Zero duplicates.
INSERT INTO public.catalog_category_products (category_id, variant_id)
SELECT c.id, v.id
FROM public.variants v
JOIN public.series s ON s.id = v.series_id
JOIN public.catalog_categories c
  ON c.brand_id = s.brand_id
 AND c.system_key = CASE WHEN s.category = 'Pipes' THEN 'PIPES' ELSE 'FITTINGS' END
ON CONFLICT DO NOTHING;

NOTIFY pgrst, 'reload schema';

COMMIT;
