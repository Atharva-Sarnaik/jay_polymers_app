import 'dart:convert';
import 'dart:math';
import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../shared/models/models.dart';
import '../config/app_config.dart';
import '../supabase/order_submission_service.dart';
import 'local_database.dart';

class OfflineOrderRecord {
  final String id;
  final String customerId;
  final String customerName;
  final String status;
  final bool pendingSync;
  final String? remoteId;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String environment;
  final String? ownerUserId;
  final String syncState;
  final String? notes;
  final String? payloadHash;
  final int attemptCount;
  final DateTime? nextRetryAt;
  final String? leaseOwner;
  final DateTime? leaseExpiresAt;
  final int claimGeneration;
  final String? lastError;
  final DateTime? clientCreatedAt;
  final int? expectedPayablePaise;

  const OfflineOrderRecord({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.status,
    required this.pendingSync,
    this.remoteId,
    required this.createdAt,
    required this.updatedAt,
    required this.environment,
    this.ownerUserId,
    required this.syncState,
    this.notes,
    this.payloadHash,
    this.attemptCount = 0,
    this.nextRetryAt,
    this.leaseOwner,
    this.leaseExpiresAt,
    this.claimGeneration = 0,
    this.lastError,
    this.clientCreatedAt,
    this.expectedPayablePaise,
  });

  static DateTime _parseEpochMs(Object? raw) {
    if (raw is int) {
      // Drift v1 stored seconds or milliseconds depending on platform
      return raw > 100000000000
          ? DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true)
          : DateTime.fromMillisecondsSinceEpoch(raw * 1000, isUtc: true);
    }
    return DateTime.now().toUtc();
  }

  static DateTime? _parseNullableEpochMs(Object? raw) => raw == null ? null : _parseEpochMs(raw);

  factory OfflineOrderRecord.fromRow(QueryRow r) => OfflineOrderRecord(
        id: r.read<String>('id'),
        customerId: r.read<String>('customer_id'),
        customerName: r.read<String>('customer_name'),
        status: r.read<String>('status'),
        pendingSync: (r.read<int>('pending_sync')) != 0,
        remoteId: r.readNullable<String>('remote_id'),
        createdAt: _parseEpochMs(r.data['created_at']),
        updatedAt: _parseEpochMs(r.data['updated_at']),
        environment: r.readNullable<String>('environment') ?? 'local',
        ownerUserId: r.readNullable<String>('owner_user_id'),
        syncState: r.readNullable<String>('sync_state') ?? OfflineSyncStates.queued,
        notes: r.readNullable<String>('notes'),
        payloadHash: r.readNullable<String>('payload_hash'),
        attemptCount: r.readNullable<int>('attempt_count') ?? 0,
        nextRetryAt: _parseNullableEpochMs(r.data['next_retry_at']),
        leaseOwner: r.readNullable<String>('lease_owner'),
        leaseExpiresAt: _parseNullableEpochMs(r.data['lease_expires_at']),
        claimGeneration: r.readNullable<int>('claim_generation') ?? 0,
        lastError: r.readNullable<String>('last_error'),
        clientCreatedAt: _parseNullableEpochMs(r.data['client_created_at']),
        expectedPayablePaise: r.readNullable<int>('expected_payable_paise'),
      );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OfflineOrderRecord &&
        other.id == id &&
        other.customerId == customerId &&
        other.customerName == customerName &&
        other.status == status &&
        other.pendingSync == pendingSync &&
        other.remoteId == remoteId &&
        other.createdAt == createdAt &&
        other.updatedAt == updatedAt &&
        other.environment == environment &&
        other.ownerUserId == ownerUserId &&
        other.syncState == syncState &&
        other.notes == notes &&
        other.payloadHash == payloadHash &&
        other.attemptCount == attemptCount &&
        other.nextRetryAt == nextRetryAt &&
        other.leaseOwner == leaseOwner &&
        other.leaseExpiresAt == leaseExpiresAt &&
        other.claimGeneration == claimGeneration &&
        other.lastError == lastError &&
        other.clientCreatedAt == clientCreatedAt &&
        other.expectedPayablePaise == expectedPayablePaise;
  }

  @override
  int get hashCode => Object.hashAll([
        id,
        customerId,
        customerName,
        status,
        pendingSync,
        remoteId,
        createdAt,
        updatedAt,
        environment,
        ownerUserId,
        syncState,
        notes,
        payloadHash,
        attemptCount,
        nextRetryAt,
        leaseOwner,
        leaseExpiresAt,
        claimGeneration,
        lastError,
        clientCreatedAt,
        expectedPayablePaise,
      ]);
}

class OfflineOrderLineRecord {
  final String id;
  final String orderId;
  final String variantId;
  final String variantName;
  final String seriesName;
  final String brandName;
  final int qty;
  final double mrpSnapshot;
  final double stdDiscountRateSnapshot;
  final double gstRatePctSnapshot;
  final String unitSnapshot;

  const OfflineOrderLineRecord({
    required this.id,
    required this.orderId,
    required this.variantId,
    required this.variantName,
    required this.seriesName,
    required this.brandName,
    required this.qty,
    required this.mrpSnapshot,
    required this.stdDiscountRateSnapshot,
    required this.gstRatePctSnapshot,
    required this.unitSnapshot,
  });

