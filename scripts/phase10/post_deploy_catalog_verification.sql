-- Read-only post-deployment verification queries after applying migration 058.

-- 1) Distribution of persisted source_provenance values
SELECT source_kind, source_provenance, is_active, COUNT(*) AS row_count
FROM public.discount_rate_history
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3;

-- 2) Verify no VERIFIED_BULK rows were left without matching catalog_previews
--    (rows explicitly inserted post-057 via publish_catalog always carry preview_id)
SELECT COUNT(*) AS verified_bulk_missing_preview_link
FROM public.discount_rate_history
WHERE source_provenance = 'VERIFIED_BULK'
  AND preview_id IS NULL;

-- 3) Active AMBIGUOUS_LEGACY records protected from automatic individual removal
SELECT d.id AS discount_id, d.variant_id, v.sku, v.name, d.rate_pct, d.effective_from
FROM public.discount_rate_history d
LEFT JOIN public.variants v ON v.id = d.variant_id
WHERE d.source_provenance = 'AMBIGUOUS_LEGACY'
  AND d.is_active IS TRUE
ORDER BY d.effective_from DESC, d.id DESC;

-- 4) Any deactivated BULK discount rows for admin review (never auto-reactivated)
SELECT d.id AS discount_id, d.variant_id, v.sku, v.name, d.rate_pct, d.removed_at, d.removed_by
FROM public.discount_rate_history d
LEFT JOIN public.variants v ON v.id = d.variant_id
WHERE d.source_kind = 'BULK'
  AND d.is_active IS FALSE
ORDER BY d.removed_at DESC NULLS LAST;
