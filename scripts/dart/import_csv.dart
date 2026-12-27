import 'dart:convert';
import 'dart:io';

import 'package:supabase/supabase.dart';
import 'local_target.dart';

void main(List<String> args) async {
  final operator = localOperator(args);
  final supabase = SupabaseClient(supabaseUrl, supabaseKey);
  try {
    await supabase.auth.signInWithPassword(
      email: operator.email,
      password: operator.password,
    );
    print('Login successful!');

    // Read CSV
    final file = File.fromUri(Platform.script.resolve('../../data/product_catalog_vectus.csv'));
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
  } catch (error) {
    stderr.writeln('Local catalog operation failed (${error.runtimeType}).');
    exitCode = 1;
  } finally {
    await supabase.dispose();
  }
}
