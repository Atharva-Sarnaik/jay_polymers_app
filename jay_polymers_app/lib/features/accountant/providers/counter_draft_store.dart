import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/config/app_config.dart';

/// Persisted identity of an in-flight/interrupted Tally ledger creation attempt.
/// Never stores `claim_token`; authorization tokens stay strictly in memory
/// while authoritative state lives on the server (`051` + `052`).
class PendingLedgerOp {
  final String operationId;
  final String ownerUserId;
  final String customerId;
  final String companyName;
  final String? companyGuid;
  final int configVersion;
  final String ledgerName;
  final String host;
  final String? claimId;
  final bool sendAttempted;
  final DateTime updatedAt;

  const PendingLedgerOp({
    required this.operationId,
    required this.ownerUserId,
    required this.customerId,
    required this.companyName,
    this.companyGuid,
    required this.configVersion,
    required this.ledgerName,
    required this.host,
    this.claimId,
    this.sendAttempted = false,
    required this.updatedAt,
  });

  PendingLedgerOp copyWith({
    String? claimId,
    bool? sendAttempted,
  }) =>
      PendingLedgerOp(
        operationId: operationId,
        ownerUserId: ownerUserId,
        customerId: customerId,
        companyName: companyName,
        companyGuid: companyGuid,
        configVersion: configVersion,
        ledgerName: ledgerName,
        host: host,
        claimId: claimId ?? this.claimId,
        sendAttempted: sendAttempted ?? this.sendAttempted,
        updatedAt: DateTime.now().toUtc(),
      );

  Map<String, dynamic> toJson() => {
        'operation_id': operationId,
        'owner_user_id': ownerUserId,
        'customer_id': customerId,
        'company_name': companyName,
        'company_guid': companyGuid,
        'config_version': configVersion,
        'ledger_name': ledgerName,
        'host': host,
        'claim_id': claimId,
        'send_attempted': sendAttempted,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  factory PendingLedgerOp.fromJson(Map<String, dynamic> j) => PendingLedgerOp(
        operationId: j['operation_id'] as String,
        ownerUserId: j['owner_user_id'] as String,
        customerId: j['customer_id'] as String,
        companyName: j['company_name'] as String,
        companyGuid: j['company_guid'] as String?,
        configVersion: (j['config_version'] as num).toInt(),
        ledgerName: j['ledger_name'] as String,
        host: j['host'] as String? ?? '',
        claimId: j['claim_id'] as String?,
        sendAttempted: j['send_attempted'] as bool? ?? false,
        updatedAt: DateTime.tryParse(j['updated_at'] as String? ?? '') ??
            DateTime.now().toUtc(),
      );
}

/// One immutable product line inside an accountant counter draft.
class CounterDraftItem {
  final String variantId;
  final String name;
  final String? brandName;
  final String? seriesName;
  final String? sku;
  final String unit;
  final int stdPkgQty;
  final double mrp;
  final double gstRatePct;
  final int qty;

  const CounterDraftItem({
    required this.variantId,
    required this.name,
    this.brandName,
    this.seriesName,
    this.sku,
    this.unit = 'Nos',
    this.stdPkgQty = 1,
    required this.mrp,
    this.gstRatePct = 18.0,
    required this.qty,
  });

  CounterDraftItem copyWith({int? qty}) => CounterDraftItem(
        variantId: variantId,
        name: name,
        brandName: brandName,
        seriesName: seriesName,
        sku: sku,
        unit: unit,
        stdPkgQty: stdPkgQty,
        mrp: mrp,
        gstRatePct: gstRatePct,
        qty: qty ?? this.qty,
      );

  Map<String, dynamic> toJson() => {
        'variant_id': variantId,
        'name': name,
        'brand_name': brandName,
        'series_name': seriesName,
        'sku': sku,
        'unit': unit,
        'std_pkg_qty': stdPkgQty,
        'mrp': mrp,
        'gst_rate_pct': gstRatePct,
        'qty': qty,
      };

