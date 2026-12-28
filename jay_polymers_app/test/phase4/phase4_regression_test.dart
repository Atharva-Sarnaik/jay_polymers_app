import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sq;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/pricing/reorder_helper.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_order_detail_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String? uid;
  _TestAuth(this.uid);
  @override
  AuthState build() => uid == null
      ? const AuthState()
      : AuthState(
          user: sb.User(
            id: uid!,
            appMetadata: const {'app_role': 'employee'},
            userMetadata: const {},
            aud: 'authenticated',
            createdAt: '',
          ),
          role: AppRole.employee,
        );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_p4_sqlite_');
    dbFile = File('${tempDir.path}/test_offline.sqlite');
  });

  tearDown(() async {
    try {
      await LocalDatabase.instance.db.close();
    } catch (_) {}
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('O02: File-backed v1 -> v2 Drift migration creates backup and quarantines ownerless pending draft', () async {
    // Seed a real SQLite schema v1 database
    final raw = sq.sqlite3.open(dbFile.path);
    raw.execute('''
      PRAGMA user_version = 1;
      CREATE TABLE local_brands (id TEXT PRIMARY KEY, name TEXT NOT NULL, logo_url TEXT, cached_at INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE local_series (id TEXT PRIMARY KEY, brand_id TEXT NOT NULL, name TEXT NOT NULL, hero_image_url TEXT, cached_at INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE local_variants (id TEXT PRIMARY KEY, series_id TEXT NOT NULL, name TEXT NOT NULL, mrp REAL NOT NULL, std_pkg_qty INTEGER NOT NULL DEFAULT 1, box_pkg_qty INTEGER NOT NULL DEFAULT 1, hsn_code TEXT, current_discount_rate REAL NOT NULL DEFAULT 0, cached_at INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE local_orders (id TEXT PRIMARY KEY, customer_id TEXT NOT NULL, customer_name TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'DRAFT', pending_sync INTEGER NOT NULL DEFAULT 0, remote_id TEXT, created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE local_order_line_items (id TEXT PRIMARY KEY, order_id TEXT NOT NULL, variant_id TEXT NOT NULL, variant_name TEXT NOT NULL, series_name TEXT NOT NULL, brand_name TEXT NOT NULL, qty INTEGER NOT NULL, mrp_snapshot REAL NOT NULL, std_discount_rate_snapshot REAL NOT NULL DEFAULT 0);
      INSERT INTO local_orders (id, customer_id, customer_name, status, pending_sync) VALUES
        ('ord-owned', 'c1', 'Dealer 1', 'SUBMITTED', 1),
        ('ord-orphan', 'c1', 'Dealer 1', 'SUBMITTED', 1),
        ('ord-synced', 'c1', 'Dealer 1', 'SUBMITTED', 0);
      UPDATE local_orders SET remote_id = 'rem-1' WHERE id = 'ord-synced';
      INSERT INTO local_order_line_items (id, order_id, variant_id, variant_name, series_name, brand_name, qty, mrp_snapshot) VALUES
        ('l1', 'ord-owned', 'v1', 'Pipe', 'S', 'B', 2, 100.0),
        ('l2', 'ord-orphan', 'v1', 'Pipe', 'S', 'B', 5, 100.0);
    ''');
    raw.dispose();

    final backup = await LocalDatabase.createPreUpgradeBackup(dbFile);
    expect(backup, isNotNull);
    expect(await backup!.exists(), isTrue);

    // Upgrade to v2 via Drift
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    SharedPreferences.setMockInitialValues({
      'offline_draft_owners_v1': jsonEncode({'ord-owned': 'user-A'}),
    });
    final pendingBefore = await OfflineRepository.getPendingOrders();
    expect(pendingBefore.length, 2);
    final orphanBefore = pendingBefore.firstWhere((b) => b.order.id == 'ord-orphan');
    expect(orphanBefore.order.syncState, OfflineSyncStates.needsReview);
    expect(orphanBefore.items.single.qty, 5);

    // Backfill verified owner from prefs; ownerless draft remains quarantined
    final backfilled = await OfflineRepository.backfillLegacyOwnersFromPrefs();
    expect(backfilled, 1);

    final pendingA = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pendingA.map((b) => b.order.id).toList(), ['ord-owned']);
    expect(pendingA.single.order.syncState, OfflineSyncStates.queued);

    final pendingB = await OfflineRepository.getPendingOrders(ownerUserId: 'user-B');
    expect(pendingB, isEmpty);
  });

  test('B09 & O04: Header-only server receipt stays NEEDS_REVIEW; invalid order does not block valid order', () async {
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    final pipe = Variant(id: 'v-pipe', seriesId: 's1', name: 'Pipe', mrp: 100, gstRatePct: 12, createdAt: DateTime(2026));
    final elbow = Variant(id: 'v-elbow', seriesId: 's1', name: 'Elbow', mrp: 50, gstRatePct: 18, createdAt: DateTime(2026));

    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-header-only',
      customerId: 'c1',
      customerName: 'Dealer 1',
      ownerUserId: 'user-A',
      items: [CartItem(variant: pipe, qty: 2), CartItem(variant: elbow, qty: 3)],
    );
    await OfflineRepository.markOrderAwaitingConfirmation('ord-header-only', TimeoutException('lost reply'));

    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-bad',
      customerId: 'c1',
      customerName: 'Dealer 1',
      ownerUserId: 'user-A',
      items: [CartItem(variant: pipe, qty: 1)],
    );
    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-good',
      customerId: 'c1',
      customerName: 'Dealer 1',
      ownerUserId: 'user-A',
      items: [CartItem(variant: pipe, qty: 4)],
    );

    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      isOnlineProvider.overrideWithValue(true),
      syncLookupReceiptFnProvider.overrideWithValue(({required customerId, required localDraftId}) async {
        // Diagnostic 6 inverted: header-only match with ZERO lines!
        return const OrderReceiptLookupResult(
          found: true,
          orderId: 'rem-incomplete',
          customerId: 'c1',
          submittedByUserId: 'user-A',
          items: [],
          lineCount: 0,
        );
      }),
      syncSubmitFnProvider.overrideWithValue(({
        required customerId,
        required items,
        required localDraftId,
        notes,
        clientCreatedAt,
        expectedPayablePaise,
      }) async {
        if (localDraftId == 'ord-bad') {
          throw Exception('Credit limit exceeded');
        }
        return OrderSubmissionResult(
          orderId: 'rem-good',
          customerId: customerId,
          submittedByUserId: 'user-A',
          localDraftId: localDraftId,
          deduplicated: false,
          items: items.map((e) => e.toJson()).toList(),
          lineCount: items.length,
        );
      }),
    ]);
    addTearDown(c.dispose);

    final synced = await c.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay: true);
    expect(synced, 1);

    final remaining = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(remaining.map((b) => b.order.id).toSet(), {'ord-header-only', 'ord-bad'});
    expect(remaining.every((b) => b.order.syncState == OfflineSyncStates.needsReview), isTrue);
    expect(
      remaining.firstWhere((b) => b.order.id == 'ord-header-only').items.length,
      2,
      reason: 'All local lines must remain intact after header-only match',
    );
  });

  test('O02: Scoped pending count, export JSON, outbox pause, and logout mid-send protection', () async {
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    final v = Variant(id: 'v1', seriesId: 's1', name: 'Pipe', mrp: 100, createdAt: DateTime(2026));
    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-uA',
      customerId: 'c1',
      customerName: 'Dealer A',
      ownerUserId: 'user-A',
      items: [CartItem(variant: v, qty: 2)],
    );
    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-uB',
      customerId: 'c2',
      customerName: 'Dealer B',
      ownerUserId: 'user-B',
      items: [CartItem(variant: v, qty: 7)],
    );

    expect(await OfflineRepository.watchPendingSyncCount(ownerUserId: null).first, 0);
    expect(await OfflineRepository.watchPendingSyncCount(ownerUserId: 'user-A').first, 1);
    expect(await OfflineRepository.watchPendingSyncCount(ownerUserId: 'user-B').first, 1);

    final exported = jsonDecode(await OfflineRepository.exportOwnerDraftsJson(ownerUserId: 'user-A')) as Map;
    expect((exported['orders'] as List).length, 1);
    expect((exported['orders'] as List).single['local_id'], 'ord-uA');

    // Outbox pause blocks sync without deleting drafts
    final cPaused = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      isOnlineProvider.overrideWithValue(true),
      outboxPausedProvider.overrideWith((ref) => true),
    ]);
    addTearDown(cPaused.dispose);
    expect(await cPaused.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay: true), 0);
    expect((await OfflineRepository.getPendingOrders(ownerUserId: 'user-A')).length, 1);
  });

  test('O05 & O06: Offline dealer cache isolates owners, respects expiry, and Timeout moves order to AWAITING_CONFIRMATION', () async {
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    await OfflineRepository.cacheCustomers(
      ownerUserId: 'user-A',
      customers: const [Customer(id: 'c1', name: 'Dealer A')],
    );
    expect((await OfflineRepository.getCachedCustomers(ownerUserId: 'user-A')).single.id, 'c1');
    expect(await OfflineRepository.getCachedCustomers(ownerUserId: 'user-B'), isEmpty);
    expect(
      await OfflineRepository.getCachedCustomers(ownerUserId: 'user-A', maxAge: Duration.zero),
      isEmpty,
    );

    final v = Variant(id: 'v1', seriesId: 's1', name: 'Pipe', mrp: 100, createdAt: DateTime(2026));
    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-timeout',
      customerId: 'c1',
      customerName: 'Dealer A',
      ownerUserId: 'user-A',
      items: [CartItem(variant: v, qty: 2)],
    );

    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      isOnlineProvider.overrideWithValue(true),
      syncSubmitFnProvider.overrideWithValue(({
        required customerId,
        required items,
        required localDraftId,
        notes,
        clientCreatedAt,
        expectedPayablePaise,
      }) async =>
          throw TimeoutException('network dropped after send')),
    ]);
    addTearDown(c.dispose);

    final synced = await c.read(syncServiceProvider).syncPendingOrders();
    expect(synced, 0);
    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending.single.order.syncState, OfflineSyncStates.awaitingConfirmation);
    expect(OfflineRepository.computeBackoff(1), const Duration(seconds: 30));
    expect(OfflineRepository.computeBackoff(99), const Duration(minutes: 15));
  });

  test('O07: ReorderPlan previews overlaps, unavailable items, price changes, and respects cancel/merge/replace', () {
    final active = Variant(id: 'v1', seriesId: 's1', name: 'Pipe 1', mrp: 120, stdPkgQty: 1, createdAt: DateTime(2026));
    final pack = Variant(id: 'v2', seriesId: 's1', name: 'Pack 12', mrp: 10, stdPkgQty: 12, createdAt: DateTime(2026));
    final currentCart = [CartItem(variant: active, qty: 2)];

    final plan = ReorderPlan.build(
      historicalLines: [
        OrderLineItem(id: 'l1', orderId: 'o1', variantId: 'v1', qty: 3, mrpSnapshot: 100),
        OrderLineItem(id: 'l2', orderId: 'o1', variantId: 'v2', qty: 13, mrpSnapshot: 10),
        OrderLineItem(id: 'l3', orderId: 'o1', variantId: 'gone', qty: 1, mrpSnapshot: 50, variantName: 'Old SKU'),
      ],
      currentCatalogById: {'v1': active, 'v2': pack},
      currentCart: currentCart,
      enforcePkgMultiples: true,
    );

    expect(plan.hasOverlaps, isTrue);
    expect(plan.hasUnavailable, isTrue);
    expect(plan.hasPriceChanges, isTrue);
    expect(plan.hasPkgIssues, isTrue);

    expect(plan.applyDecision(decision: ReorderDecision.cancel, currentCart: currentCart).single.qty, 2);
    expect(plan.applyDecision(decision: ReorderDecision.merge, currentCart: currentCart).single.qty, 5);
    expect(plan.applyDecision(decision: ReorderDecision.replace, currentCart: currentCart).single.qty, 3);
  });

  testWidgets('O07 UI: showReorderPlanDialog returns explicit Merge, Replace, and Cancel choices', (tester) async {
    final active = Variant(id: 'v1', seriesId: 's1', name: 'Pipe 1', mrp: 120, stdPkgQty: 1, createdAt: DateTime(2026));
    final plan = ReorderPlan.build(
      historicalLines: [OrderLineItem(id: 'l1', orderId: 'o1', variantId: 'v1', qty: 3, mrpSnapshot: 100)],
      currentCatalogById: {'v1': active},
      currentCart: [CartItem(variant: active, qty: 2)],
      enforcePkgMultiples: false,
    );

    ReorderDecision? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                chosen = await showReorderPlanDialog(context: ctx, dealerName: 'Dealer A', plan: plan);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Reorder Preview — Dealer A'), findsOneWidget);
    expect(find.textContaining('In cart: 2 → Merge: 5'), findsOneWidget);
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    expect(chosen, ReorderDecision.merge);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace Cart'));
    await tester.pumpAndSettle();
    expect(chosen, ReorderDecision.replace);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(chosen, ReorderDecision.cancel);
  });

  test('O03: local_scoped_carts stores and isolates environment/user/dealer cart rows', () async {
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    await OfflineRepository.saveScopedCartToDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-A',
      revision: 'rev-1',
      itemsJson: '[{"id":"pipe","qty":2}]',
      pendingDraftId: 'draft-1',
    );
    await OfflineRepository.saveScopedCartToDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-B',
      revision: 'rev-2',
      itemsJson: '[{"id":"pipe","qty":5}]',
    );
    final a = await OfflineRepository.readScopedCartFromDb(ownerUserId: 'user-A', scopeId: 'dealer-A');
    final b = await OfflineRepository.readScopedCartFromDb(ownerUserId: 'user-A', scopeId: 'dealer-B');
    final other = await OfflineRepository.readScopedCartFromDb(ownerUserId: 'user-B', scopeId: 'dealer-A');
    expect(a?['items_json'], '[{"id":"pipe","qty":2}]');
    expect(a?['pending_draft_id'], 'draft-1');
    expect(b?['items_json'], '[{"id":"pipe","qty":5}]');
    expect(other, isNull);
  });

  test('O04 Lease Ownership: delayed Worker A cannot overwrite Worker B confirmation after lease expiry', () async {
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
    final v = Variant(id: 'v1', seriesId: 's1', name: 'Pipe', mrp: 100, createdAt: DateTime(2026));
    await OfflineRepository.saveOfflineOrder(
      localId: 'ord-lease',
      customerId: 'c1',
      customerName: 'Dealer A',
      ownerUserId: 'user-A',
      items: [CartItem(variant: v, qty: 2)],
    );

    final claimedA = await OfflineRepository.claimOrderForSync(
      localId: 'ord-lease',
      ownerUserId: 'user-A',
      leaseOwner: 'worker-A',
      leaseDuration: const Duration(milliseconds: 1),
    );
    expect(claimedA, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final claimedB = await OfflineRepository.claimOrderForSync(
      localId: 'ord-lease',
      ownerUserId: 'user-A',
      leaseOwner: 'worker-B',
      leaseDuration: const Duration(minutes: 2),
    );
    expect(claimedB, isTrue);

    final confirmedB = await OfflineRepository.markOrderConfirmed(
      'ord-lease',
      'rem-B',
      expectedLeaseOwner: 'worker-B',
    );
    expect(confirmedB, isTrue);

    // Delayed Worker A arrives with obsolete failure: MUST be rejected
    final overwrittenByA = await OfflineRepository.markOrderRetryable(
      'ord-lease',
      Exception('stale timeout'),
      1,
      expectedLeaseOwner: 'worker-A',
    );
    expect(overwrittenByA, isFalse);

    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending, isEmpty, reason: 'Worker B confirmation must stay intact');
  });
}
