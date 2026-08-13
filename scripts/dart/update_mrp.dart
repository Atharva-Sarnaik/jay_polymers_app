// update_mrp.dart — Updates MRP of existing Vectus variants from catalog CSV
// Run: dart run update_mrp.dart <admin_email> <admin_password>
import 'dart:io';
import 'package:supabase/supabase.dart';

const supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
const supabaseKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run update_mrp.dart <admin_email> <admin_password>');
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
      print('CSV not found at ${file.path}');
      exit(1);
    }

    final lines = await file.readAsLines();
    if (lines.isEmpty) {
      print('CSV is empty');
      exit(1);
    }

    // Get Vectus brand
    final brand = await supabase
        .from('brands')
        .select()
        .eq('name', 'Vectus')
        .maybeSingle();
    if (brand == null) {
      print('ERROR: Vectus brand not found in database!');
      exit(1);
    }
    final brandId = brand['id'];
    print('Found Vectus brand (id: $brandId)');

    // Load all series for Vectus
    final allSeries = await supabase
        .from('series')
        .select('id, name')
        .eq('brand_id', brandId);
    final seriesMap = <String, String>{};
    for (final s in allSeries) {
      seriesMap[s['name'] as String] = s['id'] as String;
    }
    print('Loaded ${seriesMap.length} series from database.');

    // Load all variants for Vectus (join via series)
    final seriesIds = seriesMap.values.toList();
    final allVariants = await supabase
        .from('variants')
        .select('id, name, series_id, mrp')
        .inFilter('series_id', seriesIds);

    // Build lookup: seriesId + variantName -> variantId, currentMRP
    final variantMap = <String, Map<String, dynamic>>{};
    for (final v in allVariants) {
      final key = '${v['series_id']}|${(v['name'] as String).toLowerCase().trim()}';
      variantMap[key] = v;
    }
    print('Loaded ${variantMap.length} variants from database.');

    int updated = 0;
    int notFound = 0;
    int skipped = 0;
    final notFoundList = <String>[];

    // Skip header row (line 0)
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;

      // CSV: brand,series,variant_name,mrp,std_pkg_qty,hsn_code
      final parts = line.split(',');
      if (parts.length < 4) continue;

      final seriesName = parts[1].trim();
      final variantName = parts[2].trim();
      final mrpStr = parts[3].trim();

      final newMrp = double.tryParse(mrpStr);
      if (newMrp == null || newMrp == 0) continue;

      // Find the series
      final seriesId = seriesMap[seriesName];
      if (seriesId == null) {
        notFoundList.add('Series not found: "$seriesName"');
        notFound++;
        continue;
      }

      // Find the variant by series + name (case-insensitive)
      final key = '$seriesId|${variantName.toLowerCase().trim()}';
      final existingVariant = variantMap[key];

      if (existingVariant == null) {
        notFoundList.add('Variant not found: "$variantName" in series "$seriesName"');
        notFound++;
        continue;
      }

      final currentMrp = (existingVariant['mrp'] as num).toDouble();
      if (currentMrp == newMrp) {
        skipped++;
        continue;
      }

      // Update MRP
      await supabase
          .from('variants')
          .update({'mrp': newMrp})
          .eq('id', existingVariant['id'] as String);

      print(
          '  ✓ Updated "$variantName" [${seriesName}]: ₹$currentMrp → ₹$newMrp');
      updated++;
    }

    print('\n══════════════════════════════════════════');
    print('✅ Done! Results:');
    print('   Updated  : $updated variants');
    print('   Skipped  : $skipped (MRP already correct)');
    print('   Not Found: $notFound');
    if (notFoundList.isNotEmpty) {
      print('\n── Not found (first 20) ──');
      for (final msg in notFoundList.take(20)) {
        print('  ⚠ $msg');
      }
    }
    print('══════════════════════════════════════════');
  } catch (e, st) {
    print('Error: $e\n$st');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
