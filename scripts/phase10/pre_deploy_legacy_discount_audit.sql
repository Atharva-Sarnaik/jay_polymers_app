-- Read-only pre-deployment diagnostic query for legacy discount_rate_history
-- provenance before applying migration 058_catalog_discount_history_and_scope_hardening.sql.
-- Run as an authorized database reviewer against a backup/staging copy first.

-- 1) Summary counts by deterministic provenance bucket
SELECT
  CASE
    WHEN EXISTS (
      SELECT 1
      FROM public.catalog_audit a
      JOIN public.catalog_previews p ON p.id = a.preview_id
      WHERE a.entity = 'discount_rate_history'
        AND a.entity_id = d.id
        AND a.previous IS NULL
        AND p.request ->> 'kind' = 'discount'
        AND p.published_at IS NOT NULL
        AND (p.targets IS NULL OR d.variant_id = ANY(p.targets))
    ) THEN 'RECOVERABLE_BULK'
    WHEN d.source_kind = 'BULK' THEN 'ALREADY_BULK'
    WHEN d.operation_id IS NOT NULL THEN 'RECOVERABLE_PRODUCT'
    ELSE 'AMBIGUOUS_LEGACY_REVIEW_REQUIRED'
  END AS predicted_provenance,
  d.is_active,
  COUNT(*) AS row_count
FROM public.discount_rate_history d
GROUP BY 1, 2
ORDER BY 1, 2;

-- 2) Detailed list of AMBIGUOUS_LEGACY rows requiring manual review if any exist
SELECT
  d.id AS discount_id,
  d.variant_id,
  v.sku,
  v.name AS variant_name,
  d.rate_pct,
  d.is_active,
  d.source_kind,
  d.effective_from,
  d.set_by
FROM public.discount_rate_history d
LEFT JOIN public.variants v ON v.id = d.variant_id
WHERE NOT EXISTS (
    SELECT 1
    FROM public.catalog_audit a
    JOIN public.catalog_previews p ON p.id = a.preview_id
    WHERE a.entity = 'discount_rate_history'
      AND a.entity_id = d.id
      AND a.previous IS NULL
      AND p.request ->> 'kind' = 'discount'
      AND p.published_at IS NOT NULL
      AND (p.targets IS NULL OR d.variant_id = ANY(p.targets))
  )
  AND COALESCE(d.source_kind, 'PRODUCT') <> 'BULK'
  AND d.operation_id IS NULL
ORDER BY d.is_active DESC, d.effective_from DESC, d.id DESC;
