import 'package:jay_polymers_app/core/db/checkout_review.dart';
import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/features/customer/providers/customer_provider.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_cart_screen.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String uid;
  final AppRole appRole;
  _TestAuth(this.uid, this.appRole);

  @override
  AuthState build() => AuthState(
        user: sb.User(
          id: uid,
          appMetadata: {'app_role': appRole.name},
          userMetadata: const {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: appRole,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;

  const customer = Customer(
    id: 'dealer-A',
    name: 'Dealer A',
    isUnlimitedCredit: true,
    isActive: true,
  );
  const settings = AppSettings(
    id: 's1',
    companyName: 'Jay Polymers',
    customerSelfOrderEnabled: true,
    enforceCreditLimit: false,
    enforcePkgMultiples: false,
  );
  final pipe = Variant(
    id: 'pipe',
    seriesId: 'series-1',
    name: 'Pipe',
    mrp: 100,
    gstRatePct: 18,
    tallyUnit: 'Nos',
    createdAt: DateTime(2026),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_review_n01_');
    dbFile = File('${tempDir.path}/review_n01.sqlite');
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

  testWidgets('Control: offline customer submission persists complete order in SQLite queue', (tester) async {
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A', AppRole.customer)),
        currentCustomerProvider.overrideWith((ref) async => customer),
        activeDealerMembershipsProvider.overrideWith((ref) async => [customer]),
        appSettingsProvider.overrideWith((ref) async => settings),
        isOnlineProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: CustomerCartScreen()),
      ),
    );
    await tester.pumpAndSettle();

    container.read(cartProvider.notifier).setVariantQty(pipe, 2);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Submit Order'));
    await tester.pumpAndSettle();

    final pending = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(pending, hasLength(1));
    expect(pending.single.items.single.variantId, 'pipe');
    expect(pending.single.items.single.qty, 2);
  });

  testWidgets('N01: online customer order has complete recoverable order in SQLite queue while awaiting network reply', (tester) async {
    final networkStarted = Completer<void>();
    final networkReply = Completer<OrderSubmissionResult>();
    String? sentDraftId;

    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _TestAuth('user-A', AppRole.customer)),
        currentCustomerProvider.overrideWith((ref) async => customer),
        activeDealerMembershipsProvider.overrideWith((ref) async => [customer]),
        appSettingsProvider.overrideWith((ref) async => settings),
        isOnlineProvider.overrideWithValue(true),
        checkoutReviewProvider.overrideWithValue(null), // This fixture supplies its own offline/test transport.
        customerOnlineSubmitProvider.overrideWithValue(({
          required customerId,
          required localDraftId,
          required items,
        }) async {
          sentDraftId = localDraftId;
          if (!networkStarted.isCompleted) networkStarted.complete();
          return networkReply.future;
        }),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: CustomerCartScreen()),
      ),
    );
    await tester.pumpAndSettle();

    container.read(cartProvider.notifier).setVariantQty(pipe, 2);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Submit Order'));
    await tester.pump();
    await tester.runAsync(() => networkStarted.future.timeout(const Duration(seconds: 5)));

    final pendingWhileInFlight = await OfflineRepository.getPendingOrders(ownerUserId: 'user-A');
    expect(
      pendingWhileInFlight,
      hasLength(1),
      reason: 'N01: online order must be durably persisted in local SQLite queue BEFORE network reply returns',
    );
    expect(pendingWhileInFlight.single.order.id, sentDraftId);
    expect(pendingWhileInFlight.single.items, hasLength(1));
    expect(pendingWhileInFlight.single.items.single.variantId, 'pipe');
    expect(pendingWhileInFlight.single.items.single.qty, 2);

    networkReply.complete(OrderSubmissionResult.fromRpc({
      'order_id': 'remote-n01',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'user-A',
      'local_draft_id': sentDraftId,
      'deduplicated': false,
      'items': [
        {'variant_id': 'pipe', 'qty': 2},
      ],
      'line_count': 1,
      'payable_paise': 23600,
    }));
    await tester.pumpAndSettle();
  });
}
