// ─────────────────────────────────────────────────────────────
// cart_provider.dart — Riverpod cart state with local persistence
// ─────────────────────────────────────────────────────────────
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_config.dart';
import '../../../core/db/local_database.dart';
import '../../../core/db/offline_repository.dart';
import '../../../features/customer/providers/customer_provider.dart';
import '../../../shared/models/models.dart';

class CartCheckoutSnapshot {
  final String operationId;
  final String userId;
  final String? scopeId;
  final String basketId;
  final Map<String, int> submittedQtyByVariantId;
  final Map<String, String> submittedLineIdsByVariantId;

  const CartCheckoutSnapshot({
    required this.operationId,
    required this.userId,
    required this.scopeId,
    required this.basketId,
    required this.submittedQtyByVariantId,
    required this.submittedLineIdsByVariantId,
  });
}

/// Immutable checkout operation captured synchronously BEFORE the first `await`
/// so edits, removals, re-additions, disposals, or scope switches during draft
/// persistence or network calls can never mutate submitted items or corrupt cleanup.
class CheckoutOperation {
  final String localDraftId;
  final String environment;
  final String userId;
  final String? scopeId;
  final String basketRevision;
  final String fingerprint;
  final List<CartItem> items;
  final CartCheckoutSnapshot snapshot;
  final String? notes;
  final DateTime createdAt;

  const CheckoutOperation({
    required this.localDraftId,
    required this.environment,
    required this.userId,
    required this.scopeId,
    required this.basketRevision,
    required this.fingerprint,
    required this.items,
    required this.snapshot,
    this.notes,
    required this.createdAt,
  });
}

class CartNotifier extends Notifier<List<CartItem>> {
  static const _uuid = Uuid();
  String? _activeUserId;
  String? _activeScopeId;
  String _activeRevision = 'legacy';
  bool _freshBasketAfterSubmit = false;
  String? _pendingDraftId;
  String? _pendingDraftFp;
  final Set<String> _appliedOpIds = <String>{};

