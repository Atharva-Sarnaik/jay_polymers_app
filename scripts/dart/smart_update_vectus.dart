// smart_update_vectus.dart
// 1. Finds duplicate variants (same name + series) and removes the ones with no orders
// 2. Updates MRP of all remaining variants to match the catalog CSV
//
// Run: dart run smart_update_vectus.dart <admin_email> <admin_password>
import 'dart:io';
import 'package:supabase/supabase.dart';

const supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
const supabaseKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run smart_update_vectus.dart <admin_email> <admin_password>');
    exit(1);
  }

  final email = args[0];
  final password = args[1];

  print('Connecting to Supabase...');
  final supabase = SupabaseClient(supabaseUrl, supabaseKey);

  try {
    await supabase.auth.signInWithPassword(email: email, password: password);
    print('Login successful!');

    // ── Step 1: Get Vectus brand ─────────────────────────────
    final brand = await supabase
        .from('brands')
        .select('id')
        .eq('name', 'Vectus')
        .single();
    final brandId = brand['id'] as String;
    print('Vectus brand id: $brandId');

    // ── Step 2: Get all series for Vectus ────────────────────
    final allSeries = await supabase
        .from('series')
        .select('id, name')
        .eq('brand_id', brandId);
    final seriesIds = (allSeries as List).map((s) => s['id'] as String).toList();
    // name → list of series ids (there may be duplicates from old imports)
    final seriesByName = <String, List<String>>{};
    for (final s in allSeries) {
      seriesByName.putIfAbsent(s['name'] as String, () => []).add(s['id'] as String);
    }
    print('Found ${seriesIds.length} series rows (${seriesByName.length} unique names)');

    // ── Step 3: Get ALL variants for those series ────────────
    final allVariants = await supabase
        .from('variants')
        .select('id, name, series_id, mrp')
        .inFilter('series_id', seriesIds);

    // Get all variant IDs that are referenced in order_line_items
    final orderLineItems = await supabase
        .from('order_line_items')
        .select('variant_id');
    final referencedIds = (orderLineItems as List)
        .map((r) => r['variant_id'] as String)
        .toSet();
    print('Variants referenced in orders: ${referencedIds.length}');

    // ── Step 4: Deduplicate — group by (series_name + variant_name) ──
    // Key = seriesName|variantName, value = list of variant records
    print('\n[STEP 1] Finding duplicates...');
    final grouped = <String, List<Map<String, dynamic>>>{};
    final seriesNameById = <String, String>{};
    for (final s in allSeries) {
      seriesNameById[s['id'] as String] = s['name'] as String;
    }
    for (final v in allVariants) {
      final seriesId = v['series_id'] as String;
      final seriesName = seriesNameById[seriesId] ?? seriesId;
      final key = '$seriesName|${(v['name'] as String).toLowerCase().trim()}';
      grouped.putIfAbsent(key, () => []).add(Map<String, dynamic>.from(v));
    }

    int deletedDuplicates = 0;
    for (final entry in grouped.entries) {
      final variants = entry.value;
      if (variants.length <= 1) continue;
      // Keep one that is referenced in orders (if any), else keep the first
      variants.sort((a, b) {
        final aRef = referencedIds.contains(a['id']) ? 0 : 1;
        final bRef = referencedIds.contains(b['id']) ? 0 : 1;
        return aRef.compareTo(bRef);
      });
      // Delete all but the first (kept) one that have no orders
      for (var i = 1; i < variants.length; i++) {
        final v = variants[i];
        if (!referencedIds.contains(v['id'])) {
          await supabase.from('variants').delete().eq('id', v['id'] as String);
          deletedDuplicates++;
        }
      }
    }
    print('  ✓ Deleted $deletedDuplicates duplicate variants');

    // Also remove duplicate series (same name, same brand)
    int deletedSeries = 0;
    for (final entry in seriesByName.entries) {
      final ids = entry.value;
      if (ids.length <= 1) continue;
      // Keep the first, delete the rest if they have no variants
      for (var i = 1; i < ids.length; i++) {
        final remainingVariants = await supabase
            .from('variants')
            .select('id')
            .eq('series_id', ids[i]);
        if ((remainingVariants as List).isEmpty) {
          await supabase.from('series').delete().eq('id', ids[i]);
          deletedSeries++;
        }
      }
    }
    print('  ✓ Deleted $deletedSeries duplicate series');

    // ── Step 5: Update MRPs from CSV ─────────────────────────
    print('\n[STEP 2] Updating MRPs from catalog CSV...');
    final file = File('vectus_catalog.csv');
    if (!await file.exists()) {
      print('ERROR: vectus_catalog.csv not found!');
      exit(1);
    }
    final lines = await file.readAsLines();

    // Reload series & variants after cleanup
    final freshSeries = await supabase
        .from('series')
        .select('id, name')
        .eq('brand_id', brandId);
    final freshSeriesMap = <String, String>{};
    for (final s in freshSeries) {
      freshSeriesMap[s['name'] as String] = s['id'] as String;
    }

    final freshSeriesIds = freshSeriesMap.values.toList();
    final freshVariants = await supabase
        .from('variants')
        .select('id, name, series_id, mrp')
        .inFilter('series_id', freshSeriesIds.isEmpty ? ['__none__'] : freshSeriesIds);

    // Build lookup: seriesId|variantNameLower -> variantRecord
    final variantLookup = <String, Map<String, dynamic>>{};
    for (final v in freshVariants) {
      final key =
          '${v['series_id']}|${(v['name'] as String).toLowerCase().trim()}';
      variantLookup[key] = Map<String, dynamic>.from(v);
    }

    int updated = 0;
    int alreadyCorrect = 0;
    int notFound = 0;
    final notFoundList = <String>[];

    for (var i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final parts = line.split(',');
      if (parts.length < 4) continue;

      final seriesName = parts[1].trim();
      final variantName = parts[2].trim();
      final newMrp = double.tryParse(parts[3].trim()) ?? 0.0;
      if (newMrp == 0.0) continue;

      final seriesId = freshSeriesMap[seriesName];
      if (seriesId == null) {
        notFoundList.add('Series not found: "$seriesName"');
        notFound++;
        continue;
      }

      final key = '$seriesId|${variantName.toLowerCase().trim()}';
      final v = variantLookup[key];
      if (v == null) {
        notFoundList.add('Variant not found: "$variantName" in "$seriesName"');
        notFound++;
        continue;
      }

      final currentMrp = (v['mrp'] as num).toDouble();
      if (currentMrp == newMrp) {
        alreadyCorrect++;
        continue;
      }

      await supabase
          .from('variants')
          .update({'mrp': newMrp})
          .eq('id', v['id'] as String);
      print('  ✓ "$variantName": ₹$currentMrp → ₹$newMrp');
      updated++;
    }

    print('\n══════════════════════════════════════════════════');
    print('✅ Done!');
    print('   Duplicates removed : $deletedDuplicates variants, $deletedSeries series');
    print('   MRPs updated       : $updated');
    print('   Already correct    : $alreadyCorrect');
    print('   Not found in DB    : $notFound');
    if (notFoundList.isNotEmpty) {
      print('\n── Not found (first 20) ──');
      for (final msg in notFoundList.take(20)) {
        print('  ⚠ $msg');
      }
    }
    print('══════════════════════════════════════════════════');
  } catch (e, st) {
    print('Error: $e\n$st');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
