// ─────────────────────────────────────────────────────────────
// app_config.dart — Supabase credentials & environment config
// Replace SUPABASE_URL and SUPABASE_ANON_KEY with your project values.
// ─────────────────────────────────────────────────────────────
class AppConfig {
  AppConfig._();

  // ── SUPABASE ─────────────────────────────────────────────
  // TODO: Replace these with your Supabase project URL and anon key
  static const String supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
  static const String supabaseAnonKey = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

  // ── APP METADATA ─────────────────────────────────────────
  static const String appName = 'Jay Polymers';
  static const String companyName = 'Jay Polymers';

  // ── GST DETAILS (for invoice generation) ─────────────────
  // TODO: Fill in before running invoice Edge Function
  static const String sellerGstin = 'YOUR_GSTIN';
  static const String sellerAddress = 'YOUR_ADDRESS';

  // ── STORAGE BUCKET NAMES ─────────────────────────────────
  static const String bucketSeriesImages = 'series-images';
  static const String bucketBrandLogos = 'brand-logos';
  static const String bucketChits = 'chits';
  static const String bucketInvoices = 'invoices';
}