  factory OfflineOrderLineRecord.fromRow(QueryRow r) => OfflineOrderLineRecord(
        id: r.read<String>('id'),
        orderId: r.read<String>('order_id'),
        variantId: r.read<String>('variant_id'),
        variantName: r.read<String>('variant_name'),
        seriesName: r.read<String>('series_name'),
        brandName: r.read<String>('brand_name'),
        qty: r.read<int>('qty'),
        mrpSnapshot: r.read<double>('mrp_snapshot'),
        stdDiscountRateSnapshot: r.readNullable<double>('std_discount_rate_snapshot') ?? 0.0,
        gstRatePctSnapshot: r.readNullable<double>('gst_rate_pct_snapshot') ?? 18.0,
        unitSnapshot: r.readNullable<String>('unit_snapshot') ?? 'Nos',
      );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OfflineOrderLineRecord &&
        other.id == id &&
        other.orderId == orderId &&
        other.variantId == variantId &&
        other.variantName == variantName &&
        other.seriesName == seriesName &&
        other.brandName == brandName &&
        other.qty == qty &&
        other.mrpSnapshot == mrpSnapshot &&
        other.stdDiscountRateSnapshot == stdDiscountRateSnapshot &&
        other.gstRatePctSnapshot == gstRatePctSnapshot &&
        other.unitSnapshot == unitSnapshot;
  }

  @override
  int get hashCode => Object.hash(
        id,
        orderId,
        variantId,
        variantName,
        seriesName,
        brandName,
        qty,
        mrpSnapshot,
        stdDiscountRateSnapshot,
        gstRatePctSnapshot,
        unitSnapshot,
      );
}

class OfflineOrderBundle {
  final OfflineOrderRecord order;
  final List<OfflineOrderLineRecord> items;

  const OfflineOrderBundle({required this.order, required this.items});
}

/// Atomic claim result capturing the pre-claim state so foreground checkout and
/// background `SyncService` apply identical lookup-first recovery rules (`R03`, `R04`).
class ClaimedOrderContext {
  final OfflineOrderBundle bundle;
  final String previousSyncState;
  final String leaseOwner;
  final int claimGeneration;

  const ClaimedOrderContext({
    required this.bundle,
    required this.previousSyncState,
    required this.leaseOwner,
    required this.claimGeneration,
  });

  /// True whenever a prior send attempt may have already reached the server.
  bool get requiresLookupFirst =>
      previousSyncState == OfflineSyncStates.awaitingConfirmation ||
      previousSyncState == OfflineSyncStates.sending;
}

class OfflineSyncStates {
  OfflineSyncStates._();
  static const queued = 'QUEUED';
  static const sending = 'SENDING';
  static const retryable = 'RETRYABLE';
  static const awaitingConfirmation = 'AWAITING_CONFIRMATION';
  static const needsReview = 'NEEDS_REVIEW';
  static const confirmed = 'CONFIRMED';
}

class OfflineRepository {
  OfflineRepository._();

  static AppDatabase get _db => LocalDatabase.instance.db;
  static const _draftOwnersKey = 'offline_draft_owners_v1';

  /// Default offline browsing window before cached data expires (fail closed for new browsing
  /// without ever deleting drafts).
  static const Duration defaultOfflineAccessWindow = Duration(hours: 24);

  static String? normalizeNotes(String? raw) {
    final t = raw?.trim() ?? '';
    return t.isEmpty ? null : t;
  }

  static void _notifyOrdersChanged() {
    _db.notifyUpdates({TableUpdate.onTable(_db.localOrders)});
  }

  /// Computes a canonical sorted string representing exact positive integer line quantities.
  /// Throws [ArgumentError] on missing IDs or non-positive / fractional quantities.
  static String canonicalItemsFingerprint(List<({String variantId, int qty})> items) {
    final merged = <String, int>{};
    for (final item in items) {
      if (item.variantId.trim().isEmpty) {
        throw ArgumentError('Variant ID must be non-empty.');
      }
      if (item.qty <= 0) {
        throw ArgumentError('Quantity must be positive for ${item.variantId}.');
      }
      merged[item.variantId] = (merged[item.variantId] ?? 0) + item.qty;
    }
    final keys = merged.keys.toList()..sort();
    return keys.map((k) => '$k:${merged[k]}').join('|');
  }