  factory CounterDraftItem.fromJson(Map<String, dynamic> j) => CounterDraftItem(
        variantId: j['variant_id'] as String,
        name: j['name'] as String,
        brandName: j['brand_name'] as String?,
        seriesName: j['series_name'] as String?,
        sku: j['sku'] as String?,
        unit: j['unit'] as String? ?? 'Nos',
        stdPkgQty: (j['std_pkg_qty'] as num?)?.toInt() ?? 1,
        mrp: (j['mrp'] as num?)?.toDouble() ?? 0,
        gstRatePct: (j['gst_rate_pct'] as num?)?.toDouble() ?? 18.0,
        qty: (j['qty'] as num?)?.toInt() ?? 1,
      );
}

/// Isolated local counter draft owned by a single accountant user and device.
/// Tracks:
/// - [revision]: monotonic storage revision across all edits.
/// - [financialRevision]: monotonic revision for quote-affecting fields ONLY
///   (customer, items, quantities). Display-only notes edits do NOT bump it.
/// - [pendingLedgerOp]: durable identity for interrupted ledger creation/recovery.
class CounterDraft {
  final String draftId;
  final String ownerUserId;
  final int revision;
  final int financialRevision;
  final String? customerId;
  final String? customerName;
  final String? customerGstin;
  final String? customerStateCode;
  final String? customerRegType;
  final String? customerTallyLedger;
  final String? customerTallyGuid;
  final String notes;
  final List<CounterDraftItem> items;
  final String? quotedVersion;
  final int? quotedPayablePaise;
  final bool approvalPending;
  final bool submitUncertain;
  final String? remoteOrderId;
  final String? stockNotice;
  final PendingLedgerOp? pendingLedgerOp;
  final DateTime updatedAt;

  const CounterDraft({
    required this.draftId,
    required this.ownerUserId,
    this.revision = 1,
    this.financialRevision = 1,
    this.customerId,
    this.customerName,
    this.customerGstin,
    this.customerStateCode,
    this.customerRegType,
    this.customerTallyLedger,
    this.customerTallyGuid,
    this.notes = '',
    this.items = const [],
    this.quotedVersion,
    this.quotedPayablePaise,
    this.approvalPending = false,
    this.submitUncertain = false,
    this.remoteOrderId,
    this.stockNotice,
    this.pendingLedgerOp,
    required this.updatedAt,
  });

  static CounterDraft create({required String ownerUserId}) => CounterDraft(
        draftId: 'ctr-${const Uuid().v4()}',
        ownerUserId: ownerUserId,
        revision: 1,
        financialRevision: 1,
        updatedAt: DateTime.now().toUtc(),
      );

  /// Display-only notes update: increments [revision] for storage ordering
  /// WITHOUT bumping [financialRevision] or clearing a valid financial quote.
  CounterDraft withNotes(String nextNotes) => CounterDraft(
        draftId: draftId,
        ownerUserId: ownerUserId,
        revision: revision + 1,
        financialRevision: financialRevision,
        customerId: customerId,
        customerName: customerName,
        customerGstin: customerGstin,
        customerStateCode: customerStateCode,
        customerRegType: customerRegType,
        customerTallyLedger: customerTallyLedger,
        customerTallyGuid: customerTallyGuid,
        notes: nextNotes,
        items: items,
        quotedVersion: quotedVersion,
        quotedPayablePaise: quotedPayablePaise,
        approvalPending: approvalPending,
        submitUncertain: submitUncertain,
        remoteOrderId: remoteOrderId,
        stockNotice: stockNotice,
        pendingLedgerOp: pendingLedgerOp,
        updatedAt: DateTime.now().toUtc(),
      );

