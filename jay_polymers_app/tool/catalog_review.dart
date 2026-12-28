import 'dart:io';
import 'dart:convert';
import 'package:jay_polymers_app/core/catalog/catalog_csv.dart';

void main(List<String> args) {
  if (args.length != 3 || args.first != '--dry-run' || args[1] != '--root') {
    stderr.writeln('Usage: dart tool/catalog_review.dart --dry-run --root ..');
    exitCode = 64;
    return;
  }
  final root = Directory(args.last);
  final data = Directory('${root.path}/data');
  final files =
      [
            ...data.listSync(recursive: true, followLinks: false),
            ...root.listSync(followLinks: false),
          ]
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.csv'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (files.isEmpty) throw StateError('No CSV inputs in this target');
  final reports = <Object>[];
  for (final file in files) {
    final name = file.path
        .substring(root.path.length + 1)
        .replaceAll('\\', '/');
    try {
      final batch = CatalogFile.parse(name, file.readAsBytesSync());
      reports.add({
        'file': name,
        'format': batch.format,
        'rows': batch.rows.length,
        'brands': batch.brands.toList()..sort(),
        'issues': batch.issues,
        'status': batch.publishable ? 'Ready for preview' : 'Hold',
        'conflicting_keys': batch.conflicts.length,
        'conflicts': {
          for (final entry in batch.conflicts.entries)
            entry.key: [
              for (final number in entry.value)
                {'row': number, 'mrp': batch.rows[number - 2]['mrp']},
            ],
        },
      });
    } on FormatException catch (e) {
      reports.add({'file': name, 'status': 'Rejected', 'error': e.message});
    }
  }
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(reports));
}
