import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String uid;
  _TestAuth(this.uid);
  @override
  AuthState build() => AuthState(
        user: sb.User(
          id: uid,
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
  final pipe = Variant(
    id: 'pipe',
    seriesId: 's',
    name: 'Pipe',
    mrp: 100,
    gstRatePct: 18,
    createdAt: DateTime(2026),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_review_n02_');
    dbFile = File('${tempDir.path}/review_n02.sqlite');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
  });

  tearDown(() async {
    try {
      await LocalDatabase.instance.db.close();
    } catch (_) {}
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<int> runSyncWithResponse(Map<String, dynamic> rpcResponse) async {
    await OfflineRepository.saveOfflineOrder(
      localId: 'draft-1',
      customerId: 'dealer-A',
      customerName: 'Dealer A',
      ownerUserId: 'user-A',
      expectedPayablePaise: 20000,
      items: [CartItem(variant: pipe, qty: 2)],
    );
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A')),
        isOnlineProvider.overrideWithValue(true),
        syncSubmitFnProvider.overrideWithValue(({
          required customerId,
          required items,
          required localDraftId,
          notes,
          clientCreatedAt,
          expectedPayablePaise,
        }) async {
          return OrderSubmissionResult.fromRpc(rpcResponse);
        }),
      ],
    );
    addTearDown(container.dispose);
    return container.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay: true);
  }

  test('Control: exact receipt with matching payable_paise and valid items is confirmed', () async {
    final count = await runSyncWithResponse({
      'order_id': 'remote-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'payable_paise': 20000,
      'items': [
        {'variant_id': 'pipe', 'qty': 2},
      ],
      'line_count': 1,
    });
    expect(count, 1);
    expect(await OfflineRepository.getPendingOrders(ownerUserId: 'user-A'), isEmpty);
  });

  test('N02: receipt missing payable_paise when expectedPayablePaise exists is rejected', () async {
    final count = await runSyncWithResponse({
      'order_id': 'remote-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'items': [
        {'variant_id': 'pipe', 'qty': 2},
      ],
      'line_count': 1,
    });
    expect(count, 0, reason: 'N02: missing payable_paise must NOT confirm when expected amount exists');
    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending, hasLength(1));
    expect(pending.single.order.syncState, OfflineSyncStates.needsReview);
  });

  test('N03: receipt with fractional payable_paise (20000.5) is rejected', () async {
    final count = await runSyncWithResponse({
      'order_id': 'remote-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'payable_paise': 20000.5,
      'items': [
        {'variant_id': 'pipe', 'qty': 2},
      ],
      'line_count': 1,
    });
    expect(count, 0, reason: 'N03: fractional payable_paise must NOT confirm order');
    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending, hasLength(1));
    expect(pending.single.order.syncState, OfflineSyncStates.needsReview);
  });

  test('N04: receipt with malformed extra null item is rejected instead of silently dropped', () async {
    final count = await runSyncWithResponse({
      'order_id': 'remote-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': 'draft-1',
      'deduplicated': false,
      'payable_paise': 20000,
      'items': [
        {'variant_id': 'pipe', 'qty': 2},
        null,
      ],
      'line_count': 1,
    });
    expect(count, 0, reason: 'N04: malformed extra element in raw items array must reject the receipt');
    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending, hasLength(1));
    expect(pending.single.order.syncState, OfflineSyncStates.needsReview);
  });
}
