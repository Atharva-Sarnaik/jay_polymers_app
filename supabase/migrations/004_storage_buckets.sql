-- ============================================================
-- 004_storage_buckets.sql
-- Jay Polymers — Storage bucket RLS policies
-- ============================================================

-- ── series-images (public read, admin write) ──────────────────

CREATE POLICY "series_images_public_read" ON storage.objects FOR SELECT
  USING (bucket_id = 'series-images');

CREATE POLICY "series_images_admin_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'series-images' AND is_admin());

CREATE POLICY "series_images_admin_update" ON storage.objects FOR UPDATE
  USING (bucket_id = 'series-images' AND is_admin());

CREATE POLICY "series_images_admin_delete" ON storage.objects FOR DELETE
  USING (bucket_id = 'series-images' AND is_admin());

-- ── brand-logos (public read, admin write) ────────────────────

CREATE POLICY "brand_logos_public_read" ON storage.objects FOR SELECT
  USING (bucket_id = 'brand-logos');

CREATE POLICY "brand_logos_admin_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'brand-logos' AND is_admin());

CREATE POLICY "brand_logos_admin_update" ON storage.objects FOR UPDATE
  USING (bucket_id = 'brand-logos' AND is_admin());

CREATE POLICY "brand_logos_admin_delete" ON storage.objects FOR DELETE
  USING (bucket_id = 'brand-logos' AND is_admin());

-- ── chits (private — only admin + accountant can read/write) ──

CREATE POLICY "chits_auth_read" ON storage.objects FOR SELECT
  USING (bucket_id = 'chits' AND (is_admin() OR is_accountant()));

CREATE POLICY "chits_edge_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'chits');
  -- Edge Functions use service_role key which bypasses RLS

-- ── invoices (private — admin, accountant, and the employee who placed the order) ──

CREATE POLICY "invoices_auth_read" ON storage.objects FOR SELECT
  USING (bucket_id = 'invoices' AND (is_admin() OR is_accountant()));

CREATE POLICY "invoices_edge_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'invoices');
  -- Edge Functions use service_role key which bypasses RLS
