import 'dart:convert';
import 'dart:io';

import 'package:supabase/supabase.dart';

// Automatically pulled from your config!
const supabaseUrl = 'https://rhyayyhodpsrzmqnlhvi.supabase.co';
const supabaseKey = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InJoeWF5eWhvZHBzcnptcW5saHZpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODYwNzU4MjQsImV4cCI6MjEwMTY1MTgyNH0.dSTGFCon2IHkvX-0kjumI3z5Dp_DT9GAlNwKFYrXb8c';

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

    final file = File('product_catalog_vectus.csv');
    if (!await file.exists()) {
      print('CSV not found at ${file.path}');
      exit(1);
    }

    final lines = await file.readAsLines();

    print('Ensuring Brand "Vectus" exists...');
    var brand = await supabase.from('brands').select().eq('name', 'Vectus').maybeSingle();
    if (brand == null) {
      brand = await supabase.from('brands').insert({'name': 'Vectus'}).select().single();
    }
    final brandId = brand['id'];

    print('Parsing CSV (${lines.length - 1} items)...');
    
    // Skip header
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      if (line.trim().isEmpty) continue;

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

      await supabase.from('variants').insert({
        'series_id': series['id'],
        'name': productName,
        'std_pkg_qty': 1,
        'mrp': mrp,
      });

      if (i % 25 == 0) print('Imported $i items...');
    }

    print('Bulk import COMPLETED successfully!');
  } catch (e) {
    print('Error: $e');
  } finally {
    supabase.dispose();
    exit(0);
  }
}
