import 'dart:convert';
import 'package:csv/csv.dart';

typedef CatalogRow = Map<String, dynamic>;

class CatalogFile {
  final String file;
  final String format;
  final List<CatalogRow> rows;
  final Map<String, List<int>> conflicts;
  CatalogFile(this.file, this.format, this.rows, this.conflicts);

  bool get publishable =>
      rows.isNotEmpty && rows.every((r) => r['errors'].isEmpty);
  Map<String, int> get issues {
    final counts = <String, int>{};
    for (final row in rows) {
      for (final error in row['errors']) {
        counts[error] = (counts[error] ?? 0) + 1;
      }
    }
    return counts;
  }

  Set<String> get brands =>
      rows.map((r) => r['brand'] as String).where((s) => s.isNotEmpty).toSet();

  factory CatalogFile.parse(
    String file,
    List<int> bytes, {
    String fallbackBrand = '',
  }) {
    final input = utf8.decode(bytes).replaceFirst(RegExp(r'^\uFEFF'), '');
    _validateQuotes(input);
    final records = const CsvDecoder(
      fieldDelimiter: ',',
      dynamicTyping: false,
    ).convert(input);
    if (records.length < 2) {
      throw const FormatException(
        'Expected a header and at least one product.',
      );
    }
    final headers = records.first
        .map((e) => e.toString().trim().toLowerCase())
        .toList();
    const aliases = ['product name', 'product_name', 'variant_name'];
    final names = headers.where(aliases.contains).toList();
    if (names.length != 1 ||
        !headers.contains('series') ||
        !headers.contains('mrp') ||
        headers.toSet().length != headers.length ||
        headers.contains('')) {
      throw const FormatException('Missing or ambiguous catalog headers.');
    }
    final family = names.single;
    final format = const {
      'product name': 'supplier-v1',
      'product_name': 'split-v1',
      'variant_name': 'catalog-v1',
    }[family]!;
    final rows = <CatalogRow>[];
    final keys = <String, List<int>>{};
    final skus = <String, List<int>>{};
    for (int i = 1; i < records.length; i++) {
      final raw = records[i];
      final errors = <String>[];
      if (raw.length != headers.length) errors.add('Column count');
      String cell(String key) {
        final index = headers.indexOf(key);
        return index < 0 || index >= raw.length
            ? ''
            : raw[index].toString().trim();
      }

      final brand = headers.contains('brand')
          ? cell('brand')
          : fallbackBrand.trim();
      final series = cell('series'),
          name = cell(family),
          size = cell('size'),
          sku = cell('sku');
      if (brand.isEmpty) errors.add('Missing brand');
      if (RegExp(
        r'^(generic\b|unspecified\b|unknown\b)',
        caseSensitive: false,
      ).hasMatch(brand)) {
        errors.add('Generic brand');
      }
      if (series.isEmpty) errors.add('Missing series');
      if (name.isEmpty) errors.add('Missing product');
      if (sku.isEmpty) errors.add('Missing SKU');
      final price = cell('mrp');
      final valid = RegExp(
        r'^(?:\d+|\d{1,3}(?:,\d{3})+|\d{1,2}(?:,\d{2})+,\d{3})(?:\.\d{1,2})?$',
      ).hasMatch(price);
      final amount = valid ? double.tryParse(price.replaceAll(',', '')) : null;
      if (amount == null || !amount.isFinite || amount >= 10000000000) {
        errors.add('Invalid MRP');
      } else if (amount == 0) {
        errors.add('Zero MRP');
      }
      for (final key in ['std_pkg_qty', 'box_pkg_qty']) {
        if (cell(key).isNotEmpty &&
            (!RegExp(r'^[1-9]\d{0,8}$').hasMatch(cell(key)))) {
          errors.add('Invalid $key');
        }
      }
      final gst = cell('gst_rate_pct');
      if (gst.isNotEmpty &&
          (!RegExp(r'^\d{1,2}(\.\d{1,2})?$').hasMatch(gst) ||
              double.parse(gst) > 28)) {
        errors.add('Invalid GST');
      }
      final unit = cell('unit').isEmpty ? cell('tally_unit') : cell('unit');
      if (unit.isEmpty) errors.add('Missing unit');
      final row = <String, dynamic>{
        'row': i + 1,
        'brand': brand,
        'series': series,
        'name': name,
        'size': size,
        'sku': sku,
        'mrp': amount,
        'unit': unit,
        'hsn_code': cell('hsn_code'),
        'gst_rate_pct': gst,
        'std_pkg_qty': cell('std_pkg_qty'),
        'box_pkg_qty': cell('box_pkg_qty'),
        'source_file': cell('source_file'),
        'original_name': cell('original_name'),
        'raw': Map.fromIterables(
          headers.take(raw.length),
          raw.take(headers.length),
        ),
        'errors': errors,
      };
      rows.add(row);
      final normalized = name.toLowerCase();
      final withSize = size.isEmpty || normalized.contains(size.toLowerCase())
          ? normalized
          : '$normalized - ${size.toLowerCase()}';
      final key = '${brand.toLowerCase()}|${series.toLowerCase()}|$withSize';
      (keys[key] ??= []).add(i - 1);
      if (sku.isNotEmpty) (skus[sku.toLowerCase()] ??= []).add(i - 1);
    }
    final conflicts = <String, List<int>>{};
    for (final entry in keys.entries) {
      final indexes = entry.value;
      if (indexes.length < 2) continue;
      if (indexes.every((i) => rows[i]['sku'] != '') &&
          indexes
                  .map((i) => rows[i]['sku'].toString().toLowerCase())
                  .toSet()
                  .length ==
              indexes.length) {
        continue;
      }
      if (indexes.map((i) => rows[i]['mrp']).toSet().length > 1) {
        conflicts[entry.key] = indexes.map((i) => i + 2).toList();
        for (final i in indexes) {
          rows[i]['errors'].add('Conflicting MRP');
        }
      }
    }
    for (final group in skus.values.where((v) => v.length > 1)) {
      for (final i in group) {
        rows[i]['errors'].add('Duplicate SKU');
      }
    }
    return CatalogFile(file, format, rows, conflicts);
  }
}

/// The decoder accepts unclosed quotes. Reject them before previewing a batch.
void _validateQuotes(String input) {
  var inQuotes = false;
  var fieldStart = true;
  var closedQuote = false;
  for (var index = 0; index < input.length; index++) {
    final char = input[index];
    if (inQuotes) {
      if (char == '"') {
        if (index + 1 < input.length && input[index + 1] == '"') {
          index++;
        } else {
          inQuotes = false;
          closedQuote = true;
        }
      }
    } else if (char == ',' || char == '\r' || char == '\n') {
      fieldStart = true;
      closedQuote = false;
    } else if (fieldStart && char == '"') {
      inQuotes = true;
      fieldStart = false;
    } else if (closedQuote && char.trim().isNotEmpty) {
      throw const FormatException('Unexpected text after a quoted field.');
    } else {
      fieldStart = false;
    }
  }
  if (inQuotes) throw const FormatException('Unclosed quoted CSV field.');
}
