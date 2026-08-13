// nuke_and_reimport_vectus.dart
// WARNING: This will delete the entire Vectus catalog, INCLUDING any order line items 
// that reference Vectus variants, and then re-import the catalog from vectus_catalog.csv
// Run: dart run nuke_and_reimport_vectus.dart admin@test.com password123

import 'dart:io';
import 'package:supabase/supabase.dart';

const supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
const supabaseKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run nuke_and_reimport_vectus.dart <admin_email> <admin_password>');
    exit(1);
  }

  final email = args[0];
  final password = args[1];

  print('Connecting to Supabase...');
  final supabase = SupabaseClient(supabaseUrl, supabaseKey);

  try {
    print('Logging in as Admin ($email)...');
    await supabase.auth.signInWithPassword(email: email, password: password);
    print('Login successful!');

    // Read the catalog CSV
    final file = File('vectus_catalog.csv');
    if (!await file.exists()) {
      print('ERROR: vectus_catalog.csv not found!');
      exit(1);
    }
    final lines = await file.readAsLines();
    if (lines.isEmpty) {
      print('CSV is empty!');
      exit(1);
    }

    // ── Step 1: Find Vectus brand ────────────────────────────
    print('\n[1/4] Looking up Vectus brand...');
    var brand = await supabase
        .from('brands')
        .select()
        .eq('name', 'Vectus')
        .maybeSingle();
        
    if (brand != null) {
      final brandId = brand['id'] as String;
      print('  ✓ Found Vectus brand id: $brandId');

      // Find all series
      final existingSeries = await supabase
          .from('series')
          .select('id')
          .eq('brand_id', brandId);
      final existingSeriesIds =
          (existingSeries as List).map((s) => s['id'] as String).toList();

      if (existingSeriesIds.isNotEmpty) {
        // Find all variants
        final existingVariants = await supabase
            .from('variants')
            .select('id')
            .inFilter('series_id', existingSeriesIds);
        final existingVariantIds =
            (existingVariants as List).map((v) => v['id'] as String).toList();
        
        if (existingVariantIds.isNotEmpty) {
            // Delete order line items that reference these variants
            // (Need to do this in batches if there are many)
            print('  ⚠ Deleting order line items that reference old Vectus variants...');
            for (var start = 0; start < existingVariantIds.length; start += 50) {
              final batch = existingVariantIds.sublist(
                start,
                start + 50 > existingVariantIds.length ? existingVariantIds.length : start + 50,
              );
              await supabase
                  .from('order_line_items')
                  .delete()
                  .inFilter('variant_id', batch);
            }
            print('  ✓ Cleared foreign key constraints (deleted order line items)');

            // Now delete variants
            for (var start = 0; start < existingSeriesIds.length; start += 50) {
                final batch = existingSeriesIds.sublist(
                  start,
                  start + 50 > existingSeriesIds.length ? existingSeriesIds.length : start + 50,
                );
                await supabase
                    .from('variants')
                    .delete()
                    .inFilter('series_id', batch);
            }
            print('  ✓ Deleted ${existingVariantIds.length} variants');
        }

        // Delete series
        await supabase.from('series').delete().eq('brand_id', brandId);
        print('  ✓ Deleted ${existingSeriesIds.length} series');
      }
    } else {
        print('  Vectus brand not found, creating...');
        brand = await supabase
            .from('brands')
            .insert({'name': 'Vectus'})
            .select()
            .single();
    }
    
    final brandId = brand['id'] as String;

    // ── Step 2: Parse CSV and build insert data ───────────────
    print('\n[2/4] Parsing CSV...');
    // Map from seriesName -> list of variant rows to insert
    final seriesVariants = <String, List<Map<String, dynamic>>>{};
    // Preserve order for series creation
    final seriesOrder = <String>[];

    for (var i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      // CSV: brand,series,variant_name,mrp,std_pkg_qty,hsn_code
      final parts = line.split(',');
      if (parts.length < 4) continue;

      final seriesName = parts[1].trim();
      final variantName = parts[2].trim();
      final mrpStr = parts[3].trim();
      final stdPkgStr = parts.length > 4 ? parts[4].trim() : '';
      final hsnCode = parts.length > 5 ? parts[5].trim() : '';

      final mrp = double.tryParse(mrpStr) ?? 0.0;
      if (mrp == 0.0 || variantName.isEmpty) continue;

      final stdPkg = int.tryParse(stdPkgStr) ?? 1;

      if (!seriesVariants.containsKey(seriesName)) {
        seriesVariants[seriesName] = [];
        seriesOrder.add(seriesName);
      }
      seriesVariants[seriesName]!.add({
        'name': variantName,
        'mrp': mrp,
        'std_pkg_qty': stdPkg,
        if (hsnCode.isNotEmpty) 'hsn_code': hsnCode,
      });
    }

    print('  ✓ Parsed ${seriesOrder.length} series, '
        '${seriesVariants.values.fold(0, (a, b) => a + b.length)} variants');

    // ── Step 3: Re-insert series and variants ─────────────────
    print('\n[3/4] Inserting series & variants...');
    int totalVariants = 0;

    for (final seriesName in seriesOrder) {
      // Create series
      final newSeries = await supabase.from('series').insert({
        'brand_id': brandId,
        'name': seriesName,
      }).select().single();
      final seriesId = newSeries['id'] as String;

      // Insert all variants for this series
      final variants = seriesVariants[seriesName]!
          .map((v) => {...v, 'series_id': seriesId})
          .toList();

      // Insert in batches of 50
      for (var start = 0; start < variants.length; start += 50) {
        final batch = variants.sublist(
          start,
          start + 50 > variants.length ? variants.length : start + 50,
        );
        await supabase.from('variants').insert(batch);
      }

      totalVariants += variants.length;
      print('  ✓ "${seriesName}" → ${variants.length} variants');
    }

    print('\n══════════════════════════════════════════════════');
    print('✅ Nuke & Re-import complete!');
    print('   Series   : ${seriesOrder.length}');
    print('   Variants : $totalVariants');
    print('══════════════════════════════════════════════════');
  } catch (e, st) {
    print('Error: $e\n$st');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