  /// Parses strict positive integer quantities from a receipt JSON line item.
  static int? _parsePositiveIntQty(Object? raw) {
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is num && raw == raw.truncateToDouble() && raw.isFinite && raw > 0) {
      return raw.toInt();
    }
    return null;
  }

  /// Single authoritative receipt verifier shared by foreground completion,
  /// deduplicated replay, and post-timeout lookup (`B09`, `O02`, `O06`).
  /// Fails closed on any missing, null, mismatched, inconsistent, or malformed field.
  static bool receiptMatchesBundle({
    required OfflineOrderBundle bundle,
    required String expectedOwnerUserId,
    String? remoteOrderId,
    String? receiptLocalDraftId,
    String? receiptCustomerId,
    String? receiptSubmittedByUserId,
    String? receiptNotes,
    List<Map<String, dynamic>>? receiptItems,
    bool receiptItemsInvalid = false,
    int? receiptLineCount,
    bool receiptLineCountInvalid = false,
    int? receiptPayablePaise,
    bool receiptPayablePaiseInvalid = false,
    bool receiptHasFinancialErrors = false,
    bool requireNotesMatch = true,
    bool requireLocalDraftId = true,
    bool requireRemoteOrderId = true,
    bool requireLineCount = true,
  }) {
    final local = bundle.order;
    if (bundle.items.isEmpty) return false;
    if (expectedOwnerUserId.trim().isEmpty) return false;

    if (requireRemoteOrderId && (remoteOrderId == null || remoteOrderId.trim().isEmpty)) {
      return false;
    }
    if (requireLocalDraftId &&
        (receiptLocalDraftId == null ||
            receiptLocalDraftId.trim().isEmpty ||
            receiptLocalDraftId.trim() != local.id)) {
      return false;
    }
    if (receiptCustomerId == null || receiptCustomerId.trim().isEmpty || receiptCustomerId != local.customerId) {
      return false;
    }
    if (receiptSubmittedByUserId == null ||
        receiptSubmittedByUserId.trim().isEmpty ||
        receiptSubmittedByUserId != expectedOwnerUserId) {
      return false;
    }
    if (requireNotesMatch && normalizeNotes(receiptNotes) != normalizeNotes(local.notes)) {
      return false;
    }
    if (receiptItemsInvalid || receiptItems == null || receiptItems.isEmpty) {
      return false; // Header-only, empty, or malformed raw items array must NOT acknowledge draft (N04)
    }
    if (receiptLineCountInvalid) {
      return false; // Missing, non-positive, fractional, or mismatched line_count MUST reject
    }
    if (requireLineCount && (receiptLineCount == null || receiptLineCount <= 0)) {
      return false;
    }
    if (receiptLineCount != null && receiptLineCount != receiptItems.length) {
      return false; // Inconsistent line_count must NOT acknowledge draft
    }
    // Strict monetary validation (N02, N03): reject malformed monetary fields unconditionally,
    // and REQUIRE exact non-null matching payable_paise whenever expectedPayablePaise is set.
    if (receiptPayablePaiseInvalid || receiptHasFinancialErrors) {
      return false;
    }
    if (local.expectedPayablePaise != null) {
      if (receiptPayablePaise == null || receiptPayablePaise != local.expectedPayablePaise) {
        return false;
      }
    }

    final parsedReceipt = <({String variantId, int qty})>[];
    final seenVariants = <String>{};
    for (final m in receiptItems) {
      final rawVid = m['variant_id'];
      if (rawVid is! String || rawVid.trim().isEmpty) return false;
      final vid = rawVid.trim();
      final qty = _parsePositiveIntQty(m['qty']);
      if (qty == null) return false;
      if (!seenVariants.add(vid)) return false;
      parsedReceipt.add((variantId: vid, qty: qty));
    }

    try {
      final localFp = canonicalItemsFingerprint(
        bundle.items.map((i) => (variantId: i.variantId, qty: i.qty)).toList(),
      );
      final serverFp = canonicalItemsFingerprint(parsedReceipt);
      return localFp == serverFp;
    } catch (_) {
      return false;
    }
  }

  /// Exponential backoff with bounded ceiling (30s .. 15m).
  static Duration computeBackoff(int attemptCount) {
    final exp = max(0, min(attemptCount - 1, 5));
    final secs = min(30 * (1 << exp), 900);
    return Duration(seconds: secs);
  }

  static String redactError(Object error) {
    var msg = error.toString().replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*'), 'Bearer [REDACTED]');
    if (msg.length > 280) msg = msg.substring(0, 280);
    return msg;
  }

  // ── Catalog & Dealer Caching (O05) ────────────────────────────

  static Future<void> cacheBrands(List<Brand> brands, {required String ownerUserId}) async {
    await _db.transaction(() async {
    await _db.customStatement('DELETE FROM local_brands',[]);
    // Catalog rows are shared. Invalidate prior readers before marking this snapshot fresh.
    await _db.customStatement('DELETE FROM local_cache_metadata WHERE resource=?',['brands']);

    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(
        _db.localBrands,
        brands
            .map((b) => LocalBrandsCompanion.insert(
                  id: b.id,
                  name: b.name,
                  logoUrl: Value(b.logoUrl),
                  cachedAt: Value(DateTime.now().toUtc()),
                ))
            .toList(),
      );
    });
    await _recordCacheFreshness(ownerUserId, 'brands');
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

  static Future<void> cacheSeries(List<Series> seriesList, {required String brandId, required String ownerUserId}) async {
    await _db.transaction(() async {
    await _db.customStatement('DELETE FROM local_series WHERE brand_id=?',[brandId]);
    // Catalog rows are shared. Invalidate prior readers before marking this snapshot fresh.
    await _db.customStatement('DELETE FROM local_cache_metadata WHERE resource=?',['series:$brandId']);

    await _db.batch((batch) {
      batch.insertAllOnConflictUpdate(
        _db.localSeries,
        seriesList
            .map((s) => LocalSeriesCompanion.insert(
                  id: s.id,
                  brandId: s.brandId,
                  name: s.name,
                  heroImageUrl: Value(s.heroImageUrl),
                  cachedAt: Value(DateTime.now().toUtc()),
                ))
            .toList(),
      );
    });
    await _recordCacheFreshness(ownerUserId, 'series:$brandId');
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

  static Future<void> cacheVariants(List<Variant> variants, {required String seriesId, required String ownerUserId,int? policyVersion}) async {
    await _db.transaction(() async {
    await _db.customStatement('DELETE FROM local_variants WHERE series_id=?',[seriesId]);
    // Catalog rows are shared. Invalidate prior readers before marking this snapshot fresh.
    await _db.customStatement('DELETE FROM local_cache_metadata WHERE resource=?',['variants:$seriesId']);

    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.transaction(() async {
      for (final v in variants) {
        await _db.customStatement(
          '''
          INSERT INTO local_variants (
            id, series_id, name, mrp, std_pkg_qty, box_pkg_qty, hsn_code,
            current_discount_rate, gst_rate_pct, tally_unit, is_active, policy_version, cached_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(id) DO UPDATE SET
            series_id=excluded.series_id, name=excluded.name, mrp=excluded.mrp,
            std_pkg_qty=excluded.std_pkg_qty, box_pkg_qty=excluded.box_pkg_qty,
            hsn_code=excluded.hsn_code, current_discount_rate=excluded.current_discount_rate,
            gst_rate_pct=excluded.gst_rate_pct, tally_unit=excluded.tally_unit,
            is_active=excluded.is_active, policy_version=excluded.policy_version,
            cached_at=excluded.cached_at
          ''',
          [
            v.id,
            v.seriesId,
            v.name,
            v.mrp,
            v.stdPkgQty,
            v.boxPkgQty,
            v.hsnCode,
            v.currentDiscountRate,
            v.gstRatePct,
            v.tallyUnit,
            v.isActive ? 1 : 0,
            policyVersion,
            nowMs,
          ],
        );
      }
    });
    await _recordCacheFreshness(ownerUserId, 'variants:$seriesId');
    });
  }

  static Future<List<Variant>> getCachedVariants(String seriesId) async {
    final rows = await _db.customSelect(
      'SELECT * FROM local_variants WHERE series_id = ? ORDER BY name ASC',
      variables: [Variable.withString(seriesId)],
    ).get();
    return rows
        .map((r) => Variant(
              id: r.read<String>('id'),
              seriesId: r.read<String>('series_id'),
              name: r.read<String>('name'),
              mrp: r.read<double>('mrp'),
              stdPkgQty: r.read<int>('std_pkg_qty'),
              boxPkgQty: r.read<int>('box_pkg_qty'),
              hsnCode: r.readNullable<String>('hsn_code'),
              currentDiscountRate: r.readNullable<double>('current_discount_rate') ?? 0,
              gstRatePct: r.readNullable<double>('gst_rate_pct') ?? 18.0,
              tallyUnit: r.readNullable<String>('tally_unit') ?? 'Nos',
              isActive: (r.readNullable<int>('is_active') ?? 1) != 0,
              createdAt: OfflineOrderRecord._parseEpochMs(r.data['cached_at']),
            ))
        .toList();
  }

  static Future<void> cacheCustomers({
    required String ownerUserId,
    required List<Customer> customers,
    int policyVersion = 1,
  }) async {
    final env = AppConfig.target.environment;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.transaction(() async {
      // Only replace this owner's complete, successfully fetched assignment set.
      await _db.customStatement('DELETE FROM local_customers WHERE environment=? AND owner_user_id=?',[env,ownerUserId]);
      for (final c in customers) {
        await _db.customStatement(
          '''
          INSERT INTO local_customers (
            id, environment, owner_user_id, name, phone, gstin, state_code,
            gst_registration_type, credit_limit, is_unlimited_credit, is_active, cached_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(id, environment, owner_user_id) DO UPDATE SET
            name=excluded.name, phone=excluded.phone, gstin=excluded.gstin,
            state_code=excluded.state_code, gst_registration_type=excluded.gst_registration_type,
            credit_limit=excluded.credit_limit, is_unlimited_credit=excluded.is_unlimited_credit,
            is_active=excluded.is_active, cached_at=excluded.cached_at
          ''',
          [
            c.id,
            env,
            ownerUserId,
            c.name,
            c.phone,
            c.gstin,
            c.stateCode,
            c.gstRegistrationType,
            c.creditLimit,
            c.isUnlimitedCredit ? 1 : 0,
            c.isActive ? 1 : 0,
            nowMs,
          ],
        );
      }
      await _recordCacheFreshness(ownerUserId, 'customers', policyVersion: policyVersion);
    });
  }

  static Future<List<Customer>> getCachedCustomers({
    required String ownerUserId,
    Duration maxAge = defaultOfflineAccessWindow,
  }) async {
    final fresh = await isCacheFresh(ownerUserId: ownerUserId, resource: 'customers', maxAge: maxAge);
    if (!fresh) return const [];
    final env = AppConfig.target.environment;
    final rows = await _db.customSelect(
      'SELECT * FROM local_customers '
      'WHERE environment = ? AND owner_user_id = ? AND is_active = 1 '
      'ORDER BY name ASC',
      variables: [Variable.withString(env), Variable.withString(ownerUserId)],
    ).get();
    return rows
        .map((r) => Customer(
              id: r.read<String>('id'),
              name: r.read<String>('name'),
              phone: r.readNullable<String>('phone'),
              gstin: r.readNullable<String>('gstin'),
              stateCode: r.readNullable<String>('state_code'),
              gstRegistrationType: r.readNullable<String>('gst_registration_type') ?? 'UNKNOWN',
              creditLimit: r.readNullable<double>('credit_limit') ?? 0,
              isUnlimitedCredit: (r.readNullable<int>('is_unlimited_credit') ?? 1) != 0,
              isActive: (r.readNullable<int>('is_active') ?? 1) != 0,
            ))
        .toList();
  }

  static Future<void> _recordCacheFreshness(String ownerUserId, String resource, {int policyVersion = 1}) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$resource';
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT INTO local_cache_metadata (scope_key, environment, owner_user_id, resource, refreshed_at, policy_version)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(scope_key) DO UPDATE SET
        refreshed_at=excluded.refreshed_at, policy_version=excluded.policy_version
      ''',
      [key, env, ownerUserId, resource, nowMs, policyVersion],
    );
  }

  static Future<bool> isCacheFresh({
    required String ownerUserId,
    required String resource,
    Duration maxAge = defaultOfflineAccessWindow,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$resource';
    final row = await _db.customSelect(
      'SELECT refreshed_at FROM local_cache_metadata WHERE scope_key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    if (row == null) return false;
    final refreshed = OfflineOrderRecord._parseEpochMs(row.data['refreshed_at']);
    return DateTime.now().toUtc().difference(refreshed) <= maxAge;
  }

  // ── Offline Orders & Ownership (B09, O02, O04, O06) ─────────────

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
    final row = await _db.customSelect(
      'SELECT owner_user_id FROM local_orders WHERE id = ?',
      variables: [Variable.withString(localId)],
    ).getSingleOrNull();
    final dbOwner = row?.readNullable<String>('owner_user_id');
    if (dbOwner != null && dbOwner.isNotEmpty) return dbOwner;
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

  /// Idempotently backfills verified owners from legacy `offline_draft_owners_v1`
  /// into `local_orders.owner_user_id`. Leaves truly ownerless drafts in `NEEDS_REVIEW`.
  static Future<int> backfillLegacyOwnersFromPrefs() async {
    int updated = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_draftOwnersKey);
      if (raw == null || raw.isEmpty) return 0;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final rows = await _db.customSelect(
        "SELECT id, pending_sync FROM local_orders WHERE owner_user_id IS NULL OR owner_user_id = ''",
      ).get();
      for (final row in rows) {
        final id = row.read<String>('id');
        final owner = map[id] as String?;
        if (owner != null && owner.isNotEmpty) {
          final isPending = row.read<int>('pending_sync') != 0;
          await _db.customStatement(
            'UPDATE local_orders SET owner_user_id = ?, sync_state = ?, last_error = NULL WHERE id = ?',
            [owner, isPending ? OfflineSyncStates.queued : OfflineSyncStates.confirmed, id],
          );
          updated++;
        }
      }
      if (updated > 0) _notifyOrdersChanged();
    } catch (_) {}
    return updated;
  }

  /// Transactionally saves owner, environment, draft header, complete lines (with GST/unit
  /// snapshots), canonical fingerprint, and initial `QUEUED` outbox state together.
  /// Idempotent by `localId`: re-persisting the exact same operation returns safely without
  /// duplicating rows; conflicting owner/dealer/items throws [StateError].
  static Future<OfflineOrderBundle> persistOrderIdempotent({
    required String localId,
    required String customerId,
    required String customerName,
    required List<CartItem> items,
    required String ownerUserId,
    String? notes,
    int? expectedPayablePaise,
    DateTime? clientCreatedAt,
  }) async {
    if (items.isEmpty) {
      throw ArgumentError('Cannot persist an empty order.');
    }
    if (ownerUserId.trim().isEmpty) {
      throw ArgumentError('Cannot persist an order without ownerUserId.');
    }
    final env = AppConfig.target.environment;
    final fp = canonicalItemsFingerprint(
      items.map((ci) => (variantId: ci.variant.id, qty: ci.qty)).toList(),
    );
    final normNotes = normalizeNotes(notes);

    final existing = await getOrderBundle(localId);
    if (existing != null) {
      if (existing.order.environment != env ||
          existing.order.ownerUserId != ownerUserId ||
          existing.order.customerId != customerId ||
          existing.order.payloadHash != fp ||
          normalizeNotes(existing.order.notes) != normNotes) {
        throw StateError('Conflicting local order already exists for request ID "$localId".');
      }
      return existing;
    }

    await saveOfflineOrder(
      localId: localId,
      customerId: customerId,
      customerName: customerName,
      items: items,
      ownerUserId: ownerUserId,
      notes: normNotes,
      expectedPayablePaise: expectedPayablePaise,
      clientCreatedAt: clientCreatedAt,
    );
    final readBack = await getOrderBundle(localId);
    if (readBack == null || readBack.items.length != items.length) {
      throw StateError('Order "$localId" failed durable readback verification after persistence.');
    }
    return readBack;
  }

  // Only a definitive quote rejection can be re-approved from the same cart.
  static Future<void> renewRejectedQuote(OfflineOrderRecord prior, int payable) async {
    await _db.customStatement(
      "UPDATE local_orders SET expected_payable_paise=?, sync_state=?, last_error=NULL "
      "WHERE id=? AND owner_user_id=? AND environment=? AND sync_state=? AND pending_sync=1 "
      "AND claim_generation=? AND last_error=? AND instr(lower(last_error),'quote_changed')>0",
      [payable, OfflineSyncStates.queued, prior.id, prior.ownerUserId, AppConfig.target.environment,
       OfflineSyncStates.needsReview, prior.claimGeneration, prior.lastError],
    );
  }

  static Future<OfflineOrderBundle?> getOrderBundle(String localId) async {
    final row = await _db.customSelect(
      'SELECT * FROM local_orders WHERE id = ?',
      variables: [Variable.withString(localId)],
    ).getSingleOrNull();
    if (row == null) return null;
    final order = OfflineOrderRecord.fromRow(row);
    final lineRows = await _db.customSelect(
      'SELECT * FROM local_order_line_items WHERE order_id = ?',
      variables: [Variable.withString(order.id)],
    ).get();
    return OfflineOrderBundle(
      order: order,
      items: lineRows.map(OfflineOrderLineRecord.fromRow).toList(),
    );
  }

  static Future<void> saveOfflineOrder({
    required String localId,
    required String customerId,
    required String customerName,
    required List<CartItem> items,
    String? ownerUserId,
    String? notes,
    int? expectedPayablePaise,
    DateTime? clientCreatedAt,
  }) async {
    if (items.isEmpty) {
      throw ArgumentError('Cannot save an empty offline order.');
    }
    final env = AppConfig.target.environment;
    final nowUtc = (clientCreatedAt ?? DateTime.now()).toUtc();
    final nowMs = nowUtc.millisecondsSinceEpoch;
    final fp = canonicalItemsFingerprint(
      items.map((ci) => (variantId: ci.variant.id, qty: ci.qty)).toList(),
    );
    final initState = (ownerUserId == null || ownerUserId.isEmpty)
        ? OfflineSyncStates.needsReview
        : OfflineSyncStates.queued;

    await _db.transaction(() async {
      await _db.customStatement(
        '''
        INSERT INTO local_orders (
          id, customer_id, customer_name, status, pending_sync, created_at, updated_at,
          environment, owner_user_id, sync_state, notes, payload_hash, attempt_count,
          client_created_at, expected_payable_paise
        ) VALUES (?, ?, ?, 'SUBMITTED', 1, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
        ''',
        [
          localId,
          customerId,
          customerName,
          nowMs,
          nowMs,
          env,
          ownerUserId,
          initState,
          notes,
          fp,
          nowMs,
          expectedPayablePaise,
        ],
      );

      for (int idx = 0; idx < items.length; idx++) {
        final ci = items[idx];
        await _db.customStatement(
          '''
          INSERT INTO local_order_line_items (
            id, order_id, variant_id, variant_name, series_name, brand_name,
            qty, mrp_snapshot, std_discount_rate_snapshot, gst_rate_pct_snapshot, unit_snapshot
          ) VALUES (?, ?, ?, ?, '', '', ?, ?, ?, ?, ?)
          ''',
          [
            '${localId}_$idx',
            localId,
            ci.variant.id,
            ci.variant.name,
            ci.qty,
            ci.variant.mrp,
            ci.variant.currentDiscountRate,
            ci.variant.gstRatePct,
            ci.variant.tallyUnit,
          ],
        );
      }
    });
    _notifyOrdersChanged();
    await _recordDraftOwner(localId, ownerUserId);
  }

  static Future<List<OfflineOrderBundle>> getPendingOrders({String? ownerUserId}) async {
    final env = AppConfig.target.environment;
    final rows = ownerUserId == null
        ? await _db.customSelect(
            'SELECT * FROM local_orders WHERE pending_sync = 1 AND environment = ? ORDER BY created_at ASC',
            variables: [Variable.withString(env)],
          ).get()
        : await _db.customSelect(
            'SELECT * FROM local_orders WHERE pending_sync = 1 AND environment = ? AND owner_user_id = ? ORDER BY created_at ASC',
            variables: [Variable.withString(env), Variable.withString(ownerUserId)],
          ).get();

    final bundles = <OfflineOrderBundle>[];
    for (final row in rows) {
      final order = OfflineOrderRecord.fromRow(row);
      final lineRows = await _db.customSelect(
        'SELECT * FROM local_order_line_items WHERE order_id = ?',
        variables: [Variable.withString(order.id)],
      ).get();
      bundles.add(OfflineOrderBundle(
        order: order,
        items: lineRows.map(OfflineOrderLineRecord.fromRow).toList(),
      ));
    }
    return bundles;
  }

  static Future<List<OfflineOrderBundle>> getReviewOrders({required String ownerUserId}) async {
    final all = await getPendingOrders(ownerUserId: ownerUserId);
    return all.where((b) => b.order.syncState == OfflineSyncStates.needsReview).toList();
  }

  /// Strictly scoped pending sync counter (`O02`): returns 0 when signed out.
  static Stream<int> watchPendingSyncCount({String? ownerUserId}) {
    if (ownerUserId == null || ownerUserId.isEmpty) {
      return Stream.value(0);
    }
    final env = AppConfig.target.environment;
    return _db
        .customSelect(
          'SELECT COUNT(*) AS cnt FROM local_orders '
          'WHERE environment = ? AND owner_user_id = ? AND pending_sync = 1',
          variables: [Variable.withString(env), Variable.withString(ownerUserId)],
          readsFrom: {_db.localOrders},
        )
        .watch()
        .map((rows) => rows.isEmpty ? 0 : rows.first.read<int>('cnt'));
  }

  /// Atomically claims an eligible draft with a lease & monotonic `claim_generation` fencing token
  /// so concurrent foreground checkout and background sync triggers cannot double-send.
  static Future<bool> claimOrderForSync({
    required String localId,
    required String ownerUserId,
    required String leaseOwner,
    Duration leaseDuration = const Duration(minutes: 2),
    bool ignoreRetryDelay = false,
  }) async {
    final gen = await claimOrderForSyncWithGeneration(
      localId: localId,
      ownerUserId: ownerUserId,
      leaseOwner: leaseOwner,
      leaseDuration: leaseDuration,
      ignoreRetryDelay: ignoreRetryDelay,
    );
    return gen != null;
  }

  /// Same as [claimOrderForSync] but returns the new monotonic `claim_generation` token (or null).
  static Future<int?> claimOrderForSyncWithGeneration({
    required String localId,
    required String ownerUserId,
    required String leaseOwner,
    Duration leaseDuration = const Duration(minutes: 2),
    bool ignoreRetryDelay = false,
  }) async {
    final ctx = await claimOrderForSyncContext(
      localId: localId,
      ownerUserId: ownerUserId,
      leaseOwner: leaseOwner,
      leaseDuration: leaseDuration,
      ignoreRetryDelay: ignoreRetryDelay,
    );
    return ctx?.claimGeneration;
  }

  /// Atomically claims an eligible draft and captures the exact pre-claim state
  /// (`previousSyncState`, `claimGeneration`, and immutable `bundle`) inside ONE
  /// SQLite transaction so callers never rely on stale pre-transaction reads (`R03`, `R04`).
  static Future<ClaimedOrderContext?> claimOrderForSyncContext({
    required String localId,
    required String ownerUserId,
    required String leaseOwner,
    Duration leaseDuration = const Duration(minutes: 2),
    bool ignoreRetryDelay = false,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final leaseExpMs = nowMs + leaseDuration.inMilliseconds;
    final env = AppConfig.target.environment;
    return _db.transaction(() async {
      final row = await _db.customSelect(
        'SELECT * FROM local_orders WHERE id = ?',
        variables: [Variable.withString(localId)],
      ).getSingleOrNull();
      if (row == null) return null;
      final rec = OfflineOrderRecord.fromRow(row);
      if (rec.environment != env) return null;
      if (!rec.pendingSync || rec.ownerUserId != ownerUserId) return null;
      if (rec.syncState == OfflineSyncStates.needsReview ||
          rec.syncState == OfflineSyncStates.confirmed) {
        return null;
      }
      if (rec.syncState == OfflineSyncStates.sending &&
          rec.leaseExpiresAt != null &&
          rec.leaseExpiresAt!.millisecondsSinceEpoch > nowMs) {
        return null;
      }
      if (!ignoreRetryDelay &&
          rec.nextRetryAt != null &&
          rec.nextRetryAt!.millisecondsSinceEpoch > nowMs) {
        return null;
      }
      final prevState = rec.syncState;
      final nextGen = rec.claimGeneration + 1;
      await _db.customStatement(
        'UPDATE local_orders SET sync_state = ?, lease_owner = ?, lease_expires_at = ?, '
        'claim_generation = ?, attempt_count = attempt_count + 1, updated_at = ? '
        'WHERE id = ? AND environment = ? AND owner_user_id = ? AND pending_sync = 1 AND claim_generation = ?',
        [
          OfflineSyncStates.sending,
          leaseOwner,
          leaseExpMs,
          nextGen,
          nowMs,
          localId,
          env,
          ownerUserId,
          rec.claimGeneration,
        ],
      );
      final verify = await _db.customSelect(
        'SELECT * FROM local_orders WHERE id = ?',
        variables: [Variable.withString(localId)],
      ).getSingleOrNull();
      if (verify == null) return null;
      final updatedRec = OfflineOrderRecord.fromRow(verify);
      if (updatedRec.syncState != OfflineSyncStates.sending ||
          updatedRec.leaseOwner != leaseOwner ||
          updatedRec.claimGeneration != nextGen) {
        return null;
      }
      final lineRows = await _db.customSelect(
        'SELECT * FROM local_order_line_items WHERE order_id = ?',
        variables: [Variable.withString(localId)],
      ).get();
      return ClaimedOrderContext(
        bundle: OfflineOrderBundle(
          order: updatedRec,
          items: lineRows.map(OfflineOrderLineRecord.fromRow).toList(),
        ),
        previousSyncState: prevState,
        leaseOwner: leaseOwner,
        claimGeneration: nextGen,
      );
    });
  }

  static Future<bool> _conditionalTransition({
    required String localId,
    required String sql,
    required List<Object?> args,
    String? expectedLeaseOwner,
    int? expectedClaimGeneration,
  }) async {
    return _db.transaction(() async {
      if (expectedLeaseOwner != null || expectedClaimGeneration != null) {
        final cur = await _db.customSelect(
          'SELECT sync_state, lease_owner, claim_generation, pending_sync FROM local_orders WHERE id = ?',
          variables: [Variable.withString(localId)],
        ).getSingleOrNull();
        if (cur == null) return false;
        if (cur.read<int>('pending_sync') == 0) return false;
        if (cur.readNullable<String>('sync_state') != OfflineSyncStates.sending) return false;
        if (expectedLeaseOwner != null &&
            cur.readNullable<String>('lease_owner') != expectedLeaseOwner) {
          return false;
        }
        if (expectedClaimGeneration != null &&
            (cur.readNullable<int>('claim_generation') ?? 0) != expectedClaimGeneration) {
          return false;
        }
      }
      await _db.customStatement(sql, args);
      return true;
    });
  }

  static Future<bool> markOrderRetryable(
    String localId,
    Object error,
    int attemptCount, {
    String? expectedLeaseOwner,
    int? expectedClaimGeneration,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final nextRetryMs = nowMs + computeBackoff(attemptCount).inMilliseconds;
    final ok = await _conditionalTransition(
      localId: localId,
      expectedLeaseOwner: expectedLeaseOwner,
      expectedClaimGeneration: expectedClaimGeneration,
      sql: 'UPDATE local_orders SET sync_state = ?, next_retry_at = ?, lease_owner = NULL, '
          'lease_expires_at = NULL, last_error = ?, updated_at = ? WHERE id = ?',
      args: [OfflineSyncStates.retryable, nextRetryMs, redactError(error), nowMs, localId],
    );
    if (ok) _notifyOrdersChanged();
    return ok;
  }

  static Future<bool> markOrderAwaitingConfirmation(
    String localId,
    Object error, {
    String? expectedLeaseOwner,
    int? expectedClaimGeneration,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final nextRetryMs = nowMs + const Duration(seconds: 15).inMilliseconds;
    final ok = await _conditionalTransition(
      localId: localId,
      expectedLeaseOwner: expectedLeaseOwner,
      expectedClaimGeneration: expectedClaimGeneration,
      sql: 'UPDATE local_orders SET sync_state = ?, next_retry_at = ?, lease_owner = NULL, '
          'lease_expires_at = NULL, last_error = ?, updated_at = ? WHERE id = ?',
      args: [OfflineSyncStates.awaitingConfirmation, nextRetryMs, redactError(error), nowMs, localId],
    );
    if (ok) _notifyOrdersChanged();
    return ok;
  }

  static Future<bool> markOrderNeedsReview(
    String localId,
    Object error, {
    String? expectedLeaseOwner,
    int? expectedClaimGeneration,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final ok = await _conditionalTransition(
      localId: localId,
      expectedLeaseOwner: expectedLeaseOwner,
      expectedClaimGeneration: expectedClaimGeneration,
      sql: 'UPDATE local_orders SET sync_state = ?, lease_owner = NULL, '
          'lease_expires_at = NULL, last_error = ?, updated_at = ? WHERE id = ?',
      args: [OfflineSyncStates.needsReview, redactError(error), nowMs, localId],
    );
    if (ok) _notifyOrdersChanged();
    return ok;
  }

  static Future<bool> markOrderConfirmed(
    String localId,
    String remoteId, {
    String? expectedLeaseOwner,
    int? expectedClaimGeneration,
  }) async {
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final ok = await _conditionalTransition(
      localId: localId,
      expectedLeaseOwner: expectedLeaseOwner,
      expectedClaimGeneration: expectedClaimGeneration,
      sql: 'UPDATE local_orders SET pending_sync = 0, sync_state = ?, remote_id = ?, '
          'lease_owner = NULL, lease_expires_at = NULL, next_retry_at = NULL, '
          'last_error = NULL, updated_at = ? WHERE id = ?',
      args: [OfflineSyncStates.confirmed, remoteId, nowMs, localId],
    );
    if (ok) _notifyOrdersChanged();
    return ok;
  }

  static Future<void> markOrderSynced(String localId, String remoteId) async {
    await markOrderConfirmed(localId, remoteId);
  }

  /// Live stream of pending orders for the signed-in owner (used by SyncIndicator review UI).
  static Stream<List<OfflineOrderBundle>> watchPendingOrders({required String ownerUserId}) {
    final env = AppConfig.target.environment;
    return _db
        .customSelect(
          'SELECT COUNT(*) AS cnt, MAX(updated_at) AS ts FROM local_orders '
          'WHERE environment = ? AND owner_user_id = ? AND pending_sync = 1',
          variables: [Variable.withString(env), Variable.withString(ownerUserId)],
          readsFrom: {_db.localOrders},
        )
        .watch()
        .asyncMap((_) => getPendingOrders(ownerUserId: ownerUserId));
  }

  /// Writes/reads a scoped cart inside Drift's `local_scoped_carts` table (`O03`, `R01`, `R02`).
  static Future<void> saveScopedCartToDb({
    required String ownerUserId,
    required String scopeId,
    required String revision,
    required String itemsJson,
    String? pendingDraftId,
    String? pendingDraftFp,
    String? lastOpId,
    bool migratedFromPrefs = false,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$scopeId';
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT INTO local_scoped_carts (
        scope_key, environment, owner_user_id, scope_id, revision, pending_draft_id,
        pending_draft_fp, items_json, updated_at, is_deleted, last_op_id, migrated_from_prefs
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
      ON CONFLICT(scope_key) DO UPDATE SET
        revision=excluded.revision,
        pending_draft_id=excluded.pending_draft_id,
        pending_draft_fp=excluded.pending_draft_fp,
        items_json=excluded.items_json,
        updated_at=excluded.updated_at,
        is_deleted=0,
        last_op_id=COALESCE(excluded.last_op_id, local_scoped_carts.last_op_id),
        migrated_from_prefs=excluded.migrated_from_prefs
      ''',
      [
        key,
        env,
        ownerUserId,
        scopeId,
        revision,
        pendingDraftId,
        pendingDraftFp,
        itemsJson,
        nowMs,
        lastOpId,
        migratedFromPrefs ? 1 : 0,
      ],
    );
  }

  static Future<Map<String, Object?>?> readScopedCartFromDb({
    required String ownerUserId,
    required String scopeId,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$scopeId';
    final row = await _db.customSelect(
      'SELECT * FROM local_scoped_carts WHERE scope_key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    return row?.data;
  }

  static Future<void> recordCartReconciliation({
    required String ownerUserId,
    required String scopeId,
    required String opId,
    required String revision,
    required String outcome,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$scopeId';
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.customStatement(
      '''
      INSERT INTO local_cart_reconciliations (scope_key, op_id, revision, outcome, reconciled_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(scope_key, op_id) DO NOTHING
      ''',
      [key, opId, revision, outcome, nowMs],
    );
  }

  static Future<bool> hasCartReconciliation({
    required String ownerUserId,
    required String scopeId,
    required String opId,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$scopeId';
    final row = await _db.customSelect(
      'SELECT 1 FROM local_cart_reconciliations WHERE scope_key = ? AND op_id = ?',
      variables: [Variable.withString(key), Variable.withString(opId)],
    ).getSingleOrNull();
    return row != null;
  }

  static Future<void> markScopedCartDeletedInDb({
    required String ownerUserId,
    required String scopeId,
    required String revision,
    String? opId,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$scopeId';
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    await _db.transaction(() async {
      await _db.customStatement(
        '''
        INSERT INTO local_scoped_carts (
          scope_key, environment, owner_user_id, scope_id, revision, pending_draft_id,
          pending_draft_fp, items_json, updated_at, is_deleted, last_op_id, reconciled_at
        ) VALUES (?, ?, ?, ?, ?, NULL, NULL, '[]', ?, 1, ?, ?)
        ON CONFLICT(scope_key) DO UPDATE SET
          revision=excluded.revision,
          pending_draft_id=NULL,
          pending_draft_fp=NULL,
          items_json='[]',
          updated_at=excluded.updated_at,
          is_deleted=1,
          last_op_id=COALESCE(excluded.last_op_id, local_scoped_carts.last_op_id),
          reconciled_at=excluded.reconciled_at
        ''',
        [key, env, ownerUserId, scopeId, revision, nowMs, opId, nowMs],
      );
      if (opId != null && opId.isNotEmpty) {
        await _db.customStatement(
          '''
          INSERT INTO local_cart_reconciliations (scope_key, op_id, revision, outcome, reconciled_at)
          VALUES (?, ?, ?, 'CLEARED', ?)
          ON CONFLICT(scope_key, op_id) DO NOTHING
          ''',
          [key, opId, revision, nowMs],
        );
      }
    });
  }

  static Future<void> deleteScopedCartFromDb({
    required String ownerUserId,
    required String scopeId,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$scopeId';
    await _db.customStatement(
      'DELETE FROM local_scoped_carts WHERE scope_key = ?',
      [key],
    );
  }

  /// Checks whether the cache metadata exists and returns its last refresh timestamp.
  static Future<DateTime?> getCacheLastRefreshed({
    required String ownerUserId,
    required String resource,
  }) async {
    final env = AppConfig.target.environment;
    final key = '$env|$ownerUserId|$resource';
    final row = await _db.customSelect(
      'SELECT refreshed_at FROM local_cache_metadata WHERE scope_key = ?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    if (row == null) return null;
    return OfflineOrderRecord._parseEpochMs(row.data['refreshed_at']);
  }

  static Future<String> exportOwnerDraftsJson({required String ownerUserId}) async {
    final bundles = await getPendingOrders(ownerUserId: ownerUserId);
    return jsonEncode({
      'environment': AppConfig.target.environment,
      'owner_user_id': ownerUserId,
      'exported_at': DateTime.now().toUtc().toIso8601String(),
      'orders': bundles
          .map((b) => {
                'local_id': b.order.id,
                'customer_id': b.order.customerId,
                'customer_name': b.order.customerName,
                'sync_state': b.order.syncState,
                'attempt_count': b.order.attemptCount,
                'last_error': b.order.lastError,
                'created_at': b.order.createdAt.toIso8601String(),
                'items': b.items
                    .map((i) => {
                          'variant_id': i.variantId,
                          'variant_name': i.variantName,
                          'qty': i.qty,
                          'mrp_snapshot': i.mrpSnapshot,
                          'gst_rate_pct_snapshot': i.gstRatePctSnapshot,
                          'unit_snapshot': i.unitSnapshot,
                        })
                    .toList(),
              })
          .toList(),
    });
  }

  static bool submissionResultMatchesBundle({
    required OfflineOrderBundle bundle,
    required String expectedOwnerUserId,
    required OrderSubmissionResult result,
  }) {
    if (result.orderId.trim().isEmpty) return false;
    return receiptMatchesBundle(
      bundle: bundle,
      expectedOwnerUserId: expectedOwnerUserId,
      remoteOrderId: result.orderId,
      receiptLocalDraftId: result.localDraftId,
      receiptCustomerId: result.customerId,
      receiptSubmittedByUserId: result.submittedByUserId,
      receiptNotes: result.notes,
      receiptItems: result.items.isNotEmpty ? result.items : null,
      receiptItemsInvalid: result.itemsInvalid,
      receiptLineCount: result.lineCount,
      receiptLineCountInvalid: result.lineCountInvalid,
      receiptPayablePaise: result.payablePaise,
      receiptPayablePaiseInvalid: result.payablePaiseInvalid,
      receiptHasFinancialErrors: result.hasFinancialErrors,
    );
  }
}
