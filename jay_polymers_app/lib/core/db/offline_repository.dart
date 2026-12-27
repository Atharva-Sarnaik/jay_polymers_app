import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../shared/models/models.dart';
import 'local_database.dart';

class OfflineOrderBundle {
  final LocalOrder order;
  final List<LocalOrderLineItem> items;

  const OfflineOrderBundle({required this.order, required this.items});
}

class OfflineRepository {
  OfflineRepository._();

  static AppDatabase get _db => LocalDatabase.instance.db;

  // ── Catalog Caching ──────────────────────────────────────────

  static Future<void> cacheBrands(List<Brand> brands) async {
    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(
        _db.localBrands,
        brands
            .map((b) => LocalBrandsCompanion.insert(
                  id: b.id,
                  name: b.name,
                  logoUrl: Value(b.logoUrl),
                  cachedAt: Value(DateTime.now()),
                ))
            .toList(),
      );
    });
  }

  static Future<List<Brand>> getCachedBrands() async {
    final rows = await (_db.select(_db.localBrands)
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return rows
        .map((r) => Brand(
              id: r.id,
              name: r.name,
              logoUrl: r.logoUrl,
              createdAt: r.cachedAt,
            ))
        .toList();
  }

  static Future<void> cacheSeries(List<Series> seriesList) async {
    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(
        _db.localSeries,
        seriesList
            .map((s) => LocalSeriesCompanion.insert(
                  id: s.id,
                  brandId: s.brandId,
                  name: s.name,
                  heroImageUrl: Value(s.heroImageUrl),
                  cachedAt: Value(DateTime.now()),
                ))
            .toList(),
      );
    });
  }

  static Future<List<Series>> getCachedSeries(String brandId) async {
    final rows = await (_db.select(_db.localSeries)
          ..where((t) => t.brandId.equals(brandId))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return rows
        .map((r) => Series(
              id: r.id,
              brandId: r.brandId,
              name: r.name,
              heroImageUrl: r.heroImageUrl,
              createdAt: r.cachedAt,
            ))
        .toList();
  }

  static Future<void> cacheVariants(List<Variant> variants) async {
    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(
        _db.localVariants,
        variants
            .map((v) => LocalVariantsCompanion.insert(
                  id: v.id,
                  seriesId: v.seriesId,
                  name: v.name,
                  mrp: v.mrp,
                  stdPkgQty: Value(v.stdPkgQty),
                  boxPkgQty: Value(v.boxPkgQty),
                  hsnCode: Value(v.hsnCode),
                  currentDiscountRate: Value(v.currentDiscountRate),
                  cachedAt: Value(DateTime.now()),
                ))
            .toList(),
      );
    });
  }

  static Future<List<Variant>> getCachedVariants(String seriesId) async {
    final rows = await (_db.select(_db.localVariants)
          ..where((t) => t.seriesId.equals(seriesId))
          ..orderBy([(t) => OrderingTerm.asc(t.name)]))
        .get();
    return rows
        .map((r) => Variant(
              id: r.id,
              seriesId: r.seriesId,
              name: r.name,
              mrp: r.mrp,
              stdPkgQty: r.stdPkgQty,
              boxPkgQty: r.boxPkgQty,
              hsnCode: r.hsnCode,
              currentDiscountRate: r.currentDiscountRate,
              createdAt: r.cachedAt,
            ))
        .toList();
  }

  // ── Offline Orders ───────────────────────────────────────────

  static const _draftOwnersKey = 'offline_draft_owners_v1';

  static Future<void> _recordDraftOwner(String localId, String? ownerUserId) async {
    if (ownerUserId == null || ownerUserId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_draftOwnersKey);
      final map = raw == null || raw.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      map[localId] = ownerUserId;
      await prefs.setString(_draftOwnersKey, jsonEncode(map));
    } catch (_) {}
  }

  static Future<String?> getDraftOwner(String localId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_draftOwnersKey);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return map[localId] as String?;
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveOfflineOrder({
    required String localId,
    required String customerId,
    required String customerName,
    required List<CartItem> items,
    String? ownerUserId,
  }) async {
    if (items.isEmpty) {
      throw ArgumentError('Cannot save an empty offline order.');
    }
    await _db.transaction(() async {
      await _db.into(_db.localOrders).insert(
            LocalOrdersCompanion.insert(
              id: localId,
              customerId: customerId,
              customerName: customerName,
              status: const Value('SUBMITTED'),
              pendingSync: const Value(true),
            ),
          );

      await _db.batch((batch) {
        batch.insertAll(
          _db.localOrderLineItems,
          items.asMap().entries.map((entry) {
            final idx = entry.key;
            final ci = entry.value;
            return LocalOrderLineItemsCompanion.insert(
              id: '${localId}_$idx',
              orderId: localId,
              variantId: ci.variant.id,
              variantName: ci.variant.name,
              seriesName: '',
              brandName: '',
              qty: ci.qty,
              mrpSnapshot: ci.variant.mrp,
              stdDiscountRateSnapshot: Value(ci.variant.currentDiscountRate),
            );
          }).toList(),
        );
      });
    });
    await _recordDraftOwner(localId, ownerUserId);
  }

  static Future<List<OfflineOrderBundle>> getPendingOrders() async {
    final orders = await (_db.select(_db.localOrders)
          ..where((t) => t.pendingSync.equals(true))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();

    final bundles = <OfflineOrderBundle>[];
    for (final order in orders) {
      final items = await (_db.select(_db.localOrderLineItems)
            ..where((t) => t.orderId.equals(order.id)))
          .get();
      bundles.add(OfflineOrderBundle(order: order, items: items));
    }
    return bundles;
  }

  static Stream<int> watchPendingSyncCount() {
    return (_db.select(_db.localOrders)
          ..where((t) => t.pendingSync.equals(true)))
        .watch()
        .map((rows) => rows.length);
  }

  static Future<void> markOrderSynced(String localId, String remoteId) async {
    await (_db.update(_db.localOrders)..where((t) => t.id.equals(localId)))
        .write(
      LocalOrdersCompanion(
        pendingSync: const Value(false),
        remoteId: Value(remoteId),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }
}