  Future<void> _opQueue = Future<void>.value();

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final next = _opQueue.then((_) => action(), onError: (_) => action());
    _opQueue = next.then((_) {}, onError: (_) {});
    return next;
  }

  String _legacyUserKey(String userId) => '${AppConfig.target.cartKey}_$userId';

  String _migrationMarkerKey(String userId) => '${AppConfig.target.cartKey}_migrated_$userId';

  String _revisionKey(String userId, String? scopeId) =>
      '${AppConfig.target.cartKey}_rev_${userId}_${scopeId ?? 'rep'}';

  String _submittedReconcileKey(String userId, String? scopeId) =>
      '${AppConfig.target.cartKey}_submitted_${userId}_${scopeId ?? 'rep'}';

  String _basketFingerprint(List<CartItem> items) {
    final parts = items.map((i) => '${i.variant.id}:${i.qty}').toList()..sort();
    return parts.join('|');
  }

  bool _isLegacyAlreadyMigrated(SharedPreferences prefs, String userId, List<CartItem> legacyItems) {
    final rawMarker = prefs.getString(_migrationMarkerKey(userId));
    if (rawMarker == null || rawMarker.isEmpty) return false;
    try {
      final m = jsonDecode(rawMarker) as Map<String, dynamic>;
      return m['fingerprint'] == _basketFingerprint(legacyItems);
    } catch (_) {
      return false;
    }
  }

  String _storageKeyFor(String? userId, String? scopeId) =>
      scopeId != null
          ? '${AppConfig.target.cartKey}_${userId ?? 'anon'}_$scopeId'
          : '${AppConfig.target.cartKey}_${userId ?? 'anon'}';

  @override
  List<CartItem> build() {
    final auth = ref.watch(authProvider);
    final userId = auth.user?.id;
    final isCustomer = auth.role == AppRole.customer;
    final memberships = isCustomer ? ref.watch(activeDealerMembershipsProvider).valueOrNull : null;
    final selectedDealerId = isCustomer
        ? ref.watch(currentCustomerProvider).valueOrNull?.id
        : ref.watch(activeCustomerProvider)?.id;
    final scopeId = isCustomer
        ? (selectedDealerId ?? 'unselected')
        : (selectedDealerId ?? 'rep_unselected');
    final canAutoMigrate = isCustomer &&
        selectedDealerId != null &&
        memberships != null &&
        memberships.length == 1;

    _activeUserId = userId;
    _activeScopeId = scopeId;
    _activeRevision = 'legacy';
    _freshBasketAfterSubmit = false;
    _pendingDraftId = null;
    _pendingDraftFp = null;
    if (userId != null) {
      _restoreCart(userId, scopeId, canAutoMigrate);
    }
    return [];
  }

  List<CartItem> _decodeCart(String raw) {
    final decoded = jsonDecode(raw) as List<dynamic>;
    return decoded.map((entry) {
      final m = entry as Map<String, dynamic>;
      final variant = Variant(
        id: m['id'] as String,
        seriesId: m['series_id'] as String,
        name: m['name'] as String,
        mrp: (m['mrp'] as num).toDouble(),
        stdPkgQty: m['std_pkg_qty'] as int? ?? 1,
        boxPkgQty: m['box_pkg_qty'] as int? ?? 1,
        hsnCode: m['hsn_code'] as String?,
        gstRatePct: (m['gst_rate_pct'] as num?)?.toDouble() ?? 18.0,
        tallyUnit: m['tally_unit'] as String? ?? 'Nos',
        currentDiscountRate: (m['current_discount_rate'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.tryParse(m['created_at'] as String? ?? '') ?? DateTime.now(),
      );
      return CartItem(
        variant: variant,
        qty: m['qty'] as int,
        lineId: (m['line_id'] as String?) ?? 'legacy_${variant.id}',
      );
    }).toList();
  }

  String _encodeCart(List<CartItem> items) => jsonEncode(
        items
            .map((i) => {
                  'id': i.variant.id,
                  'series_id': i.variant.seriesId,
                  'name': i.variant.name,
                  'mrp': i.variant.mrp,
                  'std_pkg_qty': i.variant.stdPkgQty,
                  'box_pkg_qty': i.variant.boxPkgQty,
                  'hsn_code': i.variant.hsnCode,
                  'gst_rate_pct': i.variant.gstRatePct,
                  'tally_unit': i.variant.tallyUnit,
                  'current_discount_rate': i.variant.currentDiscountRate,
                  'created_at': i.variant.createdAt.toIso8601String(),
                  'qty': i.qty,
                  if (i.lineId != null) 'line_id': i.lineId,
                })
            .toList(),
      );

  bool _sameCartContents(List<CartItem> a, List<CartItem> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].variant.id != b[i].variant.id || a[i].qty != b[i].qty) {
        return false;
      }
    }
    return true;
  }

  /// Shared safe migration helper: validates original, verifies durable write
  /// (bypassing SharedPreferences in-memory cache via reload), and only then
  /// removes the legacy key.
  Future<List<CartItem>?> _migrateLegacyBasket({
    required SharedPreferences prefs,
    required String userId,
    required String targetDealerId,
  }) async {
    final activeDealers = ref.read(activeDealerMembershipsProvider).valueOrNull ?? const <Customer>[];
    if (!activeDealers.any((d) => d.id == targetDealerId)) {
      ref.read(lastCartRecoveryErrorProvider.notifier).state =
          'Target dealer is not an active authorized membership.';
      return null;
    }

    final targetKey = _storageKeyFor(userId, targetDealerId);
    if (prefs.containsKey(targetKey) && (prefs.getString(targetKey)?.isNotEmpty ?? false)) {
      return null; // Never overwrite a valid existing destination basket
    }

    final legacyKey = _legacyUserKey(userId);
    final legacyRaw = prefs.getString(legacyKey);
    if (legacyRaw == null || legacyRaw.isEmpty) return null;

    final parsed = _decodeCart(legacyRaw);
    if (parsed.isEmpty) return null;

    if (_isLegacyAlreadyMigrated(prefs, userId, parsed)) {
      try {
        await prefs.remove(legacyKey);
      } catch (_) {}
      return null;
    }

    bool wrote = false;
    try {
      wrote = await prefs.setString(targetKey, legacyRaw);
    } catch (e) {
      await prefs.reload();
      ref.read(lastCartRecoveryErrorProvider.notifier).state = e.toString();
      return null;
    }
    if (!wrote) {
      await prefs.reload();
      ref.read(lastCartRecoveryErrorProvider.notifier).state =
          'Could not persist migrated basket to storage.';
      return null;
    }

    // Bypass in-memory cache to verify the durable platform store holds the replacement
    await prefs.reload();
    final verifiedRaw = prefs.getString(targetKey);
    if (verifiedRaw == null || verifiedRaw.isEmpty) {
      ref.read(lastCartRecoveryErrorProvider.notifier).state =
          'Migrated basket failed durable readback verification.';
      return null;
    }
    final verified = _decodeCart(verifiedRaw);
    if (!_sameCartContents(parsed, verified)) {
      ref.read(lastCartRecoveryErrorProvider.notifier).state =
          'Migrated basket contents did not match original.';
      return null;
    }

    // Record durable migration completion BEFORE attempting legacy removal
    final markerKey = _migrationMarkerKey(userId);
    final markerPayload = jsonEncode({
      'dealer_id': targetDealerId,
      'fingerprint': _basketFingerprint(parsed),
    });
    try {
      await prefs.setString(markerKey, markerPayload);
      await prefs.reload();
    } catch (_) {
      // Best-effort marker write; proceed to legacy removal
    }

    try {
      final removed = await prefs.remove(legacyKey);
      if (!removed) {
        await prefs.reload();
      }
    } catch (_) {
      await prefs.reload();
    }
    ref.read(lastCartRecoveryErrorProvider.notifier).state = null;
    return verified;
  }

  Future<void> _restoreCart(String expectedUserId, String? expectedScopeId, bool canAutoMigrate) {
    return _enqueue(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final key = _storageKeyFor(expectedUserId, expectedScopeId);
        var raw = prefs.getString(key);
        final isScoped = expectedScopeId != null &&
            expectedScopeId != 'unselected' &&
            expectedScopeId != 'rep_unselected';

        // 1. Authoritative SQLite scoped cart lookup (N05, N06, R01, R02).
        // Committed SQLite rows ALWAYS take precedence over stale, missing, or corrupt
        // SharedPreferences compatibility mirrors. A SQLite read error MUST NOT be treated
        // as "no cart exists" and MUST NOT silently overwrite data from an older mirror.
        Map<String, Object?>? dbRow;
        if (isScoped && LocalDatabase.instance.isInitialized) {
          try {
            dbRow = await OfflineRepository.readScopedCartFromDb(
              ownerUserId: expectedUserId,
              scopeId: expectedScopeId,
            );
          } catch (e) {
            ref.read(lastCartRecoveryErrorProvider.notifier).state =
                'Could not read authoritative SQLite cart: $e';
            return;
          }
          if (dbRow != null && _activeUserId == expectedUserId && _activeScopeId == expectedScopeId) {
            final isDeleted = (dbRow['is_deleted'] as int? ?? 0) != 0;
            final dbRev = (dbRow['revision'] as String?) ?? 'legacy';
            final dbItemsJson = (dbRow['items_json'] as String?) ?? '[]';
            final dbDraftId = dbRow['pending_draft_id'] as String?;
            final dbDraftFp = dbRow['pending_draft_fp'] as String?;

            if (isDeleted) {
              // Deletion tombstone wins over stale SP mirror; finish cleaning SP mirror best-effort.
              _activeRevision = dbRev;
              _pendingDraftId = null;
              _pendingDraftFp = null;
              if (raw != null && raw.isNotEmpty) {
                try {
                  final removed = await prefs.remove(key);
                  await prefs.setString(_revisionKey(expectedUserId, expectedScopeId), dbRev);
                  await prefs.remove(_submittedReconcileKey(expectedUserId, expectedScopeId));
                  await prefs.remove(_pendingDraftKey(expectedUserId, expectedScopeId));
                  await prefs.reload();
                  if (removed && !prefs.containsKey(key)) {
                    await OfflineRepository.deleteScopedCartFromDb(
                      ownerUserId: expectedUserId,
                      scopeId: expectedScopeId,
                    );
                  }
                } catch (_) {
                  await prefs.reload();
                }
              } else {
                // SP already clean; remove tombstone row so table stays tidy (reconciliation log remains).
                try {
                  await OfflineRepository.deleteScopedCartFromDb(
                    ownerUserId: expectedUserId,
                    scopeId: expectedScopeId,
                  );
                } catch (_) {}
              }
              return;
            }

            // Authoritative active SQLite cart exists: restore strictly from SQLite even when
            // SharedPreferences holds stale, missing, or corrupt mirror contents (R01).
            List<CartItem> dbItems;
            try {
              dbItems = _decodeCart(dbItemsJson);
            } catch (e) {
              ref.read(lastCartRecoveryErrorProvider.notifier).state =
                  'Stored SQLite cart data is invalid: $e';
              return;
            }
            if (dbItems.isNotEmpty) {
              _activeRevision = dbRev;
              final expectedFp = '${dbRev}_${_basketFingerprint(dbItems)}';

              // R02: Bind pending draft ID ONLY when stored fingerprint EXACTLY matches this basket.
              if (dbDraftId != null &&
                  dbDraftId.isNotEmpty &&
                  dbDraftFp != null &&
                  dbDraftFp == expectedFp) {
                _pendingDraftId = dbDraftId;
                _pendingDraftFp = dbDraftFp;
              } else {
                _pendingDraftId = null;
                _pendingDraftFp = null;
                final draftKey = _pendingDraftKey(expectedUserId, expectedScopeId);
                final draftRaw = prefs.getString(draftKey);
                if (draftRaw != null && draftRaw.isNotEmpty) {
                  try {
                    final dm = jsonDecode(draftRaw) as Map<String, dynamic>;
                    final envOk = dm['env'] == AppConfig.target.environment;
                    final userOk = dm['user_id'] == expectedUserId;
                    final scopeOk = dm['scope_id'] == null || dm['scope_id'] == expectedScopeId;
                    final fpOk = dm['fp'] == expectedFp;
                    final idOk = dm['draft_id'] is String && (dm['draft_id'] as String).trim().isNotEmpty;
                    if (envOk && userOk && scopeOk && fpOk && idOk) {
                      _pendingDraftId = (dm['draft_id'] as String).trim();
                      _pendingDraftFp = expectedFp;
                    }
                  } catch (_) {}
                }
              }

              if (state.isEmpty) {
                state = dbItems
                    .map((i) => CartItem(
                          variant: i.variant,
                          qty: i.qty,
                          lineId: i.lineId ?? 'legacy_${i.variant.id}',
                        ))
                    .toList();
              }

              // Repair SP compatibility mirror if missing, corrupt, or stale relative to SQLite
              bool mirrorMatches = false;
              if (raw != null && raw.isNotEmpty) {
                try {
                  final spItems = _decodeCart(raw);
                  final spRev = prefs.getString(_revisionKey(expectedUserId, expectedScopeId));
                  mirrorMatches = _sameCartContents(dbItems, spItems) && spRev == dbRev;
                } catch (_) {
                  mirrorMatches = false;
                }
              }
              if (!mirrorMatches) {
                try {
                  await prefs.setString(key, _encodeCart(dbItems));
                  await prefs.setString(_revisionKey(expectedUserId, expectedScopeId), dbRev);
                  await prefs.reload();
                } catch (_) {
                  await prefs.reload();
                }
              }
              return;
            }
          }
        }

        // Backward-compatible single-dealer legacy cart recovery (idempotent, never overwrites)
        if ((raw == null || raw.isEmpty) &&
            canAutoMigrate &&
            expectedScopeId != null &&
            expectedScopeId != 'unselected' &&
            !prefs.containsKey(key)) {
          final migrated = await _migrateLegacyBasket(
            prefs: prefs,
            userId: expectedUserId,
            targetDealerId: expectedScopeId,
          );
          if (migrated != null && _activeUserId == expectedUserId && _activeScopeId == expectedScopeId) {
            if (LocalDatabase.instance.isInitialized) {
              await OfflineRepository.saveScopedCartToDb(
                ownerUserId: expectedUserId,
                scopeId: expectedScopeId,
                revision: _activeRevision,
                itemsJson: _encodeCart(migrated),
                migratedFromPrefs: true,
              );
            }
            if (state.isEmpty) state = migrated;
            return;
          }
          await prefs.reload();
          raw = prefs.getString(key);
        }

        if (raw == null || raw.isEmpty) return;
        if (_activeUserId != expectedUserId || _activeScopeId != expectedScopeId) return;

        var restored = _decodeCart(raw);
        final currentRev = prefs.getString(_revisionKey(expectedUserId, expectedScopeId)) ?? 'legacy';
        _activeRevision = currentRev;

        // Idempotent snapshot-based reconciliation: only applies if the stored basket
        // still matches the pre-checkout base snapshot (or legacy revision without snapshot).
        final reconcileKey = _submittedReconcileKey(expectedUserId, expectedScopeId);
        final reconcileRaw = prefs.getString(reconcileKey);
        if (reconcileRaw != null && reconcileRaw.isNotEmpty) {
          try {
            final parsedRec = jsonDecode(reconcileRaw);
            if (parsedRec is Map<String, dynamic> && parsedRec.containsKey('revision')) {
              final recOpId = parsedRec['op_id'] as String?;
              final recRev = parsedRec['revision'] as String?;
              final baseFp = parsedRec['base_fingerprint'] as String?;
              final expectedFp = parsedRec['expected_fingerprint'] as String?;
              final currentFp = _basketFingerprint(restored);

              final alreadyInDb = isScoped &&
                  recOpId != null &&
                  recOpId.isNotEmpty &&
                  LocalDatabase.instance.isInitialized &&
                  await OfflineRepository.hasCartReconciliation(
                    ownerUserId: expectedUserId,
                    scopeId: expectedScopeId,
                    opId: recOpId,
                  );

              if (alreadyInDb) {
                try {
                  await prefs.remove(reconcileKey);
                  await prefs.reload();
                } catch (_) {
                  await prefs.reload();
                }
              } else if (baseFp != null && expectedFp != null) {
                if (currentFp == baseFp && recRev == currentRev) {
                  // Pre-checkout basket is still on disk: apply expected_items idempotently
                  final rawExpected = parsedRec['expected_items'];
                  if (rawExpected is List) {
                    restored = _decodeCart(jsonEncode(rawExpected));
                  } else {
                    restored = const <CartItem>[];
                  }
                  if (isScoped && LocalDatabase.instance.isInitialized) {
                    if (restored.isEmpty) {
                      await OfflineRepository.markScopedCartDeletedInDb(
                        ownerUserId: expectedUserId,
                        scopeId: expectedScopeId,
                        revision: currentRev,
                        opId: recOpId,
                      );
                    } else {
                      await OfflineRepository.saveScopedCartToDb(
                        ownerUserId: expectedUserId,
                        scopeId: expectedScopeId,
                        revision: currentRev,
                        itemsJson: _encodeCart(restored),
                        lastOpId: recOpId,
                      );
                    }
                  }
                  bool cleaned = false;
                  try {
                    if (restored.isEmpty) {
                      cleaned = await prefs.remove(key);
                      await prefs.reload();
                      if (prefs.containsKey(key)) cleaned = false;
                    } else {
                      cleaned = await prefs.setString(key, _encodeCart(restored));
                      await prefs.reload();
                      final checkRaw = prefs.getString(key);
                      cleaned = cleaned && checkRaw != null && _sameCartContents(restored, _decodeCart(checkRaw));
                    }
                  } catch (_) {
                    cleaned = false;
                    await prefs.reload();
                  }
                  if (cleaned) {
                    if (restored.isEmpty && isScoped && LocalDatabase.instance.isInitialized) {
                      await OfflineRepository.deleteScopedCartFromDb(
                        ownerUserId: expectedUserId,
                        scopeId: expectedScopeId,
                      );
                    }
                    try {
                      await prefs.remove(reconcileKey);
                      await prefs.reload();
                    } catch (_) {
                      await prefs.reload();
                    }
                  }
                } else if (currentFp == expectedFp || recRev != currentRev) {
                  try {
                    await prefs.remove(reconcileKey);
                    await prefs.reload();
                  } catch (_) {
                    await prefs.reload();
                  }
                } else {
                  try {
                    await prefs.remove(reconcileKey);
                    await prefs.reload();
                  } catch (_) {
                    await prefs.reload();
                  }
                }
              } else if (recRev == currentRev) {
                // Legacy marker fallback (without base_fingerprint)
                final qtyMap = (parsedRec['qty_by_variant'] as Map<String, dynamic>? ?? const {})
                    .map((k, v) => MapEntry(k, (v as num).toInt()));
                final reconciled = <CartItem>[];
                for (final item in restored) {
                  final subQty = qtyMap[item.variant.id] ?? 0;
                  final left = item.qty - subQty;
                  if (left > 0) {
                    reconciled.add(CartItem(variant: item.variant, qty: left));
                  }
                }
                restored = reconciled;
                bool cleaned = false;
                try {
                  if (restored.isEmpty) {
                    cleaned = await prefs.remove(key);
                  } else {
                    cleaned = await prefs.setString(key, _encodeCart(restored));
                  }
                } catch (_) {
                  cleaned = false;
                }
                if (cleaned) {
                  try {
                    await prefs.remove(reconcileKey);
                  } catch (_) {}
                }
              } else {
                try {
                  await prefs.remove(reconcileKey);
                } catch (_) {}
              }
            }
          } catch (e) {
            ref.read(lastCartRecoveryErrorProvider.notifier).state =
                'Cart reconciliation error: $e';
          }
        }

        // Restore pending draft request identity bound to environment, actor, scope, revision & contents
        final draftKey = _pendingDraftKey(expectedUserId, expectedScopeId);
        final draftRaw = prefs.getString(draftKey);
        if (draftRaw != null && draftRaw.isNotEmpty) {
          try {
            final dm = jsonDecode(draftRaw) as Map<String, dynamic>;
            final expectedFp = '${currentRev}_${_basketFingerprint(restored)}';
            final envOk = dm['env'] == null || dm['env'] == AppConfig.target.environment;
            final userOk = dm['user_id'] == null || dm['user_id'] == expectedUserId;
            if (envOk && userOk && dm['fp'] == expectedFp && (dm['draft_id'] as String?)?.isNotEmpty == true) {
              _pendingDraftId = dm['draft_id'] as String;
              _pendingDraftFp = expectedFp;
            }
          } catch (_) {}
        }

        // Migrate SharedPreferences-only scoped cart into SQLite on restore so SQLite stays authoritative
        if (isScoped &&
            restored.isNotEmpty &&
            dbRow == null &&
            LocalDatabase.instance.isInitialized) {
          try {
            await OfflineRepository.saveScopedCartToDb(
              ownerUserId: expectedUserId,
              scopeId: expectedScopeId,
              revision: currentRev,
              itemsJson: _encodeCart(restored),
              pendingDraftId: _pendingDraftId,
              migratedFromPrefs: true,
            );
          } catch (e) {
            ref.read(lastCartRecoveryErrorProvider.notifier).state =
                'Could not mirror restored cart into SQLite: $e';
          }
        }

        if (state.isEmpty && restored.isNotEmpty) {
          state = restored
              .map((i) => CartItem(
                    variant: i.variant,
                    qty: i.qty,
                    lineId: i.lineId ?? 'legacy_${i.variant.id}',
                  ))
              .toList();
        }
      } catch (e) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state = e.toString();
      }
    });
  }

  /// Explicit recovery for ambiguous multi-dealer legacy carts (never overwrites existing dealer cart).
  Future<bool> recoverLegacyCartToDealer(String dealerId) async {
    final userId = ref.read(authProvider).user?.id;
    if (userId == null || userId != _activeUserId) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final verified = await _migrateLegacyBasket(
        prefs: prefs,
        userId: userId,
        targetDealerId: dealerId,
      );
      if (verified == null) return false;
      if (_activeUserId == userId && _activeScopeId == dealerId) {
        state = verified;
      }
      return true;
    } catch (e) {
      ref.read(lastCartRecoveryErrorProvider.notifier).state = e.toString();
      return false;
    }
  }

  String _pendingDraftKey(String userId, String? scopeId) =>
      '${AppConfig.target.cartKey}_draft_${userId}_${scopeId ?? 'rep'}';

  /// Returns a synchronous, durable-per-basket [localDraftId] so repeated submit taps
  /// or retries after timeout reuse the same server request identity instead of allocating
  /// a fresh UUID per tap, without introducing an extra await before checkout calls.
  String getOrCreatePendingDraftId() {
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    if (userId == null) return _uuid.v4();
    final fp = '${_activeRevision}_${_basketFingerprint(state)}';
    if (_pendingDraftId != null && _pendingDraftFp == fp) {
      return _pendingDraftId!;
    }
    final draftId = _uuid.v4();
    _pendingDraftId = draftId;
    _pendingDraftFp = fp;
    final payload = jsonEncode({
      'env': AppConfig.target.environment,
      'user_id': userId,
      'scope_id': scopeId ?? 'rep',
      'revision': _activeRevision,
      'fp': fp,
      'draft_id': draftId,
    });
    _enqueue(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final ok = await prefs.setString(_pendingDraftKey(userId, scopeId), payload);
        await prefs.reload();
        final readBack = prefs.getString(_pendingDraftKey(userId, scopeId));
        if (!ok || readBack == null || readBack.isEmpty) {
          ref.read(lastCartRecoveryErrorProvider.notifier).state =
              'Could not durably persist order request identity.';
        }
      } catch (e) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state =
            'Could not durably persist order request identity: $e';
      }
    });
    return draftId;
  }

  /// Synchronously captures an immutable [CheckoutOperation] before ANY async boundary
  /// (draft persistence, credit check, network call, or offline save).
  CheckoutOperation beginCheckoutOperation({String? notes}) {
    final userId = _activeUserId;
    if (userId == null) {
      throw StateError('Cannot create checkout operation without an authenticated user.');
    }
    final scopeId = _activeScopeId;
    final basketRevision = _activeRevision;
    final frozenItems = List<CartItem>.unmodifiable(
      state.map((i) => CartItem(
            variant: i.variant,
            qty: i.qty,
            lineId: i.lineId ?? 'legacy_${i.variant.id}',
          )),
    );
    final fp = '${basketRevision}_${_basketFingerprint(frozenItems)}';
    final draftId = (_pendingDraftId != null && _pendingDraftFp == fp)
        ? _pendingDraftId!
        : _uuid.v4();
    final qtyMap = <String, int>{};
    final lineIdMap = <String, String>{};
    for (final item in frozenItems) {
      qtyMap[item.variant.id] = item.qty;
      lineIdMap[item.variant.id] = item.lineId ?? 'legacy_${item.variant.id}';
    }
    final snapshot = CartCheckoutSnapshot(
      operationId: draftId,
      userId: userId,
      scopeId: scopeId,
      basketId: basketRevision,
      submittedQtyByVariantId: Map<String, int>.unmodifiable(qtyMap),
      submittedLineIdsByVariantId: Map<String, String>.unmodifiable(lineIdMap),
    );
    return CheckoutOperation(
      localDraftId: draftId,
      environment: AppConfig.target.environment,
      userId: userId,
      scopeId: scopeId,
      basketRevision: basketRevision,
      fingerprint: fp,
      items: frozenItems,
      snapshot: snapshot,
      notes: notes,
      createdAt: DateTime.now().toUtc(),
    );
  }

  /// Durable async version that verifies the frozen request ID is written and read back
  /// before allowing network submission. Throws if storage fails.
  /// When [operation] is supplied, persists that immutable pre-captured operation and
  /// never re-reads mutable active cart state after an await.
  Future<String> ensurePendingDraftId({CheckoutOperation? operation}) async {
    final userId = operation?.userId ?? _activeUserId;
    final scopeId = operation != null ? operation.scopeId : _activeScopeId;
    if (userId == null) {
      throw StateError('Cannot create request identity without an authenticated user.');
    }
    final revision = operation?.basketRevision ?? _activeRevision;
    final fp = operation?.fingerprint ?? '${revision}_${_basketFingerprint(state)}';
    final draftId = operation?.localDraftId ??
        ((_pendingDraftId != null && _pendingDraftFp == fp) ? _pendingDraftId! : _uuid.v4());
    final env = operation?.environment ?? AppConfig.target.environment;

    if (operation == null && _pendingDraftId != null && _pendingDraftFp == fp) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final existing = prefs.getString(_pendingDraftKey(userId, scopeId));
      if (existing != null && existing.isNotEmpty) {
        try {
          final dm = jsonDecode(existing) as Map<String, dynamic>;
          if (dm['draft_id'] == _pendingDraftId && dm['fp'] == fp) {
            return _pendingDraftId!;
          }
        } catch (_) {}
      }
    }
    final payload = jsonEncode({
      'env': env,
      'user_id': userId,
      'scope_id': scopeId ?? 'rep',
      'revision': revision,
      'fp': fp,
      'draft_id': draftId,
    });
    return _enqueue(() async {
      final prefs = await SharedPreferences.getInstance();
      final key = _pendingDraftKey(userId, scopeId);
      final ok = await prefs.setString(key, payload);
      if (!ok) {
        await prefs.reload();
        throw StateError('Failed to persist pending request ID before submission.');
      }
      await prefs.reload();
      final readBack = prefs.getString(key);
      if (readBack == null || readBack.isEmpty) {
        throw StateError('Pending request ID failed durable readback verification.');
      }
      // Verify exact identity and fingerprint readback (not just non-empty) (R02)
      try {
        final decoded = jsonDecode(readBack) as Map<String, dynamic>;
        if (decoded['draft_id'] != draftId ||
            decoded['fp'] != fp ||
            decoded['user_id'] != userId ||
            decoded['env'] != env) {
          throw StateError('Pending request ID readback did not match immutable operation.');
        }
      } catch (e) {
        throw StateError('Pending request ID readback verification failed: $e');
      }
      // Mirror draft identity + fingerprint onto authoritative SQLite scoped cart row ONLY IF
      // the stored basket contents still match this immutable operation's fingerprint (R02).
      if (scopeId != null &&
          scopeId != 'unselected' &&
          scopeId != 'rep_unselected' &&
          LocalDatabase.instance.isInitialized) {
        try {
          final existingDb = await OfflineRepository.readScopedCartFromDb(
            ownerUserId: userId,
            scopeId: scopeId,
          );
          if (existingDb != null && (existingDb['is_deleted'] as int? ?? 0) == 0) {
            final dbRev = (existingDb['revision'] as String?) ?? revision;
            final dbItemsJson = (existingDb['items_json'] as String?) ?? '[]';
            final dbItems = _decodeCart(dbItemsJson);
            final dbFp = '${dbRev}_${_basketFingerprint(dbItems)}';
            if (dbFp == fp) {
              await OfflineRepository.saveScopedCartToDb(
                ownerUserId: userId,
                scopeId: scopeId,
                revision: dbRev,
                itemsJson: dbItemsJson,
                pendingDraftId: draftId,
                pendingDraftFp: fp,
              );
            }
          }
        } catch (e) {
          ref.read(lastCartRecoveryErrorProvider.notifier).state =
              'Could not mirror pending request identity into SQLite: $e';
        }
      }
      // Only update in-memory cache if active basket still matches the persisted operation
      if (_activeUserId == userId &&
          _activeScopeId == scopeId &&
          _activeRevision == revision &&
          '${_activeRevision}_${_basketFingerprint(state)}' == fp) {
        _pendingDraftId = draftId;
        _pendingDraftFp = fp;
      }
      return draftId;
    });
  }

  /// Captures an immutable checkout context (user, dealer scope, basket generation,
  /// line provenance IDs, quantities, and operationId) before any async checkout call.
  CartCheckoutSnapshot captureCheckoutSnapshot({required String operationId}) {
    final userId = _activeUserId ?? '';
    final scopeId = _activeScopeId;
    final qtyMap = <String, int>{};
    final lineIdMap = <String, String>{};
    for (final item in state) {
      qtyMap[item.variant.id] = item.qty;
      lineIdMap[item.variant.id] = item.lineId ?? 'legacy_${item.variant.id}';
    }
    return CartCheckoutSnapshot(
      operationId: operationId,
      userId: userId,
      scopeId: scopeId,
      basketId: _activeRevision,
      submittedQtyByVariantId: qtyMap,
      submittedLineIdsByVariantId: lineIdMap,
    );
  }

  /// Idempotent cleanup using a pre-captured [CartCheckoutSnapshot].
  Future<void> clearSubmittedBasketFromSnapshot(CartCheckoutSnapshot snapshot) {
    return clearSubmittedBasket(
      expectedUserId: snapshot.userId,
      expectedScopeId: snapshot.scopeId,
      submittedQtyByVariantId: snapshot.submittedQtyByVariantId,
      operationId: snapshot.operationId,
      expectedBasketId: snapshot.basketId,
      submittedLineIdsByVariantId: snapshot.submittedLineIdsByVariantId,
    );
  }

  List<CartItem> _deductSubmittedLines({
    required List<CartItem> currentItems,
    required Map<String, int> submittedQtyByVariantId,
    Map<String, String>? submittedLineIdsByVariantId,
  }) {
    final nextRemaining = <CartItem>[];
    for (final item in currentItems) {
      final submittedQty = submittedQtyByVariantId[item.variant.id] ?? 0;
      if (submittedQty <= 0) {
        nextRemaining.add(item);
        continue;
      }
      if (submittedLineIdsByVariantId != null) {
        final expectedLineId = submittedLineIdsByVariantId[item.variant.id];
        final actualLineId = item.lineId ?? 'legacy_${item.variant.id}';
        if (expectedLineId != null && actualLineId != expectedLineId) {
          // Line was removed and re-added as a distinct line: preserve it intact.
          nextRemaining.add(item);
          continue;
        }
      }
      final leftover = item.qty - submittedQty;
      if (leftover > 0) {
        nextRemaining.add(CartItem(
          variant: item.variant,
          qty: leftover,
          lineId: item.lineId,
        ));
      }
    }
    return nextRemaining;
  }

  /// Ownership-safe basket clear after async online submission or offline save.
  /// Applies active-scope transitions synchronously before yielding, then enqueues
  /// immutable durable persistence so concurrent edits never get overwritten.
  Future<void> clearSubmittedBasket({
    required String expectedUserId,
    String? expectedScopeId,
    required Map<String, int> submittedQtyByVariantId,
    String? operationId,
    String? expectedBasketId,
    Map<String, String>? submittedLineIdsByVariantId,
  }) {
    if (submittedQtyByVariantId.isEmpty) return Future<void>.value();
    final opKey = operationId != null ? '$expectedUserId|${expectedScopeId ?? 'rep'}|$operationId' : null;
    if (opKey != null && _appliedOpIds.contains(opKey)) {
      return Future<void>.value();
    }

    final isActiveScope = _activeUserId == expectedUserId && _activeScopeId == expectedScopeId;
    if (isActiveScope) {
      if (opKey != null) _appliedOpIds.add(opKey);
      // If the basket generation was replaced (e.g. cleared/emptied and rebuilt), do not deduct.
      if (expectedBasketId != null && _activeRevision != expectedBasketId) {
        return Future<void>.value();
      }
      final baseItems = List<CartItem>.from(state);
      final submittedRevision = _activeRevision;
      final remaining = _deductSubmittedLines(
        currentItems: baseItems,
        submittedQtyByVariantId: submittedQtyByVariantId,
        submittedLineIdsByVariantId: submittedLineIdsByVariantId,
      );
      state = remaining;
      // Always rotate in-memory revision after a submission so any subsequent edit
      // starts a distinct basket generation (whether remaining was empty or partial).
      final nextRevision = _uuid.v4();
      _activeRevision = nextRevision;
      _freshBasketAfterSubmit = true;
      _pendingDraftId = null;
      _pendingDraftFp = null;

      return _persistCleanupSnapshot(
        expectedUserId: expectedUserId,
        expectedScopeId: expectedScopeId,
        submittedRevision: submittedRevision,
        nextRevision: nextRevision,
        baseItems: baseItems,
        remaining: remaining,
        submittedQtyByVariantId: submittedQtyByVariantId,
        operationId: operationId,
      );
    }

    // Inactive scope: enqueue serialized read-modify-write against durable storage
    return _enqueue(() async {
      if (opKey != null && _appliedOpIds.contains(opKey)) return;
      final targetKey = _storageKeyFor(expectedUserId, expectedScopeId);
      final revKey = _revisionKey(expectedUserId, expectedScopeId);
      final reconcileKey = _submittedReconcileKey(expectedUserId, expectedScopeId);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final submittedRevision = prefs.getString(revKey) ?? 'legacy';
        if (expectedBasketId != null && submittedRevision != expectedBasketId) {
          if (opKey != null) _appliedOpIds.add(opKey);
          return;
        }
        final existingRaw = prefs.getString(targetKey);
        final currentTargetItems = (existingRaw != null && existingRaw.isNotEmpty)
            ? _decodeCart(existingRaw)
            : const <CartItem>[];
        if (currentTargetItems.isEmpty) {
          if (opKey != null) _appliedOpIds.add(opKey);
          return;
        }
        final remaining = _deductSubmittedLines(
          currentItems: currentTargetItems,
          submittedQtyByVariantId: submittedQtyByVariantId,
          submittedLineIdsByVariantId: submittedLineIdsByVariantId,
        );
        if (opKey != null) _appliedOpIds.add(opKey);
        await _writeCleanupOutcome(
          prefs: prefs,
          expectedUserId: expectedUserId,
          expectedScopeId: expectedScopeId,
          targetKey: targetKey,
          revKey: revKey,
          reconcileKey: reconcileKey,
          submittedRevision: submittedRevision,
          nextRevision: _uuid.v4(),
          baseItems: currentTargetItems,
          remaining: remaining,
          submittedQtyByVariantId: submittedQtyByVariantId,
          operationId: operationId,
        );
      } catch (e) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state =
            'Order submitted, but local cart cleanup failed: $e';
      }
    });
  }

  Future<void> _persistCleanupSnapshot({
    required String expectedUserId,
    String? expectedScopeId,
    required String submittedRevision,
    required String nextRevision,
    required List<CartItem> baseItems,
    required List<CartItem> remaining,
    required Map<String, int> submittedQtyByVariantId,
    String? operationId,
  }) {
    return _enqueue(() async {
      final targetKey = _storageKeyFor(expectedUserId, expectedScopeId);
      final revKey = _revisionKey(expectedUserId, expectedScopeId);
      final reconcileKey = _submittedReconcileKey(expectedUserId, expectedScopeId);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        await _writeCleanupOutcome(
          prefs: prefs,
          expectedUserId: expectedUserId,
          expectedScopeId: expectedScopeId,
          targetKey: targetKey,
          revKey: revKey,
          reconcileKey: reconcileKey,
          submittedRevision: submittedRevision,
          nextRevision: nextRevision,
          baseItems: baseItems,
          remaining: remaining,
          submittedQtyByVariantId: submittedQtyByVariantId,
          operationId: operationId,
        );
      } catch (e) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state =
            'Order submitted, but local cart cleanup failed: $e';
      }
    });
  }

  Future<void> _writeCleanupOutcome({
    required SharedPreferences prefs,
    required String expectedUserId,
    String? expectedScopeId,
    required String targetKey,
    required String revKey,
    required String reconcileKey,
    required String submittedRevision,
    required String nextRevision,
    required List<CartItem> baseItems,
    required List<CartItem> remaining,
    required Map<String, int> submittedQtyByVariantId,
    String? operationId,
  }) async {
    final baseFingerprint = _basketFingerprint(baseItems);
    final expectedFingerprint = _basketFingerprint(remaining);
    final isScoped = expectedScopeId != null &&
        expectedScopeId != 'unselected' &&
        expectedScopeId != 'rep_unselected';

    // 1. Update AUTHORITATIVE SQLite scoped cart FIRST (N06).
    bool dbCleanupOk = true;
    if (isScoped && LocalDatabase.instance.isInitialized) {
      try {
        if (remaining.isEmpty) {
          await OfflineRepository.markScopedCartDeletedInDb(
            ownerUserId: expectedUserId,
            scopeId: expectedScopeId,
            revision: nextRevision,
            opId: operationId,
          );
        } else {
          await OfflineRepository.saveScopedCartToDb(
            ownerUserId: expectedUserId,
            scopeId: expectedScopeId,
            revision: nextRevision,
            itemsJson: _encodeCart(remaining),
            pendingDraftId: null,
            lastOpId: operationId,
          );
          if (operationId != null && operationId.isNotEmpty) {
            await OfflineRepository.recordCartReconciliation(
              ownerUserId: expectedUserId,
              scopeId: expectedScopeId,
              opId: operationId,
              revision: nextRevision,
              outcome: 'PARTIAL',
            );
          }
        }
      } catch (e) {
        dbCleanupOk = false;
        ref.read(lastCartRecoveryErrorProvider.notifier).state =
            'Order submitted, but authoritative SQLite cart cleanup failed: $e';
      }
    }

    // 2. Update SharedPreferences compatibility mirror.
    bool durableOk = false;
    try {
      if (remaining.isEmpty) {
        durableOk = await prefs.remove(targetKey);
        await prefs.reload();
        if (prefs.containsKey(targetKey)) durableOk = false;
        if (durableOk) {
          try {
            await prefs.setString(revKey, nextRevision);
            await prefs.reload();
          } catch (_) {
            await prefs.reload();
          }
        }
      } else {
        durableOk = await prefs.setString(targetKey, _encodeCart(remaining));
        await prefs.reload();
        final checkRaw = prefs.getString(targetKey);
        durableOk = durableOk && checkRaw != null && _sameCartContents(remaining, _decodeCart(checkRaw));
        if (durableOk) {
          try {
            await prefs.setString(revKey, nextRevision);
            await prefs.reload();
          } catch (_) {
            await prefs.reload();
          }
        }
      }
    } catch (_) {
      durableOk = false;
      await prefs.reload();
    }

    // 3. When BOTH SQLite and SharedPreferences confirmed empty, delete the tombstone row cleanly
    //    (local_cart_reconciliations retains op_id idempotency marker).
    //    If SP failed, keep the is_deleted=1 tombstone in SQLite so restart finishes cleanup safely!
    if (remaining.isEmpty && durableOk && dbCleanupOk && isScoped && LocalDatabase.instance.isInitialized) {
      try {
        await OfflineRepository.deleteScopedCartFromDb(
          ownerUserId: expectedUserId,
          scopeId: expectedScopeId,
        );
      } catch (e) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state =
            'Cart cleared, but tombstone finalization failed: $e';
      }
    }

    if (!durableOk || !dbCleanupOk) {
      final merged = <String, int>{};
      final existingRec = prefs.getString(reconcileKey);
      if (existingRec != null && existingRec.isNotEmpty) {
        try {
          final decoded = jsonDecode(existingRec) as Map<String, dynamic>;
          if (decoded['revision'] == submittedRevision) {
            for (final e in (decoded['qty_by_variant'] as Map<String, dynamic>? ?? const {}).entries) {
              merged[e.key] = (e.value as num).toInt();
            }
          }
        } catch (_) {}
      }
      for (final e in submittedQtyByVariantId.entries) {
        merged[e.key] = (merged[e.key] ?? 0) + e.value;
      }
      final expectedItemsJson = jsonDecode(_encodeCart(remaining));
      try {
        await prefs.setString(
          reconcileKey,
          jsonEncode({
            'op_id': operationId ?? _uuid.v4(),
            'revision': submittedRevision,
            'base_fingerprint': baseFingerprint,
            'expected_fingerprint': expectedFingerprint,
            'expected_items': expectedItemsJson,
            'qty_by_variant': merged,
          }),
        );
        await prefs.reload();
      } catch (_) {
        await prefs.reload();
      }
      if (!durableOk) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state =
            'Order submitted, but local cart cleanup requires storage reconciliation.';
      }
    } else {
      try {
        await prefs.remove(reconcileKey);
        final prefix = '${AppConfig.target.cartKey}_submitted_';
        if (reconcileKey.startsWith(prefix)) {
          final suffix = reconcileKey.substring(prefix.length);
          await prefs.remove('${AppConfig.target.cartKey}_draft_$suffix');
        }
        await prefs.reload();
      } catch (_) {
        await prefs.reload();
      }
    }
  }

  Future<void> _persistCart(
    List<CartItem> items,
    String? userId,
    String? scopeId,
    String revision,
    bool isFreshAfterSubmit,
  ) {
    return _enqueue(() async {
      try {
        if (userId == null || scopeId == null || scopeId == 'unselected' || scopeId == 'rep_unselected') return;
        final prefs = await SharedPreferences.getInstance();
        final key = _storageKeyFor(userId, scopeId);
        final revKey = _revisionKey(userId, scopeId);
        final reconcileKey = _submittedReconcileKey(userId, scopeId);
        if (items.isEmpty) {
          bool dbOk = true;
          if (LocalDatabase.instance.isInitialized) {
            try {
              await OfflineRepository.markScopedCartDeletedInDb(
                ownerUserId: userId,
                scopeId: scopeId,
                revision: revision,
              );
            } catch (e) {
              dbOk = false;
              ref.read(lastCartRecoveryErrorProvider.notifier).state =
                  'Could not clear cart in SQLite storage: $e';
            }
          }
          bool spRemoved = false;
          try {
            spRemoved = await prefs.remove(key);
            await prefs.setString(revKey, revision);
            await prefs.reload();
            if (prefs.containsKey(key)) spRemoved = false;
          } catch (_) {
            spRemoved = false;
            await prefs.reload();
          }
          if (dbOk && spRemoved && LocalDatabase.instance.isInitialized) {
            try {
              await OfflineRepository.deleteScopedCartFromDb(
                ownerUserId: userId,
                scopeId: scopeId,
              );
            } catch (_) {}
          }
          if (isFreshAfterSubmit && spRemoved) {
            try {
              await prefs.remove(reconcileKey);
              await prefs.reload();
            } catch (_) {
              await prefs.reload();
            }
          }
        } else {
          final encoded = _encodeCart(items);
          final currentFp = '${revision}_${_basketFingerprint(items)}';
          final boundDraftId = (_pendingDraftFp == currentFp) ? _pendingDraftId : null;
          final boundDraftFp = (_pendingDraftFp == currentFp) ? _pendingDraftFp : null;
          bool dbWrote = false;
          if (LocalDatabase.instance.isInitialized) {
            try {
              await OfflineRepository.saveScopedCartToDb(
                ownerUserId: userId,
                scopeId: scopeId,
                revision: revision,
                itemsJson: encoded,
                pendingDraftId: boundDraftId,
                pendingDraftFp: boundDraftFp,
              );
              dbWrote = true;
            } catch (e) {
              ref.read(lastCartRecoveryErrorProvider.notifier).state =
                  'Could not save cart changes to SQLite storage: $e';
            }
          }
          if (boundDraftId == null) {
            try {
              await prefs.remove(_pendingDraftKey(userId, scopeId));
            } catch (_) {}
          }
          bool wroteCart = false;
          try {
            wroteCart = await prefs.setString(key, encoded);
          } catch (_) {
            wroteCart = false;
          }
          if (!wroteCart) {
            await prefs.reload();
            if (!dbWrote) {
              ref.read(lastCartRecoveryErrorProvider.notifier).state =
                  'Could not save cart changes to local storage.';
            }
            return;
          }
          // Verify durable write before updating revision or clearing prior reconciliation marker
          await prefs.reload();
          final checkRaw = prefs.getString(key);
          final verified = checkRaw != null && _sameCartContents(items, _decodeCart(checkRaw));
          if (!verified) {
            if (!dbWrote) {
              ref.read(lastCartRecoveryErrorProvider.notifier).state =
                  'Saved cart failed durable readback verification.';
            }
            return;
          }

          try {
            await prefs.setString(revKey, revision);
            await prefs.reload();
          } catch (_) {
            await prefs.reload();
          }

          if (isFreshAfterSubmit) {
            try {
              await prefs.remove(reconcileKey);
              await prefs.reload();
            } catch (_) {
              await prefs.reload();
            }
          }
        }
      } catch (e) {
        ref.read(lastCartRecoveryErrorProvider.notifier).state = e.toString();
      }
    });
  }

  void _detachDraftIfChanged(String revision) {
    final fp = '${revision}_${_basketFingerprint(state)}';
    if (_pendingDraftId != null && _pendingDraftFp != fp) {
      _pendingDraftId = null;
      _pendingDraftFp = null;
    }
  }

  void addItem(Variant variant) {
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    final rev = _activeRevision;
    final isFresh = _freshBasketAfterSubmit;
    _freshBasketAfterSubmit = false;
    final idx = state.indexWhere((i) => i.variant.id == variant.id);
    if (idx >= 0) {
      final existing = state[idx];
      state = [
        ...state.sublist(0, idx),
        CartItem(
          variant: variant,
          qty: existing.qty + 1,
          lineId: existing.lineId ?? _uuid.v4(),
        ),
        ...state.sublist(idx + 1),
      ];
    } else {
      state = [
        ...state,
        CartItem(variant: variant, qty: 1, lineId: _uuid.v4()),
      ];
    }
    _detachDraftIfChanged(rev);
    _persistCart(List<CartItem>.from(state), userId, scopeId, rev, isFresh);
  }

  void setVariantQty(Variant variant, int qty) {
    if (qty <= 0) {
      removeItem(variant.id);
      return;
    }
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    final rev = _activeRevision;
    final isFresh = _freshBasketAfterSubmit;
    _freshBasketAfterSubmit = false;
    final idx = state.indexWhere((i) => i.variant.id == variant.id);
    if (idx >= 0) {
      final existing = state[idx];
      state = [
        ...state.sublist(0, idx),
        CartItem(
          variant: variant,
          qty: qty,
          lineId: existing.lineId ?? _uuid.v4(),
        ),
        ...state.sublist(idx + 1),
      ];
    } else {
      state = [
        ...state,
        CartItem(variant: variant, qty: qty, lineId: _uuid.v4()),
      ];
    }
    _detachDraftIfChanged(rev);
    _persistCart(List<CartItem>.from(state), userId, scopeId, rev, isFresh);
  }

  void setQty(String variantId, int qty) {
    if (qty <= 0) {
      removeItem(variantId);
      return;
    }
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    final rev = _activeRevision;
    final isFresh = _freshBasketAfterSubmit;
    _freshBasketAfterSubmit = false;
    state = state
        .map((i) => i.variant.id == variantId
            ? CartItem(
                variant: i.variant,
                qty: qty,
                lineId: i.lineId ?? _uuid.v4(),
              )
            : i)
        .toList();
    _detachDraftIfChanged(rev);
    _persistCart(List<CartItem>.from(state), userId, scopeId, rev, isFresh);
  }

  void removeItem(String variantId) {
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    state = state.where((i) => i.variant.id != variantId).toList();
    if (state.isEmpty) {
      _activeRevision = _uuid.v4();
      _freshBasketAfterSubmit = true;
    }
    final rev = _activeRevision;
    final isFresh = _freshBasketAfterSubmit;
    if (state.isNotEmpty) _freshBasketAfterSubmit = false;
    _detachDraftIfChanged(rev);
    _persistCart(List<CartItem>.from(state), userId, scopeId, rev, isFresh);
  }

  /// Atomically replaces the active dealer's cart (used by ReorderPlan merge/replace decisions).
  void replaceCartItems(List<CartItem> items) {
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    state = items
        .map((i) => CartItem(
              variant: i.variant,
              qty: i.qty,
              lineId: i.lineId ?? _uuid.v4(),
            ))
        .toList();
    _activeRevision = _uuid.v4();
    _pendingDraftId = null;
    _pendingDraftFp = null;
    _freshBasketAfterSubmit = true;
    _persistCart(List<CartItem>.from(state), userId, scopeId, _activeRevision, true);
  }

  void clear() {
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    state = [];
    _activeRevision = _uuid.v4();
    _pendingDraftId = null;
    _pendingDraftFp = null;
    _freshBasketAfterSubmit = true;
    _persistCart(const <CartItem>[], userId, scopeId, _activeRevision, true);
  }

  int qtyFor(String variantId) {
    final idx = state.indexWhere((i) => i.variant.id == variantId);
    return idx >= 0 ? state[idx].qty : 0;
  }

  double get totalMrp => state.fold(0, (s, i) => s + i.variant.mrp * i.qty);
  double get totalAfterDiscount => state.fold(0, (s, i) => s + i.variant.discountedMrp * i.qty);
  int get itemCount => state.length;
}

