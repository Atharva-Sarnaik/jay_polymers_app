import 'dart:convert';
import 'dart:io';

import 'package:supabase/supabase.dart';

// IMPORTANT: Replace these with your actual Supabase URL and Anon Key
const supabaseUrl = 'YOUR_URL';
const supabaseKey = 'YOUR_ANON_KEY';

void main(List<String> args) async {
  if (args.length < 2) {
    print('Usage: dart run import_csv.dart <admin_email> <admin_password>');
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

    // Read CSV
    final file = File('jay_polymers_app/product_catalog_vectus.csv');
    if (!await file.exists()) {
      print('CSV not found at ${file.path}');
      exit(1);
    }

    final lines = await file.readAsLines();
    if (lines.isEmpty) {
      print('CSV is empty');
      exit(1);
    }

    // Ensure Vectus brand exists
    print('Ensuring Brand "Vectus" exists...');
    var brand = await supabase.from('brands').select().eq('name', 'Vectus').maybeSingle();
    if (brand == null) {
      final res = await supabase.from('brands').insert({'name': 'Vectus'}).select().single();
      brand = res;
    }
    final brandId = brand['id'];

    print('Parsing CSV...');
    // Skip header (line 0)
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.trim().isEmpty) continue;

      // Simple CSV split (assuming no commas inside quotes for this specific dataset based on preview)
      final parts = line.split(',');
      if (parts.length < 3) continue;

      final seriesName = parts[0].trim();
      var productName = parts[1].trim();
      final mrpStr = parts[2].trim();
      final size = parts.length > 3 ? parts[3].trim() : '';

      final mrp = double.tryParse(mrpStr) ?? 0.0;
      if (mrp == 0.0) continue;

      if (size.isNotEmpty) {
        productName = '$productName ($size)';
      }

      // Ensure Series exists
      var series = await supabase
          .from('series')
          .select()
          .eq('brand_id', brandId)
          .eq('name', seriesName)
          .maybeSingle();

      if (series == null) {
        series = await supabase.from('series').insert({
          'brand_id': brandId,
          'name': seriesName,
        }).select().single();
        print('Created new series: $seriesName');
      }

      final seriesId = series['id'];

      // Insert Variant
      await supabase.from('variants').insert({
        'series_id': seriesId,
        'name': productName,
        'standard_package': 1,
        'mrp': mrp,
      });

      if (i % 10 == 0) {
        print('Imported $i / ${lines.length - 1} items...');
      }
    }

    print('Bulk import completed successfully!');
  } catch (e) {
    print('Error: $e');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
