-- ============================================================
-- 012_app_releases_bucket.sql
-- Jay Polymers — Public storage bucket for Android OTA APK updates
-- ============================================================

INSERT INTO storage.buckets (id, name, public)
VALUES ('app-releases', 'app-releases', true)
ON CONFLICT (id) DO UPDATE SET public = true;

DROP POLICY IF EXISTS "app_releases_public_read" ON storage.objects;
CREATE POLICY "app_releases_public_read" ON storage.objects FOR SELECT
  USING (bucket_id = 'app-releases');

DROP POLICY IF EXISTS "app_releases_admin_insert" ON storage.objects;
CREATE POLICY "app_releases_admin_insert" ON storage.objects FOR INSERT
  WITH CHECK (bucket_id = 'app-releases' AND is_admin());

DROP POLICY IF EXISTS "app_releases_admin_update" ON storage.objects;
CREATE POLICY "app_releases_admin_update" ON storage.objects FOR UPDATE
  USING (bucket_id = 'app-releases' AND is_admin());

DROP POLICY IF EXISTS "app_releases_admin_delete" ON storage.objects;
CREATE POLICY "app_releases_admin_delete" ON storage.objects FOR DELETE
  USING (bucket_id = 'app-releases' AND is_admin());