final cartProvider = NotifierProvider<CartNotifier, List<CartItem>>(CartNotifier.new);

/// Surfaces any cart migration/recovery error rather than silently discarding it.
final lastCartRecoveryErrorProvider = StateProvider<String?>((ref) => null);

/// Session-scoped "Later" flag for legacy cart recovery prompt.
final legacyCartDismissedProvider = StateProvider<bool>((ref) {
  ref.watch(authProvider.select((s) => s.user?.id));
  return false;
});

/// Reads any unrecovered legacy user-only basket for preview in multi-dealer recovery UI.
final legacyCartPreviewProvider = FutureProvider.autoDispose<List<CartItem>>((ref) async {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  if (userId == null) return const [];
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString('${AppConfig.target.cartKey}_$userId');
    if (raw == null || raw.isEmpty) return const [];
    final decoded = jsonDecode(raw) as List<dynamic>;
    final items = decoded.map((entry) {
      final m = entry as Map<String, dynamic>;
      return CartItem(
        variant: Variant(
          id: m['id'] as String,
          seriesId: m['series_id'] as String,
          name: m['name'] as String,
          mrp: (m['mrp'] as num).toDouble(),
          stdPkgQty: m['std_pkg_qty'] as int? ?? 1,
          boxPkgQty: m['box_pkg_qty'] as int? ?? 1,
          hsnCode: m['hsn_code'] as String?,
          currentDiscountRate: (m['current_discount_rate'] as num?)?.toDouble() ?? 0,
          createdAt: DateTime.tryParse(m['created_at'] as String? ?? '') ?? DateTime.now(),
        ),
        qty: m['qty'] as int,
      );
    }).toList();
    final rawMarker = prefs.getString('${AppConfig.target.cartKey}_migrated_$userId');
    if (rawMarker != null && rawMarker.isNotEmpty) {
      try {
        final marker = jsonDecode(rawMarker) as Map<String, dynamic>;
        final parts = items.map((i) => '${i.variant.id}:${i.qty}').toList()..sort();
        if (marker['fingerprint'] == parts.join('|')) return const [];
      } catch (_) {}
    }
    return items;
  } catch (_) {
    return const [];
  }
});

// Currently selected customer for order in progress
final activeCustomerProvider = StateProvider<Customer?>((ref) => null);
