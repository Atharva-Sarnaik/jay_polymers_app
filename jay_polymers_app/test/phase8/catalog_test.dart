import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/shared/screens/variant_search_screen.dart';
import 'package:jay_polymers_app/core/catalog/catalog_csv.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

CatalogFile parse(String csv, {String fallback = ''}) =>
    CatalogFile.parse('sample.csv', utf8.encode(csv), fallbackBrand: fallback);

CatalogFile source(String path) {
  final file = File('../$path');
  return CatalogFile.parse(path, file.readAsBytesSync());
}

class _CatalogAdmin extends AuthNotifier {
  @override
  AuthState build() => const AuthState(role: AppRole.admin);
}

void main() {
  testWidgets(
    'Search opens the next page and distinguishes identical product names',
    (tester) async {
      final calls = <(String, int)>[];
      Variant product(String sku, String brand) => Variant(
        id: sku,
        sku: sku,
        catalogBrand: brand,
        catalogSeries: 'Series 1',
        name: 'Reducer',
        seriesId: 's',
        mrp: 20,
        createdAt: DateTime(2026),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(_CatalogAdmin.new),
            variantSearchProvider.overrideWith((ref, args) async {
              calls.add(args);
              return args.$2 == 0
                  ? List.generate(51, (i) => product('A-$i', 'Brand A'))
                  : [product('B-0', 'Brand B')];
            }),
          ],
          child: const MaterialApp(home: VariantSearchScreen()),
        ),
      );
      await tester.enterText(find.byType(TextField), 'Reducer');
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Brand A / Series 1 · SKU A-0'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(calls, contains(('Reducer', 1)));
      expect(
        find.textContaining('Brand B / Series 1 · SKU B-0'),
        findsOneWidget,
      );
      expect(find.text('Page 2'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous page'));
      await tester.pumpAndSettle();
      expect(find.text('Page 1'), findsOneWidget);
    },
  );

  test(
    'Canonical import preserves quoted names, SKU leading zeros, and package values',
    () {
      final batch = parse(
        '\uFEFFbrand,series,sku,variant_name,size,unit,mrp,std_pkg_qty,box_pkg_qty,hsn_code,gst_rate_pct\r\n'
        'Brand A,Series One,0007,"Valve, brass ""B""",90x75,Nos,"1,207.50",6,24,0123,12\r\n'
        'Brand B,Series One,0008,"Valve, brass ""B""",90x75,Nos,220,6,24,0123,12\r\n',
        fallback: 'Ignored',
      );
      expect(batch.publishable, isTrue);
      expect(batch.brands, {'Brand A', 'Brand B'});
      expect(batch.rows.first, containsPair('sku', '0007'));
      expect(batch.rows.first, containsPair('hsn_code', '0123'));
      expect(batch.rows.first, containsPair('mrp', 1207.50));
      expect(batch.rows.first, containsPair('name', 'Valve, brass "B"'));
      expect(batch.rows.first, containsPair('box_pkg_qty', '24'));
    },
  );

  test(
    'Missing required data and malformed last lines block the whole import',
    () {
      const header = 'brand,series,sku,variant_name,unit,mrp\n';
      const valid = 'A,Series,one,Pipe,Nos,11\n';
      for (final last in [
        'A,Series,two,Pipe,Nos,0',
        'A,Series,two,Pipe,Nos,12x',
        'A,Series,two,Pipe,Nos,1.001',
        'A,,two,Pipe,Nos,1',
        'Generic / Unspecified,Series,two,Pipe,Nos,1',
        'A,Series,two,Pipe,Nos',
        'A,Series,ONE,Pipe,Nos,1',
      ]) {
        expect(parse('$header$valid$last').publishable, isFalse, reason: last);
      }
      expect(
        () => parse('$header$valid"A,Series,two,Pipe,Nos,1'),
        throwsFormatException,
      );
    },
  );

  test('Fallback applies only when the source omits a brand column', () {
    final unlabelled = parse(
      'series,product_name,sku,unit,mrp\nSeries,Pipe,A1,Nos,25',
      fallback: 'Chosen',
    );
    expect(unlabelled.publishable, isTrue);
    expect(unlabelled.format, 'split-v1');
    final explicit = parse(
      'brand,series,Product Name,sku,unit,mrp\n,Series,Pipe,A1,Nos,25',
      fallback: 'Chosen',
    );
    expect(explicit.format, 'supplier-v1');
    expect(explicit.issues['Missing brand'], 1);
  });

  test(
    'All 21 bundled files parse with source identities and original conflicts',
    () {
      // Only the versioned supplier inputs belong to this regression fixture.
      final report = jsonDecode(
        File('../scripts/phase8/catalog_report.json').readAsStringSync(),
      ) as List;
      final files = report.map((entry) => File('../${entry['file']}')).toList();
      expect(files.map((file) => file.path).toSet(), hasLength(21));
      expect(files, hasLength(21));
      for (final file in files) {
        final parsed = CatalogFile.parse(file.path, file.readAsBytesSync());
        expect(parsed.rows, isNotEmpty, reason: file.path);
      }
      final consolidated = source(
        'jay-polymers-consolidated-inventory-2026-v2.csv',
      );
      expect(consolidated.rows, hasLength(1315));
      expect(consolidated.brands, hasLength(22));
      expect(consolidated.issues['Zero MRP'], 5);
      expect(consolidated.issues['Generic brand'], greaterThan(0));
      final kisan = source('data/kisan_catalog_final.csv');
      expect(kisan.conflicts.values.single, [909, 912]);
      expect(kisan.rows[907]['mrp'], 207.50);
      expect(kisan.rows[910]['mrp'], 281.50);
      final old = source('data/procuct_catalog_kisan.csv');
      expect(old.issues['Missing series'], 936);
      expect(old.conflicts, hasLength(189));
      expect(
        source('data/jay_polymers_full_catalog.csv').issues['Zero MRP'],
        5280,
      );
    },
  );

  test(
    'Search results preserve brand, series, SKU and version for editing',
    () {
      final variant = Variant.fromJson({
        'id': 'v',
        'series_id': 's',
        'name': 'Reducer tee',
        'mrp': 50,
        'created_at': '2026-06-01',
        'catalog_version': 8,
        'sku': 'A-007',
        'series': {
          'name': 'Pipes',
          'brands': {'name': 'Supplier A'},
        },
      });
      expect(variant.catalogBrand, 'Supplier A');
      expect(variant.catalogSeries, 'Pipes');
      expect(variant.sku, 'A-007');
      expect(variant.catalogVersion, 8);
    },
  );
}