  /// Clears buyer-specific quote/notes/approval state when switching buyers.
  CounterDraft withCustomer({
    required String? id,
    String? name,
    String? gstin,
    String? stateCode,
    String? regType,
    String? tallyLedger,
    String? tallyGuid,
    String? newDraftId,
    bool preservePendingLedgerOp = false,
  }) =>
      CounterDraft(
        draftId: newDraftId ?? draftId,
        ownerUserId: ownerUserId,
        revision: revision + 1,
        financialRevision: financialRevision + 1,
        customerId: id,
        customerName: name,
        customerGstin: gstin,
        customerStateCode: stateCode,
        customerRegType: regType,
        customerTallyLedger: tallyLedger,
        customerTallyGuid: tallyGuid,
        notes: id == customerId ? notes : '',
        items: items,
        quotedVersion: null,
        quotedPayablePaise: null,
        approvalPending: false,
        submitUncertain: false,
        remoteOrderId: newDraftId != null ? null : remoteOrderId,
        stockNotice: null,
        pendingLedgerOp: (preservePendingLedgerOp && id == customerId)
            ? pendingLedgerOp
            : null,
        updatedAt: DateTime.now().toUtc(),
      );

  CounterDraft copyWith({
    List<CounterDraftItem>? items,
    String? notes,
    String? quotedVersion,
    int? quotedPayablePaise,
    bool clearQuote = false,
    bool? approvalPending,
    bool? submitUncertain,
    String? remoteOrderId,
    String? stockNotice,
    PendingLedgerOp? pendingLedgerOp,
    bool clearPendingLedgerOp = false,
  }) {
    final itemsChanged = items != null;
    return CounterDraft(
      draftId: draftId,
      ownerUserId: ownerUserId,
      revision: revision + 1,
      financialRevision:
          (itemsChanged || clearQuote) ? financialRevision + 1 : financialRevision,
      customerId: customerId,
      customerName: customerName,
      customerGstin: customerGstin,
      customerStateCode: customerStateCode,
      customerRegType: customerRegType,
      customerTallyLedger: customerTallyLedger,
      customerTallyGuid: customerTallyGuid,
      notes: notes ?? this.notes,
      items: items ?? this.items,
      quotedVersion: clearQuote ? null : (quotedVersion ?? this.quotedVersion),
      quotedPayablePaise:
          clearQuote ? null : (quotedPayablePaise ?? this.quotedPayablePaise),
      approvalPending: approvalPending ?? this.approvalPending,
      submitUncertain: submitUncertain ?? this.submitUncertain,
      remoteOrderId: remoteOrderId ?? this.remoteOrderId,
      stockNotice: stockNotice ?? this.stockNotice,
      pendingLedgerOp: clearPendingLedgerOp
          ? null
          : (pendingLedgerOp ?? this.pendingLedgerOp),
      updatedAt: DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toJson() => {
        'draft_id': draftId,
        'owner_user_id': ownerUserId,
        'revision': revision,
        'financial_revision': financialRevision,
        'customer_id': customerId,
        'customer_name': customerName,
        'customer_gstin': customerGstin,
        'customer_state_code': customerStateCode,
        'customer_reg_type': customerRegType,
        'customer_tally_ledger': customerTallyLedger,
        'customer_tally_guid': customerTallyGuid,
        'notes': notes,
        'items': items.map((e) => e.toJson()).toList(),
        'quoted_version': quotedVersion,
        'quoted_payable_paise': quotedPayablePaise,
        'approval_pending': approvalPending,
        'submit_uncertain': submitUncertain,
        'remote_order_id': remoteOrderId,
        'stock_notice': stockNotice,
        'pending_ledger_op': pendingLedgerOp?.toJson(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  factory CounterDraft.fromJson(Map<String, dynamic> j) => CounterDraft(
        draftId: j['draft_id'] as String,
        ownerUserId: j['owner_user_id'] as String,
        revision: (j['revision'] as num?)?.toInt() ?? 1,
        financialRevision: (j['financial_revision'] as num?)?.toInt() ??
            (j['revision'] as num?)?.toInt() ??
            1,
        customerId: j['customer_id'] as String?,
        customerName: j['customer_name'] as String?,
        customerGstin: j['customer_gstin'] as String?,
        customerStateCode: j['customer_state_code'] as String?,
        customerRegType: j['customer_reg_type'] as String?,
        customerTallyLedger: j['customer_tally_ledger'] as String?,
        customerTallyGuid: j['customer_tally_guid'] as String?,
        notes: j['notes'] as String? ?? '',
        items: (j['items'] as List<dynamic>? ?? const [])
            .map((e) =>
                CounterDraftItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        quotedVersion: j['quoted_version'] as String?,
        quotedPayablePaise: (j['quoted_payable_paise'] as num?)?.toInt(),
        approvalPending: j['approval_pending'] as bool? ?? false,
        submitUncertain: j['submit_uncertain'] as bool? ?? false,
        remoteOrderId: j['remote_order_id'] as String?,
        stockNotice: j['stock_notice'] as String?,
        pendingLedgerOp: j['pending_ledger_op'] is Map
            ? PendingLedgerOp.fromJson(
                Map<String, dynamic>.from(j['pending_ledger_op'] as Map))
            : null,
        updatedAt: DateTime.tryParse(j['updated_at'] as String? ?? '') ??
            DateTime.now().toUtc(),
      );
}

/// Environment- and user-scoped serialized persistence for counter drafts and
/// pending Tally ledger recovery identities (`Fix 1`, `Fix 3`, `Fix 4`).
/// - Serializes all writes/deletes through a single chain.
/// - Refuses to let stale lower revisions overwrite newer revisions.
/// - Tracks deleted-draft tombstones so delayed writes never resurrect a deleted draft.
class CounterDraftStore {
  CounterDraftStore._();

  static bool _draining = false;
  static final List<Future<void> Function()> _queue = [];

  static String _scope(String userId) {
    final host = Uri.tryParse(AppConfig.target.url)?.host ?? 'local';
    final env = AppConfig.target.environment.isEmpty
        ? 'local'
        : AppConfig.target.environment;
    return '$env:$host:$userId';
  }

  static String storageKey(String userId) => 'counter_drafts:${_scope(userId)}';
  static String activeDraftKey(String userId) =>
      'counter_active_draft:${_scope(userId)}';
  static String deletedKey(String userId) =>
      'counter_drafts_deleted:${_scope(userId)}';
  static String pendingLedgerKey(String userId) =>
      'counter_pending_ledger_ops:${_scope(userId)}';

  /// Reads the user's explicitly last-activated draft ID (independent of
  /// background persistence order so late saves cannot steal restore focus).
  static Future<String?> loadActiveDraftId(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(activeDraftKey(userId));
  }

  static Future<void> setActiveDraftId(String userId, String? draftId) =>
      _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final bool ok;
        try {
          ok = (draftId == null || draftId.isEmpty)
              ? await prefs.remove(activeDraftKey(userId))
              : await prefs.setString(activeDraftKey(userId), draftId);
        } catch (_) {
          try {
            await prefs.reload();
          } catch (_) {}
          rethrow;
        }
        if (!ok) {
          try {
            await prefs.reload();
          } catch (_) {}
          throw StateError('Could not save active counter draft selection.');
        }
      });

  static Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue.add(() async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    if (!_draining) {
      unawaited(_drain());
    }
    return completer.future;
  }

  static Future<void> _drain() async {
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final task = _queue.removeAt(0);
        await task();
      }
    } finally {
      _draining = false;
    }
  }

  static Future<Set<String>> _loadDeleted(
    SharedPreferences prefs,
    String userId,
  ) async {
    final raw = prefs.getStringList(deletedKey(userId));
    return raw == null ? <String>{} : raw.toSet();
  }

  static Future<List<CounterDraft>> loadAll(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey(userId));
    if (raw == null || raw.isEmpty) return const [];
    final deleted = await _loadDeleted(prefs, userId);
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) =>
              CounterDraft.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((d) => d.ownerUserId == userId && !deleted.contains(d.draftId))
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveDraft(CounterDraft draft) => _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final deleted = await _loadDeleted(prefs, draft.ownerUserId);
        // Never resurrect a draft that has already been explicitly discarded.
        if (deleted.contains(draft.draftId)) {
          return;
        }
        final current = await loadAll(draft.ownerUserId);
        final existingIdx =
            current.indexWhere((d) => d.draftId == draft.draftId);
        // Never let a stale async save overwrite a newer revision.
        if (existingIdx >= 0 && current[existingIdx].revision > draft.revision) {
          return;
        }
        final next = current
            .where((d) => d.draftId != draft.draftId)
            .toList()
          ..insert(0, draft);
        final bool ok;
        try {
          ok = await prefs.setString(
            storageKey(draft.ownerUserId),
            jsonEncode(next.map((d) => d.toJson()).toList()),
          );
        } catch (_) {
          try {
            await prefs.reload();
          } catch (_) {}
          rethrow;
        }
        if (!ok) {
          // Roll back SharedPreferences' optimistic in-memory cache so failed
          // writes can never masquerade as saved data on later reads.
          try {
            await prefs.reload();
          } catch (_) {}
          throw StateError('Could not save counter draft on this device.');
        }
      });

  static Future<void> deleteDraft(String userId, String draftId) =>
      _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final deleted = await _loadDeleted(prefs, userId);
        deleted.add(draftId);
        // Cap tombstone history reasonably while preserving recent deletes.
        final list = deleted.toList();
        final capped = list.length > 200 ? list.sublist(list.length - 200) : list;
        final bool tOk;
        try {
          tOk = await prefs.setStringList(deletedKey(userId), capped);
        } catch (_) {
          try {
            await prefs.reload();
          } catch (_) {}
          rethrow;
        }
        if (!tOk) {
          try {
            await prefs.reload();
          } catch (_) {}
          throw StateError('Could not record counter draft deletion.');
        }
        final remaining = (await loadAll(userId))
            .where((d) => d.draftId != draftId)
            .toList();
        final bool ok;
        try {
          ok = await prefs.setString(
            storageKey(userId),
            jsonEncode(remaining.map((d) => d.toJson()).toList()),
          );
        } catch (_) {
          try {
            await prefs.reload();
          } catch (_) {}
          rethrow;
        }
        if (!ok) {
          try {
            await prefs.reload();
          } catch (_) {}
          throw StateError('Could not delete counter draft.');
        }
      });

  // ── Durable per-(user, customer) pending ledger operation identity ──

  static Future<Map<String, PendingLedgerOp>> loadPendingLedgerOps(
    String userId,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(pendingLedgerKey(userId));
    if (raw == null || raw.isEmpty) return const {};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final out = <String, PendingLedgerOp>{};
      map.forEach((key, value) {
        if (value is Map) {
          final op = PendingLedgerOp.fromJson(Map<String, dynamic>.from(value));
          if (op.ownerUserId == userId) {
            out[key] = op;
          }
        }
      });
      return out;
    } catch (_) {
      return const {};
    }
  }

  static Future<void> savePendingLedgerOp(PendingLedgerOp op) =>
      _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final current =
            Map<String, PendingLedgerOp>.from(await loadPendingLedgerOps(op.ownerUserId));
        current[op.customerId] = op;
        final bool ok;
        try {
          ok = await prefs.setString(
            pendingLedgerKey(op.ownerUserId),
            jsonEncode({
              for (final e in current.entries) e.key: e.value.toJson(),
            }),
          );
        } catch (_) {
          try {
            await prefs.reload();
          } catch (_) {}
          rethrow;
        }
        if (!ok) {
          try {
            await prefs.reload();
          } catch (_) {}
          throw StateError('Could not persist pending ledger operation identity.');
        }
      });

  static Future<void> clearPendingLedgerOp(String userId, String customerId) =>
      _serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final current =
            Map<String, PendingLedgerOp>.from(await loadPendingLedgerOps(userId));
        if (!current.containsKey(customerId)) return;
        current.remove(customerId);
        final bool ok;
        try {
          ok = await prefs.setString(
            pendingLedgerKey(userId),
            jsonEncode({
              for (final e in current.entries) e.key: e.value.toJson(),
            }),
          );
        } catch (_) {
          try {
            await prefs.reload();
          } catch (_) {}
          rethrow;
        }
        if (!ok) {
          try {
            await prefs.reload();
          } catch (_) {}
          throw StateError('Could not clear pending ledger operation identity.');
        }
      });
}
