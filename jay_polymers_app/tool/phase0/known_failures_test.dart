import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:flutter_test/flutter_test.dart';

/// Remaining unresolved baseline regression probes (Phase 1 probes P01-P11
/// have been resolved and moved to `test/phase1_regression_test.dart`).
void main() {
  test(
    'P12 import inputs must have unambiguous prices per normalized key',
    () async {
      final files = [
        ...Directory('../data').listSync(recursive: true),
        ...Directory('..').listSync(),
      ].whereType<File>().where((f) => f.path.endsWith('.csv'));
      int count = 0;
      final conflicts = <String, int>{};
      for (final f in files) {
        final rows = const CsvDecoder().convert(
          utf8.decode(f.readAsBytesSync()),
        );
        final h = rows.first
            .map((e) => e.toString().trim().toLowerCase())
            .toList();
        if (!['product name', 'series', 'mrp'].every(h.contains)) continue;
        count++;
        final keys = <String, Set<double>>{};
        for (final row in rows.skip(1)) {
          String get(String field) =>
              row[h.indexOf(field)].toString().trim().toLowerCase();
          String n = get('product name'),
              s = h.contains('size') ? get('size') : '';
          if (n.isEmpty) continue;
          if (s.isNotEmpty && !n.contains(s)) n += ' - $s';
          keys
              .putIfAbsent("${get('series')}|$n", () => {})
              .add(double.tryParse(get('mrp').replaceAll(',', '')) ?? 0);
        }
        final ambiguous = keys.values.where((s) => s.length > 1).length;
        if (ambiguous > 0) conflicts[f.path] = ambiguous;
      }
      expect(count, greaterThan(0));
      expect(conflicts, isEmpty);
    },
  );
}
