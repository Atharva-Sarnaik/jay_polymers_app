import 'dart:async';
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

  void switchTo(String? nextUid) {
    state = nextUid == null
        ? const AuthState()
        : AuthState(
            user: sb.User(
              id: nextUid,
              appMetadata: const {'app_role': 'employee'},
              userMetadata: const {},
              aud: 'authenticated',
              createdAt: '',
            ),
            role: AppRole.employee,
          );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_p4_guards_');
    dbFile = File('${tempDir.path}/test_offline.sqlite');
    LocalDatabase.instance.db = AppDatabase(NativeDatabase(dbFile));
  });

  tearDown(() async {
    try {
      await LocalDatabase.instance.closeAndReset();
    } catch (_) {}
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  final pipe = Variant(
    id: 'pipe',
    seriesId: 's',
    name: 'Pipe',
    mrp: 100,
    createdAt: DateTime(2026),
  );
  const dealer = Customer(id: 'dealer-A', name: 'Dealer A');
  for (final fault in ['503', 'socket', 'timeout', 'contradictory_absence']) {
    test(
      'lost reply then $fault then exact lookup must never submit',
      () async {
        int reads = 0;
        OrderReceiptLookupResult lookupBuilder(String id) {
          if (++reads == 1) {
            if (fault == '503') throw Exception('HTTP 503 unavailable');
            if (fault == 'socket')
              throw const SocketException('Connection reset');
            if (fault == 'timeout') throw TimeoutException('timeout');
            return OrderReceiptLookupResult.fromRpc(
              validPositiveReceipt(localDraftId: id)..['found'] = false,
            );
          }
          return OrderReceiptLookupResult.fromRpc(
            validPositiveReceipt(localDraftId: id),
          );
        }

        final draftId = 'draft-bg-1';
        await OfflineRepository.persistOrderIdempotent(
          localId: draftId,
          customerId: dealer.id,
          customerName: dealer.name,
          items: [CartItem(variant: pipe, qty: 2)],
          ownerUserId: 'user-A',
          expectedPayablePaise: 20000,
        );
        final gen = await OfflineRepository.claimOrderForSyncWithGeneration(
          localId: draftId,
          ownerUserId: 'user-A',
          leaseOwner: 'old',
          leaseDuration: const Duration(seconds: -1),
        );
        await OfflineRepository.markOrderAwaitingConfirmation(
          draftId,
          StateError('lost reply'),
          expectedLeaseOwner: 'old',
          expectedClaimGeneration: gen,
        );

        var sends = 0;
        final container = ProviderContainer(
          overrides: [
            authProvider.overrideWith(() => _TestAuth('user-A')),
            isOnlineProvider.overrideWith((ref) => true),
            syncLookupReceiptFnProvider.overrideWithValue(({
              required customerId,
              required localDraftId,
            }) async {
              return lookupBuilder(localDraftId);
            }),
            syncSubmitFnProvider.overrideWithValue(({
              required customerId,
              required items,
              required localDraftId,
              notes,
              clientCreatedAt,
              expectedPayablePaise,
            }) async {
              sends++;
              return OrderSubmissionResult.fromRpc(
                validPositiveReceipt(localDraftId: localDraftId),
              );
            }),
          ],
        );
        addTearDown(container.dispose);

        final svc = SyncService(container.read(syncTestRefProvider));
        for (int i = 0; i < 2; i++) {
          await svc.syncPendingOrders(ignoreRetryDelay: true);
          final b = await OfflineRepository.getOrderBundle(draftId);
          expect(
            b!.order.syncState,
            i == 0
                ? OfflineSyncStates.awaitingConfirmation
                : OfflineSyncStates.confirmed,
          );
        }
        expect(sends, 0);
        expect(reads, 2);
      },
    );
  }
}

final syncTestRefProvider = Provider<Ref>((ref) => ref);

Map<String, dynamic> validPositiveReceipt({
  required String localDraftId,
  String? localDraftIdOverride,
  String customerId = 'dealer-A',
  String actorId = 'user-A',
  int payablePaise = 20000,
  List<Object?>? items,
  int? lineCount,
}) {
  final rowItems =
      items ??
      [
        {'variant_id': 'pipe', 'qty': 2},
      ];
  return {
    'found': true,
    'order_id': 'remote-order-1',
    'local_draft_id': localDraftIdOverride ?? localDraftId,
    'customer_id': customerId,
    'submitted_by_user_id': actorId,
    'line_count': lineCount ?? rowItems.length,
    'payable_paise': payablePaise,
    'items': rowItems,
  };
}
