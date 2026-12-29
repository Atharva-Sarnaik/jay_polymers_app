import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestFilterBuilder;
import 'supabase_client.dart';

typedef RowData = Map<String, dynamic>;

/// A short response can be an API cap. Only an empty page proves exhaustion.
Future<List<RowData>> collectPages(
  Future<List<RowData>> Function(String?) fetch, {
  String key = 'id',
  String? sortBy,
}) async {
  final result = <RowData>[];
  String? cursor;
  while (true) {
    final batch = await fetch(cursor);
    if (batch.isEmpty) break;
    for (final row in batch) {
      final id = row[key] as String;
      if (cursor != null && id.compareTo(cursor) <= 0)
        throw StateError('Incomplete page');
      cursor = id;
      result.add(row);
    }
  }
  if (sortBy != null)
    result.sort((a, b) {
      final c = (a[sortBy] ?? '').toString().toLowerCase().compareTo(
        (b[sortBy] ?? '').toString().toLowerCase(),
      );
      return c != 0 ? c : (a[key] as String).compareTo(b[key] as String);
    });
  return result;
}

Future<List<RowData>> allRows(
  PostgrestFilterBuilder<List<RowData>> query, {
  String key = 'id',
  String? sortBy,
}) => collectPages(
  (cursor) async {
    final page = cursor == null ? query : query.gt(key, cursor);
    return await page.order(key, ascending: true).limit(250);
  },
  key: key,
  sortBy: sortBy,
);

Future<List<RowData>> seriesVariants(
  String seriesId, {
  bool activeOnly = true,
}) async {
  var query = supabase
      .from('variants')
      .select('*, series(hero_image_url), variant_spec_attributes(*)')
      .eq('series_id', seriesId)
      .isFilter('archived_at', null);
  if (activeOnly) query = query.eq('is_active', true);
  final rows = await allRows(query, sortBy: 'name');
  final prices = await allRows(
    supabase
        .from('variants_with_current_discount')
        .select('id,current_discount_rate')
        .eq('series_id', seriesId),
  );
  final rates = {for (final p in prices) p['id']: p['current_discount_rate']};
  for (final row in rows) {
    row['current_discount_rate'] = rates[row['id']] as num;
  }
  return rows;
}
