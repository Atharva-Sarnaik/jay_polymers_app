// insert_missing_vectus.dart — Inserts missing catalog items and new series (Wave, Alpha, Presto)
// Run: dart run insert_missing_vectus.dart admin@test.com password123
import 'dart:io';
import 'package:supabase/supabase.dart';

const supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
const supabaseKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

final missingVariants = <String, double>{
  'Sonic|Washing Machine Cock': 340,
  'Sonic|Center Hole Mixer': 1940,
  'Eco|Washing Machine Cock': 140,
  'Eco|2 Way Bib Cock': 435,
  'Renova|Washing Machine Cock': 380,
  'Renova|Wall Mixer Non-Telephonic': 1928,
  'Renova|Center Hole Mixer': 2200,
  'Aqua|Washing Machine Tap': 330,
  'Aqua|Centre Hole Mixer': 2060,
  'Rhino|Bib Cock Nozzel Body': 220,
  'Rhino|Washing Machine Cock': 220,
  'Maria|Maria Single Lever Basin Mixer Tall Body': 1900,
};

final newSeriesData = {
  'Wave': {
    'Angle Cock': 390,
    'Bib Cock': 390,
    'Bib Cock Nozzel Body': 410,
    'Long Bib Cock': 440,
    'Pillar Cock': 610,
    'Washing Machine Cock': 410,
    '2 Way Angle Cock': 710,
    '2 Way Bib Cock': 730,
    'Sink Cock (W/M)': 870,
    'Swan Neck (T/M)': 890,
    'Wall Mixer Non-Telephonic': 2030,
    'Sink Mixer': 2030,
    'Center Hole Mixer': 2210,
    'Wall Mixer with L-Bend': 2390,
  },
  'Alpha': {
    'Angle Cock': 400,
    'Bib Cock': 400,
    'Bib Cock Nozzel Body': 420,
    'Long Bib Cock': 450,
    'Pillar Cock': 620,
    'Washing Machine Cock': 420,
    '2 Way Angle Cock': 720,
    '2 Way Bib Cock': 740,
    'Sink Cock (W/M)': 880,
    'Swan Neck (T/M)': 900,
    'Sink Mixer': 2040,
    'Center Hole Mixer': 2220,
    'Wall Mixer with L-Bend': 2400,
  },
  'Presto': {
    'Angle Cock': 190,
    'Bib Cock': 200,
    'Bib Cock Nozzel Body': 220,
    'Long Bib Cock': 230,
    'Pillar Cock': 310,
    'Angle Cock (Blue - Box Pkg)': 190,
    'Bib Cock (Blue - Box Pkg)': 200,
    'Bib Cock Nozzel Body (Blue - Box Pkg)': 220,
    'Long Bib Cock (Blue - Box Pkg)': 230,
    'Pillar Cock (Blue - Box Pkg)': 310,
    'Washing Machine Cock': 220,
    '2 Way Angle Cock': 520,
    '2 Way Bib Cock': 540,
    'Sink Cock (W/M)': 520,
    'Swan Neck (T/M)': 540,
  }
};

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run insert_missing_vectus.dart <admin_email> <admin_password>');
    exit(1);
  }

  final supabase = SupabaseClient(supabaseUrl, supabaseKey);

  try {
    await supabase.auth.signInWithPassword(email: args[0], password: args[1]);
    print('Login successful!');

    // Get Vectus brand
    final brand = await supabase
        .from('brands')
        .select('id')
        .eq('name', 'Vectus')
        .single();
    final brandId = brand['id'] as String;

    // Load existing series
    final existingSeries = await supabase
        .from('series')
        .select('id, name')
        .eq('brand_id', brandId);
    final seriesMap = <String, String>{};
    for (final s in existingSeries) {
      seriesMap[s['name'] as String] = s['id'] as String;
    }

    int insertedVariants = 0;
    int insertedSeries = 0;

    // 1. Insert missing variants into existing series
    for (final entry in missingVariants.entries) {
      final parts = entry.key.split('|');
      final seriesName = parts[0];
      final variantName = parts[1];
      final mrp = entry.value;

      var seriesId = seriesMap[seriesName];
      if (seriesId == null) {
        // Create series if it doesn't exist
        print('Creating series "$seriesName"...');
        final res = await supabase.from('series').insert({
          'brand_id': brandId,
          'name': seriesName,
        }).select().single();
        seriesId = res['id'] as String;
        seriesMap[seriesName] = seriesId;
        insertedSeries++;
      }

      // Check if variant already exists
      final check = await supabase
          .from('variants')
          .select('id')
          .eq('series_id', seriesId)
          .eq('name', variantName)
          .maybeSingle();

      if (check == null) {
        await supabase.from('variants').insert({
          'series_id': seriesId,
          'name': variantName,
          'mrp': mrp,
          'std_pkg_qty': 1,
        });
        print('  + Inserted missing "$variantName" in "$seriesName"');
        insertedVariants++;
      }
    }

    // 2. Insert new series and their variants
    for (final entry in newSeriesData.entries) {
      final seriesName = entry.key;
      final variants = entry.value;

      var seriesId = seriesMap[seriesName];
      if (seriesId == null) {
        print('Creating NEW series "$seriesName"...');
        final res = await supabase.from('series').insert({
          'brand_id': brandId,
          'name': seriesName,
        }).select().single();
        seriesId = res['id'] as String;
        seriesMap[seriesName] = seriesId;
        insertedSeries++;
      }

      for (final vEntry in variants.entries) {
        final variantName = vEntry.key;
        final mrp = vEntry.value;

        // Check if variant already exists
        final check = await supabase
            .from('variants')
            .select('id')
            .eq('series_id', seriesId)
            .eq('name', variantName)
            .maybeSingle();

        if (check == null) {
          await supabase.from('variants').insert({
            'series_id': seriesId,
            'name': variantName,
            'mrp': mrp,
            'std_pkg_qty': 1,
          });
          print('  + Inserted NEW "$variantName" in "$seriesName"');
          insertedVariants++;
        }
      }
    }

    print('\n══════════════════════════════════════════════════');
    print('✅ Done!');
    print('   New Series inserted   : $insertedSeries');
    print('   New Variants inserted : $insertedVariants');
    print('══════════════════════════════════════════════════');

  } catch (e, st) {
    print('Error: $e\n$st');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
