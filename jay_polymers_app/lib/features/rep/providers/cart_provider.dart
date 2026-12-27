// ─────────────────────────────────────────────────────────────
// cart_provider.dart — Riverpod cart state with local persistence
// ─────────────────────────────────────────────────────────────
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../../../core/auth/auth_provider.dart';
import '../../../core/config/app_config.dart';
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

class CartNotifier extends Notifier<List<CartItem>> {
  static const _uuid = Uuid();
  String? _activeUserId;
  String? _activeScopeId;
  String _activeRevision = 'legacy';
  bool _freshBasketAfterSubmit = false;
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
    final selectedDealerId = isCustomer ? ref.watch(currentCustomerProvider).valueOrNull?.id : null;
    final scopeId = isCustomer ? (selectedDealerId ?? 'unselected') : null;
    final canAutoMigrate = isCustomer &&
        selectedDealerId != null &&
        memberships != null &&
        memberships.length == 1;

    _activeUserId = userId;
    _activeScopeId = scopeId;
    _activeRevision = 'legacy';
    _freshBasketAfterSubmit = false;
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
        currentDiscountRate: (m['current_discount_rate'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.tryParse(m['created_at'] as String? ?? '') ?? DateTime.now(),
      );
      return CartItem(
        variant: variant,
        qty: m['qty'] as int,
        lineId: m['line_id'] as String?,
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
              final recRev = parsedRec['revision'] as String?;
              final baseFp = parsedRec['base_fingerprint'] as String?;
              final expectedFp = parsedRec['expected_fingerprint'] as String?;
              final currentFp = _basketFingerprint(restored);

              if (baseFp != null && expectedFp != null) {
                if (currentFp == baseFp && recRev == currentRev) {
                  // Pre-checkout basket is still on disk: apply expected_items idempotently
                  final rawExpected = parsedRec['expected_items'];
                  if (rawExpected is List) {
                    restored = _decodeCart(jsonEncode(rawExpected));
                  } else {
                    restored = const <CartItem>[];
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
                    try {
                      await prefs.remove(reconcileKey);
                      await prefs.reload();
                    } catch (_) {
                      await prefs.reload();
                    }
                  }
                } else if (currentFp == expectedFp || recRev != currentRev) {
                  // Already applied (e.g. previous marker removal failed) or superseded by a fresh edit:
                  // do NOT subtract again; best-effort remove stale marker.
                  try {
                    await prefs.remove(reconcileKey);
                    await prefs.reload();
                  } catch (_) {
                    await prefs.reload();
                  }
                } else {
                  // Basket was replaced by a newer user edit even if revision write failed:
                  // do NOT subtract from the fresh basket; best-effort remove stale marker.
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
          } catch (_) {}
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

    if (!durableOk) {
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
      ref.read(lastCartRecoveryErrorProvider.notifier).state =
          'Order submitted, but local cart cleanup requires storage reconciliation.';
    } else {
      try {
        await prefs.remove(reconcileKey);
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
        if (userId == null || scopeId == 'unselected') return;
        final prefs = await SharedPreferences.getInstance();
        final key = _storageKeyFor(userId, scopeId);
        final revKey = _revisionKey(userId, scopeId);
        final reconcileKey = _submittedReconcileKey(userId, scopeId);
        if (items.isEmpty) {
          try {
            await prefs.remove(key);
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
        } else {
          bool wroteCart = false;
          try {
            wroteCart = await prefs.setString(key, _encodeCart(items));
          } catch (_) {
            wroteCart = false;
          }
          if (!wroteCart) {
            await prefs.reload();
            ref.read(lastCartRecoveryErrorProvider.notifier).state =
                'Could not save cart changes to local storage.';
            return;
          }
          // Verify durable write before updating revision or clearing prior reconciliation marker
          await prefs.reload();
          final checkRaw = prefs.getString(key);
          final verified = checkRaw != null && _sameCartContents(items, _decodeCart(checkRaw));
          if (!verified) {
            ref.read(lastCartRecoveryErrorProvider.notifier).state =
                'Saved cart failed durable readback verification.';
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
    _persistCart(List<CartItem>.from(state), userId, scopeId, rev, isFresh);
  }

  void clear() {
    final userId = _activeUserId;
    final scopeId = _activeScopeId;
    state = [];
    _activeRevision = _uuid.v4();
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
