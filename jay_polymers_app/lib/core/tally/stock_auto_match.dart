import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../../shared/models/models.dart';
import 'tally_client.dart';
import 'tally_master_matcher.dart';

typedef StockLink = Map<String, dynamic>;

String _key(String? value) =>
    (value ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

List<StockLink> planStockLinks(
  List<Variant> variants,
  List<TallyStockItem> items,
) {
  final byName = <String, List<TallyStockItem>>{};
  final guids = <String, int>{};
  final counts = <String, int>{};
  final taken = <String>{};
  final links = <StockLink>[];
  for (final item in items) {
    (byName[_key(item.name)] ??= []).add(item);
    guids.update(_key(item.guid), (n) => n + 1, ifAbsent: () => 1);
  }
  for (final v in variants) {
    counts.update(_key(v.name), (n) => n + 1, ifAbsent: () => 1);
    if (_key(v.tallyStockItemName).isNotEmpty) taken.add(_key(v.tallyGuid));
  }
  for (final v in variants) {
    final name = _key(v.name);
    if (name.isEmpty ||
        _key(v.tallyStockItemName).isNotEmpty ||
        counts[name] != 1) {
      continue;
    }
    final hits = byName[name];
    if (hits == null || hits.length != 1) continue;
    final item = hits.single;
    final guid = _key(item.guid);
    if (guid.isEmpty ||
        guids[guid] != 1 ||
        taken.contains(guid) ||
        (_key(v.tallyGuid).isNotEmpty && _key(v.tallyGuid) != guid) ||
        _key(item.baseUnits).isEmpty ||
        _key(item.baseUnits) != _key(v.tallyUnit) ||
        (_key(v.hsnCode).isNotEmpty &&
            _key(item.hsnCode).isNotEmpty &&
            _key(v.hsnCode) != _key(item.hsnCode))) {
      continue;
    }
    if (!TallyMasterMatcher.matchVariant(
      variant: v,
      items: hits,
      localDuplicateNameCount: 1,
    ).isAutoLinkSafe) {
      continue;
    }
    links.add({
      'id': v.id,
      'version': v.catalogVersion,
      'item': item.name,
      'guid': item.guid,
      'unit': item.baseUnits,
      'hsn': item.hsnCode,
    });
  }
  return links;
}

Future<int> saveStockLinks(
  List<StockLink> links,
  Future<dynamic> Function(List<StockLink>) save,
  void Function(int) progress,
) async {
  var saved = 0;
  for (var start = 0; start < links.length; start += 100) {
    final batch = links.sublist(
      start,
      start + 100 > links.length ? links.length : start + 100,
    );
    final count = await save(batch);
    if (count is! int || count < 0 || count > batch.length) {
      throw const FormatException('Invalid mapping result');
    }
    saved += count;
    progress(saved);
  }
  return saved;
}

String stockMatchError(Object error) {
  if (error is PostgrestException) {
    final code = error.code;
    if (code == 'PGRST202' || code == '42883' || code == 'PGRST203') {
      return 'Stock mapping function unavailable. Apply migration 047 and refresh the API schema. [$code]';
    }
    if (code == '21000' &&
        error.message.toLowerCase().contains(
          'update requires a where clause',
        )) {
      return 'Supabase blocked the catalog revision update [21000]. Ask the database owner to apply migration 048, then refresh and retry.';
    }
    if (code == '42501' || error.message.toLowerCase().contains('forbidden')) {
      return 'Check accountant or admin access and mapping permissions. [$code]';
    }
    if (error.message.contains('configuration changed')) {
      return 'Tally company or settings changed. Refresh Tally Sync.';
    }
    if (code == '57014') {
      return 'Database timed out. Refresh and retry Auto-Match.';
    }
    return 'Database could not save mappings [${code ?? "unknown"}]. Refresh before retrying.';
  }
  if (error is StateError) {
    return 'Refresh Tally Sync and check the selected company.';
  }
  return 'Check the connection and refresh before retrying. [${error.runtimeType}]';
}

/// Result of planning safe new Tally stock item creates (`Fix 5`).
/// Skips (with zero outbound creates) any variant that shares a normalized name
/// with another active catalog variant, matches any existing Tally stock item,
/// or collides with an already-mapped name/GUID.
class StockCreatePlan {
  final List<Variant> toCreate;
  final List<({Variant variant, String reason})> skipped;

  const StockCreatePlan({required this.toCreate, required this.skipped});
}

StockCreatePlan planSafeStockCreates(
  List<Variant> allVariants,
  List<TallyStockItem> tallyItems, {
  Iterable<String>? restrictToVariantIds,
}) {
  final scope = restrictToVariantIds?.toSet();
  final localNameCounts = <String, int>{};
  final takenNames = <String>{};
  final takenGuids = <String>{};
  final tallyByNormName = <String, List<TallyStockItem>>{};

  for (final item in tallyItems) {
    final k = _key(item.name);
    if (k.isNotEmpty) {
      (tallyByNormName[k] ??= []).add(item);
    }
  }

  for (final v in allVariants) {
    final k = _key(v.name);
    if (k.isNotEmpty) {
      localNameCounts[k] = (localNameCounts[k] ?? 0) + 1;
    }
    final mappedName = _key(v.tallyStockItemName);
    if (mappedName.isNotEmpty) {
      takenNames.add(mappedName);
      final g = _key(v.tallyGuid);
      if (g.isNotEmpty) takenGuids.add(g);
    }
  }

  final toCreate = <Variant>[];
  final skipped = <({Variant variant, String reason})>[];

  for (final v in allVariants) {
    if (scope != null && !scope.contains(v.id)) continue;
    if (_key(v.tallyStockItemName).isNotEmpty) continue;

    final nameKey = _key(v.name);
    if (nameKey.isEmpty) {
      skipped.add((variant: v, reason: 'Blank product name'));
      continue;
    }
    if ((localNameCounts[nameKey] ?? 0) > 1) {
      skipped.add((
        variant: v,
        reason: 'Duplicate catalog name across brands/series (${localNameCounts[nameKey]} items) — map to distinct Tally stock masters manually',
      ));
      continue;
    }
    final existingTally = tallyByNormName[nameKey] ?? const [];
    if (existingTally.length == 1) {
      skipped.add((
        variant: v,
        reason: 'Stock item "${existingTally.single.name}" already exists in Tally — link via Auto-Match or Map instead of creating a duplicate',
      ));
      continue;
    }
    if (existingTally.length > 1) {
      skipped.add((
        variant: v,
        reason: 'Ambiguous: ${existingTally.length} Tally stock items share name "${v.name}" — resolve manually',
      ));
      continue;
    }
    if (takenNames.contains(nameKey)) {
      skipped.add((
        variant: v,
        reason: 'Name already mapped to another catalog variant',
      ));
      continue;
    }
    final vGuid = _key(v.tallyGuid);
    if (vGuid.isNotEmpty && takenGuids.contains(vGuid)) {
      skipped.add((
        variant: v,
        reason: 'Tally GUID already mapped to another catalog variant',
      ));
      continue;
    }
    toCreate.add(v);
  }

  return StockCreatePlan(toCreate: toCreate, skipped: skipped);
}
