// ─────────────────────────────────────────────────────────────
// supabase_client.dart — Supabase singleton accessor
// ─────────────────────────────────────────────────────────────
import 'package:supabase_flutter/supabase_flutter.dart';

/// Convenience accessor for the Supabase client.
/// Use `supabase.from(...)`, `supabase.auth`, `supabase.storage`, etc.
SupabaseClient get supabase => Supabase.instance.client;
