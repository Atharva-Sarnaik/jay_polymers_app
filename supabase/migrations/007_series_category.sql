-- ============================================================
-- 007_series_category.sql
-- Jay Polymers — Classify series into 'Pipes' vs 'Fittings'
-- ============================================================

ALTER TABLE series
  ADD COLUMN IF NOT EXISTS category TEXT NOT NULL DEFAULT 'Fittings'
    CHECK (category IN ('Pipes', 'Fittings'));

CREATE INDEX IF NOT EXISTS idx_series_brand_category
  ON series (brand_id, category);

-- Backfill existing Pipe series in the catalog
UPDATE series
SET category = 'Pipes'
WHERE name IN (
  'PVC Pipe',
  'Suction Pipe',
  'Black Zebra Gardan Pipe',
  'Braided Gardan Pipe',
  'Construction Gardan Pipe',
  'Halwa Gardan Pipe',
  'Industrial Braided Gardan Pipe',
  'Milky Gardan Pipe',
  'Moss Free Gardan Pipe',
  'OMD Gardan Pipe',
  'Rainbow Gardan Pipe',
  'Special Gardan Pipe'
);
