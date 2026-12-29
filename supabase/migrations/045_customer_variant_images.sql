-- Keep the customer projection and columns from 042 (checkout_and_readback).
-- Match Variant.fromJson in global search without exposing discount history.
CREATE OR REPLACE VIEW public.variants_with_current_discount AS
SELECT
  v.id,
  v.series_id,
  v.name,
  v.mrp,
  v.std_pkg_qty,
  v.box_pkg_qty,
  v.hsn_code,
  v.is_active,
  v.created_at,
  CASE
    WHEN NOT is_active_user() THEN 0::NUMERIC(5,2)
    WHEN get_my_role() = 'customer' AND NOT COALESCE((SELECT customer_show_discounts FROM app_settings LIMIT 1), TRUE)
      THEN 0::NUMERIC(5,2)
    ELSE COALESCE(d.rate_pct, 0)::NUMERIC(5,2)
  END AS current_discount_rate,
  v.gst_rate_pct,
  v.sku,
  COALESCE(NULLIF(trim(v.image_url), ''), NULLIF(trim(s.hero_image_url), '')) AS image_url,
  v.tally_unit
FROM variants v
LEFT JOIN series s ON s.id = v.series_id
LEFT JOIN LATERAL (
  SELECT rate_pct
  FROM discount_rate_history
  WHERE variant_id = v.id
    AND effective_from <= statement_timestamp()
  ORDER BY effective_from DESC, created_at DESC, id DESC
  LIMIT 1
) d ON TRUE
WHERE is_active_user();
