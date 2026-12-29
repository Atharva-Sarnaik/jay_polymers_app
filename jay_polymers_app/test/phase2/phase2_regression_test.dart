import 'package:jay_polymers_app/core/db/checkout_review.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/approval_provider.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/auth/require_approval_wrapper.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/core/tally/tally_capability.dart';
import 'package:jay_polymers_app/features/admin/screens/customer_manager_screen.dart';
import 'package:jay_polymers_app/features/auth/access_error_screen.dart';
import 'package:jay_polymers_app/features/auth/signup_screen.dart';
import 'package:jay_polymers_app/features/customer/customer_shell.dart';
import 'package:jay_polymers_app/features/customer/providers/customer_provider.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_cart_screen.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _ActiveCustomerAuth extends AuthNotifier {
  @override
  AuthState build() => const AuthState(
        user: sb.User(
          id: 'cust-user-1',
          appMetadata: {'app_role': 'customer'},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.customer,
      );
}

class _FailWriteStore extends InMemorySharedPreferencesStore {
  _FailWriteStore(super.seed) : super.withData();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async => false;
}

class _ThrowWriteStore extends InMemorySharedPreferencesStore {
  _ThrowWriteStore(super.seed) : super.withData();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    throw StateError('Simulated disk write failure');
  }
}

class _FailRemovalStore extends InMemorySharedPreferencesStore {
  final String failingKey;
  bool failOnce = true;

  _FailRemovalStore(this.failingKey, Map<String, Object> initial) : super.withData(initial);

  @override
  Future<bool> remove(String key) async {
    if (key == failingKey && failOnce) {
      failOnce = false;
      return false;
    }
    return super.remove(key);
  }
}

void main() {
  test('A10 & A11: AppSettings preserves decimal precision and settingsVersion', () {
    final s = AppSettings.fromJson({
      'id': 'set-1',
      'max_accountant_discount_pct': 12.50,
      'default_gst_rate_pct': 18.00,
      'settings_version': 4,
    });
    expect(s.maxAccountantDiscountPct, 12.50);
    expect(s.defaultGstRatePct, 18.00);
    expect(s.settingsVersion, 4);
  });

  testWidgets('A06: RequireApprovalWrapper distinguishes PENDING and DISABLED', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          approvalLifecycleProvider.overrideWith((ref) async => AccountLifecycleState.disabled),
        ],
        child: const MaterialApp(
          home: RequireApprovalWrapper(child: Text('Protected Workspace')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Access Disabled'), findsOneWidget);
    expect(find.text('Pending Approval'), findsNothing);
    expect(find.text('Protected Workspace'), findsNothing);

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('pending-scope'),
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          approvalLifecycleProvider.overrideWith((ref) async => AccountLifecycleState.pending),
        ],
        child: const MaterialApp(
          home: RequireApprovalWrapper(child: Text('Protected Workspace')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pending Approval'), findsOneWidget);
    expect(find.text('Access Disabled'), findsNothing);
  });

  testWidgets('A13: SignUpScreen rejects whitespace-only name and validates long domain email', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: SignUpScreen()),
      ),
    );

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '   ');
    await tester.enterText(fields.at(1), 'buyer@polymers.technology');
    await tester.enterText(fields.at(3), 'password123');

    final submitBtn = find.text('Create Account').last;
    await tester.ensureVisible(submitBtn);
    await tester.tap(submitBtn);
    await tester.pump();
    expect(find.text('Please enter your business or dealer name'), findsOneWidget);
    expect(find.textContaining('Invitation Token'), findsOneWidget);
  });

  testWidgets('A06: AccessErrorScreen renders Pending, Disabled, and Unknown states distinctly', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          approvalLifecycleProvider.overrideWith((ref) async => AccountLifecycleState.pending),
        ],
        child: const MaterialApp(home: AccessErrorScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Account Pending Approval'), findsOneWidget);

    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('disabled-access'),
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          approvalLifecycleProvider.overrideWith((ref) async => AccountLifecycleState.disabled),
        ],
        child: const MaterialApp(home: AccessErrorScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Account Access Disabled'), findsOneWidget);
  });

  testWidgets('A10: CustomerDialog preserves 500.50 credit limit when editing address', (tester) async {
    final existing = Customer(
      id: 'cust-1',
      name: 'Precision Polymers',
      address: 'Old Address',
      creditLimit: 500.50,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          selfRegisteredCustomersProvider.overrideWith((ref) async => [existing]),
          repOnboardedCustomersProvider.overrideWith((ref) async => []),
          pendingCustomersProvider.overrideWith((ref) async => []),
          disabledCustomersProvider.overrideWith((ref) async => []),
          dealerInvitationsProvider.overrideWith((ref) async => []),
          dealerMembershipsProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: CustomerManagerScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    expect(find.text('500.50'), findsOneWidget);
    final addrField = find.widgetWithText(TextField, 'Address');
    await tester.enterText(addrField, 'New Industrial Estate');
    await tester.pump();
    expect(find.text('500.50'), findsOneWidget);
  });

  test('T06: TallyCapabilityPolicy blocks while loading and allows once validated config arrives', () {
    final loadingCap = TallyCapabilityPolicy.evaluate(
      tallyAsync: const AsyncLoading<TallyConfig?>(),
    );
    expect(loadingCap.canRunTallyMasterSync, isFalse);

    final readyCap = TallyCapabilityPolicy.evaluate(
      tallyAsync: AsyncData(
        TallyConfig(
          id: 'cfg-1',
          host: 'http://localhost:9000',
          companyName: 'Jay Polymers',
          isEnabled: true,
          issuerMode: 'TALLY',
          configVersion: 3,
        ),
      ),
    );
    expect(readyCap.canRunTallyMasterSync, isTrue);
    expect(readyCap.configVersion, 3);
  });

  test('A10: Customer distinguishes explicit zero credit from unlimited credit', () {
    final zeroCredit = Customer.fromJson({
      'id': 'c-zero',
      'name': 'Zero Credit Co',
      'credit_limit': 0,
      'is_unlimited_credit': false,
    });
    final unlimited = Customer.fromJson({
      'id': 'c-unlim',
      'name': 'Unlimited Co',
      'credit_limit': 0,
      'is_unlimited_credit': true,
    });
    expect(zeroCredit.isUnlimitedCredit, isFalse);
    expect(zeroCredit.creditLimit, 0.0);
    expect(unlimited.isUnlimitedCredit, isTrue);
  });

  testWidgets('A02: CustomerShell requires explicit selection when multiple active memberships exist', (tester) async {
    final d1 = const Customer(id: 'd1', name: 'Dealer Alpha');
    final d2 = const Customer(id: 'd2', name: 'Dealer Beta');
    final router = GoRouter(
      initialLocation: '/customer/catalog',
      routes: [
        GoRoute(
          path: '/customer/catalog',
          builder: (_, _) => const CustomerShell(child: Text('Customer Workspace')),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          activeDealerMembershipsProvider.overrideWith((ref) async => [d1, d2]),
          currentCustomerProvider.overrideWith((ref) async => null),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Select Active Dealer'), findsOneWidget);
    expect(find.text('Dealer Alpha'), findsOneWidget);
    expect(find.text('Dealer Beta'), findsOneWidget);
    expect(find.text('Customer Workspace'), findsNothing);
  });

  test('T06: Variant.fromJson parses stock_qty 22.75 and stock_synced_at', () {
    final v = Variant.fromJson({
      'id': 'var-1',
      'series_id': 'ser-1',
      'name': 'UPVC Pipe 25mm',
      'mrp': 100.0,
      'stock_qty': 22.75,
      'stock_synced_at': '2026-12-27T10:00:00Z',
      'created_at': '2026-12-01T00:00:00Z',
    });
    expect(v.stockQty, 22.75);
  });

  test('A02: Legacy user-only cart migrates safely and multi-dealer switching isolates baskets across restart', () async {
    final legacyItems = [
      {
        'id': 'v1',
        'series_id': 's1',
        'name': 'Legacy Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 3,
      }
    ];
    SharedPreferences.setMockInitialValues({
      '${AppConfig.target.cartKey}_cust-user-1': jsonEncode(legacyItems),
    });

    // 1. Single-dealer startup recovers legacy user-only cart to dealer-A
    final singleDealerContainer = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await singleDealerContainer.read(activeDealerMembershipsProvider.future);
    await singleDealerContainer.read(currentCustomerProvider.future);
    singleDealerContainer.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(singleDealerContainer.read(cartProvider).length, 1);
    expect(singleDealerContainer.read(cartProvider).first.qty, 3);
    singleDealerContainer.dispose();

    // 2. Multi-dealer switching in ONE ProviderContainer preserves Dealer A and Dealer B separately
    final selectedDealer = StateProvider<Customer?>((ref) => const Customer(id: 'dealer-A', name: 'Dealer A'));
    final multiContainer = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
              const Customer(id: 'dealer-B', name: 'Dealer B'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => ref.watch(selectedDealer)),
      ],
    );
    await multiContainer.read(activeDealerMembershipsProvider.future);
    await multiContainer.read(currentCustomerProvider.future);
    multiContainer.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(multiContainer.read(cartProvider).first.qty, 3);

    // Switch to Dealer B and add different qty
    multiContainer.read(selectedDealer.notifier).state = const Customer(id: 'dealer-B', name: 'Dealer B');
    await multiContainer.read(currentCustomerProvider.future);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(multiContainer.read(cartProvider), isEmpty);
    final v2 = Variant(id: 'v2', seriesId: 's1', name: 'Dealer B Pipe', mrp: 200, createdAt: DateTime(2026));
    multiContainer.read(cartProvider.notifier).setVariantQty(v2, 7);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Switch back to Dealer A -> Dealer A's qty 3 is still intact
    multiContainer.read(selectedDealer.notifier).state = const Customer(id: 'dealer-A', name: 'Dealer A');
    await multiContainer.read(currentCustomerProvider.future);
    multiContainer.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(multiContainer.read(cartProvider).first.variant.id, 'v1');
    expect(multiContainer.read(cartProvider).first.qty, 3);
    multiContainer.dispose();

    // 3. Simulate app restart by creating a new container for Dealer B -> qty 7 persists
    final restartedB = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
              const Customer(id: 'dealer-B', name: 'Dealer B'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-B', name: 'Dealer B')),
      ],
    );
    await restartedB.read(activeDealerMembershipsProvider.future);
    await restartedB.read(currentCustomerProvider.future);
    restartedB.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(restartedB.read(cartProvider).length, 1);
    expect(restartedB.read(cartProvider).first.variant.id, 'v2');
    expect(restartedB.read(cartProvider).first.qty, 7);
    restartedB.dispose();
  });

  test('A02: Multi-dealer legacy cart recovery refuses overwrite, checks revoked membership, and clearSubmittedBasket protects Dealer B', () async {
    final legacyItems = [
      {
        'id': 'v1',
        'series_id': 's1',
        'name': 'Legacy Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 4,
      }
    ];
    final dealerBItems = [
      {
        'id': 'v2',
        'series_id': 's1',
        'name': 'Dealer B Pipe',
        'mrp': 200.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 7,
      }
    ];
    SharedPreferences.setMockInitialValues({
      '${AppConfig.target.cartKey}_cust-user-1': jsonEncode(legacyItems),
      '${AppConfig.target.cartKey}_cust-user-1_dealer-B': jsonEncode(dealerBItems),
    });

    final selectedDealer = StateProvider<Customer?>((ref) => const Customer(id: 'dealer-A', name: 'Dealer A'));
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
              const Customer(id: 'dealer-B', name: 'Dealer B'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => ref.watch(selectedDealer)),
      ],
    );
    addTearDown(container.dispose);

    await container.read(activeDealerMembershipsProvider.future);
    await container.read(currentCustomerProvider.future);
    container.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Cannot overwrite existing Dealer B basket
    expect(await container.read(cartProvider.notifier).recoverLegacyCartToDealer('dealer-B'), isFalse);
    // Cannot recover to revoked/unrelated dealer-C
    expect(await container.read(cartProvider.notifier).recoverLegacyCartToDealer('dealer-C'), isFalse);
    // Recovering to Dealer A succeeds
    expect(await container.read(cartProvider.notifier).recoverLegacyCartToDealer('dealer-A'), isTrue);
    expect(container.read(cartProvider).first.qty, 4);

    // Delayed Dealer A submission completes AFTER switching to Dealer B:
    final submittedQty = {'v1': 4};
    container.read(selectedDealer.notifier).state = const Customer(id: 'dealer-B', name: 'Dealer B');
    await container.read(currentCustomerProvider.future);
    container.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(cartProvider).first.qty, 7);

    // Clear ONLY Dealer A's submitted basket -> Dealer B's qty 7 remains intact!
    await container.read(cartProvider.notifier).clearSubmittedBasket(
          expectedUserId: 'cust-user-1',
          expectedScopeId: 'dealer-A',
          submittedQtyByVariantId: submittedQty,
        );
    expect(container.read(cartProvider).length, 1);
    expect(container.read(cartProvider).first.variant.id, 'v2');
    expect(container.read(cartProvider).first.qty, 7);

    // Switching back to Dealer A confirms Dealer A's basket was cleared
    container.read(selectedDealer.notifier).state = const Customer(id: 'dealer-A', name: 'Dealer A');
    await container.read(currentCustomerProvider.future);
    container.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(container.read(cartProvider), isEmpty);
  });

  test('Fix 1: Automatic single-dealer cart migration preserves original legacy key when setValue returns false', () async {
    final legacyItems = [
      {
        'id': 'v1',
        'series_id': 's1',
        'name': 'Legacy Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 5,
      }
    ];
    final legacyPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1';
    final destPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final store = _FailWriteStore({legacyPrefKey: jsonEncode(legacyItems)});
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await container.read(activeDealerMembershipsProvider.future);
    await container.read(currentCustomerProvider.future);
    container.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final durable = await store.getAll();
    expect(durable.containsKey(legacyPrefKey), isTrue, reason: 'Original legacy basket must remain in durable store when write returns false');
    expect(durable.containsKey(destPrefKey), isFalse);
    container.dispose();

    // Subsequent successful write recovers the legacy basket cleanly
    final okStore = InMemorySharedPreferencesStore.withData(Map<String, Object>.from(durable));
    SharedPreferencesStorePlatform.instance = okStore;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();
    final retryContainer = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await retryContainer.read(activeDealerMembershipsProvider.future);
    await retryContainer.read(currentCustomerProvider.future);
    retryContainer.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final recoveredDurable = await okStore.getAll();
    expect(recoveredDurable.containsKey(destPrefKey), isTrue);
    expect(recoveredDurable.containsKey(legacyPrefKey), isFalse);
    expect(retryContainer.read(cartProvider).first.qty, 5);
    retryContainer.dispose();
  });

  test('Fix 1b: Thrown storage write exception preserves legacy basket', () async {
    final legacyItems = [
      {
        'id': 'v1',
        'series_id': 's1',
        'name': 'Legacy Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 6,
      }
    ];
    final legacyPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1';
    final store = _ThrowWriteStore({legacyPrefKey: jsonEncode(legacyItems)});
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await container.read(activeDealerMembershipsProvider.future);
    await container.read(currentCustomerProvider.future);
    container.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final durable = await store.getAll();
    expect(durable.containsKey(legacyPrefKey), isTrue);
    container.dispose();
  });

  group('Fix 2 durable checkout (with isolated SQLite)', () {
    late Directory fix2TempDir;
    setUp(() async {
      fix2TempDir = await Directory.systemTemp.createTemp('jay_p2_fix2_');
      LocalDatabase.instance.db = AppDatabase(NativeDatabase(File('${fix2TempDir.path}/db.sqlite')));
    });
    tearDown(() async {
      await LocalDatabase.instance.closeAndReset();
      if (await fix2TempDir.exists()) await fix2TempDir.delete(recursive: true);
    });

    testWidgets('Fix 2: Disposed CustomerCartScreen during delayed online & offline submission clears Dealer A without touching Dealer B', (tester) async {
    final dealerA = const Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
    final dealerB = const Customer(id: 'dealer-B', name: 'Dealer B', isUnlimitedCredit: true);
    final vA = Variant(id: 'vA', seriesId: 's1', name: 'Pipe A', mrp: 100, createdAt: DateTime(2026));
    final vB = Variant(id: 'vB', seriesId: 's1', name: 'Pipe B', mrp: 200, createdAt: DateTime(2026));

    SharedPreferences.setMockInitialValues({
      '${AppConfig.target.cartKey}_cust-user-1_dealer-A': jsonEncode([
        {
          'id': 'vA',
          'series_id': 's1',
          'name': 'Pipe A',
          'mrp': 100.0,
          'std_pkg_qty': 1,
          'box_pkg_qty': 1,
          'current_discount_rate': 0.0,
          'created_at': '2026-12-01T00:00:00.000',
          'qty': 2,
        }
      ]),
      '${AppConfig.target.cartKey}_cust-user-1_dealer-B': jsonEncode([
        {
          'id': 'vB',
          'series_id': 's1',
          'name': 'Pipe B',
          'mrp': 200.0,
          'std_pkg_qty': 1,
          'box_pkg_qty': 1,
          'current_discount_rate': 0.0,
          'created_at': '2026-12-01T00:00:00.000',
          'qty': 7,
        }
      ]),
    });

    final submitCompleter = Completer<OrderSubmissionResult>();
    String? capturedDraftId;
    final selectedDealer = StateProvider<Customer?>((ref) => dealerA);
    final showCart = StateProvider<bool>((ref) => true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          activeDealerMembershipsProvider.overrideWith((ref) async => [dealerA, dealerB]),
          currentCustomerProvider.overrideWith((ref) async => ref.watch(selectedDealer)),
          appSettingsProvider.overrideWith((ref) async => const AppSettings(id: 's1', customerSelfOrderEnabled: true, enforceCreditLimit: false)),
          isOnlineProvider.overrideWithValue(true),
          checkoutReviewProvider.overrideWithValue(null), // This fixture supplies its own offline/test transport.
          customerOnlineSubmitProvider.overrideWithValue(({required customerId, required localDraftId, required items}) {
            capturedDraftId = localDraftId;
            return submitCompleter.future;
          }),
        ],
        child: Consumer(
          builder: (ctx, ref, _) => MaterialApp(
            home: ref.watch(showCart) ? const CustomerCartScreen() : const Scaffold(body: Text('Other Screen')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap Submit Order for Dealer A
    final submitBtn = find.text('Submit Order');
    await tester.ensureVisible(submitBtn);
    await tester.tap(submitBtn);
    await tester.pump();

    // Dispose CustomerCartScreen AND switch active dealer to Dealer B while submission is in flight
    final el = tester.element(find.byType(MaterialApp));
    final container = ProviderScope.containerOf(el);
    final cartSub = container.listen(cartProvider, (_, _) {});
    addTearDown(cartSub.close);
    container.read(showCart.notifier).state = false;
    container.read(selectedDealer.notifier).state = dealerB;
    await container.read(currentCustomerProvider.future);
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.text('Other Screen'), findsOneWidget);
    expect(container.read(cartProvider).first.qty, 7);

    // Complete Dealer A's delayed submission after CustomerCartScreen is disposed
    submitCompleter.complete(OrderSubmissionResult.fromRpc({
      'order_id': 'rem-fix2-1',
      'customer_id': 'dealer-A',
      'submitted_by_user_id': 'cust-user-1',
      'local_draft_id': capturedDraftId,
      'deduplicated': false,
      'items': [{'variant_id': 'vA', 'qty': 2}],
      'line_count': 1,
    }));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    // Dealer B still has qty 7 and zero exceptions occurred
    expect(container.read(cartProvider).length, 1);
    expect(container.read(cartProvider).first.variant.id, 'vB');
    expect(container.read(cartProvider).first.qty, 7);

    // Verify Dealer A's basket is empty in SharedPreferences
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('${AppConfig.target.cartKey}_cust-user-1_dealer-A'), isNull);
    expect(vA.id, 'vA');
    expect(vB.id, 'vB');
  });
  });

  testWidgets('Fix 2b: Failed delayed submission preserves Dealer A and Dealer B baskets even after disposal', (tester) async {
    final dealerA = const Customer(id: 'dealer-A', name: 'Dealer A', isUnlimitedCredit: true);
    final dealerB = const Customer(id: 'dealer-B', name: 'Dealer B', isUnlimitedCredit: true);

    SharedPreferences.setMockInitialValues({
      '${AppConfig.target.cartKey}_cust-user-1_dealer-A': jsonEncode([
        {
          'id': 'vA',
          'series_id': 's1',
          'name': 'Pipe A',
          'mrp': 100.0,
          'std_pkg_qty': 1,
          'box_pkg_qty': 1,
          'current_discount_rate': 0.0,
          'created_at': '2026-12-01T00:00:00.000',
          'qty': 3,
        }
      ]),
      '${AppConfig.target.cartKey}_cust-user-1_dealer-B': jsonEncode([
        {
          'id': 'vB',
          'series_id': 's1',
          'name': 'Pipe B',
          'mrp': 200.0,
          'std_pkg_qty': 1,
          'box_pkg_qty': 1,
          'current_discount_rate': 0.0,
          'created_at': '2026-12-01T00:00:00.000',
          'qty': 7,
        }
      ]),
    });

    final submitCompleter = Completer<void>();
    final selectedDealer = StateProvider<Customer?>((ref) => dealerA);
    final showCart = StateProvider<bool>((ref) => true);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          activeDealerMembershipsProvider.overrideWith((ref) async => [dealerA, dealerB]),
          currentCustomerProvider.overrideWith((ref) async => ref.watch(selectedDealer)),
          appSettingsProvider.overrideWith((ref) async => const AppSettings(id: 's1', customerSelfOrderEnabled: true, enforceCreditLimit: false)),
          isOnlineProvider.overrideWithValue(false),
          customerOfflineSaveProvider.overrideWithValue(({required localId, required customerId, required customerName, required items, required ownerUserId}) => submitCompleter.future),
        ],
        child: Consumer(
          builder: (ctx, ref, _) => MaterialApp(
            home: ref.watch(showCart) ? const CustomerCartScreen() : const Scaffold(body: Text('Other Screen')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final submitBtn = find.text('Submit Order');
    await tester.ensureVisible(submitBtn);
    await tester.tap(submitBtn);
    await tester.pump();

    final el = tester.element(find.byType(MaterialApp));
    final container = ProviderScope.containerOf(el);
    final cartSub = container.listen(cartProvider, (_, _) {});
    addTearDown(cartSub.close);
    container.read(showCart.notifier).state = false;
    container.read(selectedDealer.notifier).state = dealerB;
    await container.read(currentCustomerProvider.future);
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();

    // Offline save fails -> BOTH Dealer A and Dealer B baskets remain preserved!
    submitCompleter.completeError(Exception('Disk error'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('${AppConfig.target.cartKey}_cust-user-1_dealer-A'), isNotNull);
    expect(container.read(cartProvider).first.qty, 7);
  });

  test('Fix 3a: Failed legacy-key removal does not resurrect submitted basket on cold restart', () async {
    final legacyItems = [
      {
        'id': 'v1',
        'series_id': 's1',
        'name': 'Legacy Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 4,
      }
    ];
    final legacyPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1';
    final store = _FailRemovalStore(legacyPrefKey, {legacyPrefKey: jsonEncode(legacyItems)});
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    // 1. Migrate (remove returns false once), then submit & clear Dealer A
    final c1 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c1.read(activeDealerMembershipsProvider.future);
    await c1.read(currentCustomerProvider.future);
    c1.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c1.read(cartProvider).first.qty, 4);

    await c1.read(cartProvider.notifier).clearSubmittedBasket(
          expectedUserId: 'cust-user-1',
          expectedScopeId: 'dealer-A',
          submittedQtyByVariantId: {'v1': 4},
        );
    c1.dispose();

    // 2. Cold restart with same durable store -> submitted qty 4 MUST NOT reappear!
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();
    final c2 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c2.read(activeDealerMembershipsProvider.future);
    await c2.read(currentCustomerProvider.future);
    c2.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c2.read(cartProvider), isEmpty, reason: 'Already-migrated & submitted legacy basket must not reappear');
    c2.dispose();
  });

  test('Fix 3b: Failed destination write does not populate cartProvider from in-memory cache', () async {
    final legacyItems = [
      {
        'id': 'v1',
        'series_id': 's1',
        'name': 'Legacy Pipe',
        'mrp': 100.0,
        'std_pkg_qty': 1,
        'box_pkg_qty': 1,
        'current_discount_rate': 0.0,
        'created_at': '2026-12-01T00:00:00.000',
        'qty': 4,
      }
    ];
    final legacyPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1';
    final store = _FailWriteStore({legacyPrefKey: jsonEncode(legacyItems)});
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await container.read(activeDealerMembershipsProvider.future);
    await container.read(currentCustomerProvider.future);
    container.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(container.read(cartProvider), isEmpty, reason: 'Failed write must not display unverified cached destination');
    expect(container.read(lastCartRecoveryErrorProvider), isNotNull);
    container.dispose();
  });

  test('Fix 3c: Failed scoped basket removal on submission does not resurrect submitted qty on cold restart', () async {
    final dealerAPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final store = _FailRemovalStore(dealerAPrefKey, {
      dealerAPrefKey: jsonEncode([
        {
          'id': 'v1',
          'series_id': 's1',
          'name': 'Pipe A',
          'mrp': 100.0,
          'std_pkg_qty': 1,
          'box_pkg_qty': 1,
          'current_discount_rate': 0.0,
          'created_at': '2026-12-01T00:00:00.000',
          'qty': 4,
        }
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final c1 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c1.read(activeDealerMembershipsProvider.future);
    await c1.read(currentCustomerProvider.future);
    c1.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c1.read(cartProvider).first.qty, 4);

    // clearSubmittedBasket encounters remove() returning false
    await c1.read(cartProvider.notifier).clearSubmittedBasket(
          expectedUserId: 'cust-user-1',
          expectedScopeId: 'dealer-A',
          submittedQtyByVariantId: {'v1': 4},
        );
    c1.dispose();

    // Cold restart must NOT resurrect submitted qty 4
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();
    final c2 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [const Customer(id: 'dealer-A', name: 'Dealer A')]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c2.read(activeDealerMembershipsProvider.future);
    await c2.read(currentCustomerProvider.future);
    c2.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c2.read(cartProvider), isEmpty, reason: 'Confirmed submission must not reappear after failed remove()');
    c2.dispose();
  });

  test('Fix 4: Fresh basket with same SKU + another SKU survives failed basket removal and protects Dealer B', () async {
    final dealerAPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final dealerBPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-B';
    final reconcilePrefKey = 'flutter.${AppConfig.target.cartKey}_submitted_cust-user-1_dealer-A';

    final store = _FailRemovalStore(dealerAPrefKey, {
      dealerAPrefKey: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 4},
      ]),
      dealerBPrefKey: jsonEncode([
        {'id': 'b-item', 'series_id': 's1', 'name': 'B Item', 'mrp': 20.0, 'qty': 7},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final c1 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
              const Customer(id: 'dealer-B', name: 'Dealer B'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c1.read(activeDealerMembershipsProvider.future);
    await c1.read(currentCustomerProvider.future);
    c1.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    await c1.read(cartProvider.notifier).clearSubmittedBasket(
          expectedUserId: 'cust-user-1',
          expectedScopeId: 'dealer-A',
          submittedQtyByVariantId: {'pipe': 4},
        );
    // Start fresh basket with same SKU (qty 4) + another SKU (qty 3)
    c1.read(cartProvider.notifier).setVariantQty(
          Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 10, createdAt: DateTime(2026)),
          4,
        );
    c1.read(cartProvider.notifier).setVariantQty(
          Variant(id: 'elbow', seriesId: 's1', name: 'Elbow', mrp: 15, createdAt: DateTime(2026)),
          3,
        );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    c1.dispose();

    // Two consecutive cold restarts -> both pipe:4 and elbow:3 survive, Dealer B:7 untouched
    for (int r = 0; r < 2; r++) {
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.resetStatic();
      final cR = ProviderContainer(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          activeDealerMembershipsProvider.overrideWith((ref) async => [
                const Customer(id: 'dealer-A', name: 'Dealer A'),
                const Customer(id: 'dealer-B', name: 'Dealer B'),
              ]),
          currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
        ],
      );
      await cR.read(activeDealerMembershipsProvider.future);
      await cR.read(currentCustomerProvider.future);
      cR.read(cartProvider);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(cR.read(cartProvider.notifier).qtyFor('pipe'), 4);
      expect(cR.read(cartProvider.notifier).qtyFor('elbow'), 3);
      cR.dispose();
    }

    final durable = await store.getAll();
    expect(durable.containsKey(reconcilePrefKey), isFalse);
    expect(jsonDecode(durable[dealerBPrefKey] as String).single['qty'], 7);
  });

  test('Fix 4b: Failed reconcilePrefKey removal is idempotent across two cold restarts', () async {
    final dealerAPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final reconcilePrefKey = 'flutter.${AppConfig.target.cartKey}_submitted_cust-user-1_dealer-A';
    final store = _FailRemovalStore(reconcilePrefKey, {
      dealerAPrefKey: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 4},
      ]),
      reconcilePrefKey: jsonEncode({
        'op_id': 'op-1',
        'revision': 'legacy',
        'base_fingerprint': 'pipe:4',
        'expected_fingerprint': 'pipe:2',
        'expected_items': [
          {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 2},
        ],
        'qty_by_variant': {'pipe': 2},
      }),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    for (int r = 0; r < 2; r++) {
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.resetStatic();
      final c = ProviderContainer(
        overrides: [
          authProvider.overrideWith(() => _ActiveCustomerAuth()),
          activeDealerMembershipsProvider.overrideWith((ref) async => [
                const Customer(id: 'dealer-A', name: 'Dealer A'),
              ]),
          currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
        ],
      );
      await c.read(activeDealerMembershipsProvider.future);
      await c.read(currentCustomerProvider.future);
      c.read(cartProvider);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(c.read(cartProvider.notifier).qtyFor('pipe'), 2, reason: 'Restart $r must stay at qty 2');
      c.dispose();
    }
  });

  test('Fix 4c: Rapid edits after partial clearSubmittedBasket persist cleanly and isolate other users', () async {
    final dealerAPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final otherUserPrefKey = 'flutter.${AppConfig.target.cartKey}_cust-user-2_dealer-A';
    final store = InMemorySharedPreferencesStore.withData({
      dealerAPrefKey: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 4},
      ]),
      otherUserPrefKey: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 9},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final c1 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c1.read(activeDealerMembershipsProvider.future);
    await c1.read(currentCustomerProvider.future);
    c1.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    await c1.read(cartProvider.notifier).clearSubmittedBasket(
          expectedUserId: 'cust-user-1',
          expectedScopeId: 'dealer-A',
          submittedQtyByVariantId: {'pipe': 2},
        );
    final pipe = Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 10, createdAt: DateTime(2026));
    c1.read(cartProvider.notifier).addItem(pipe);
    c1.read(cartProvider.notifier).setQty('pipe', 5);
    c1.read(cartProvider.notifier).setVariantQty(pipe, 6);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    c1.dispose();

    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();
    final c2 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c2.read(activeDealerMembershipsProvider.future);
    await c2.read(currentCustomerProvider.future);
    c2.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c2.read(cartProvider.notifier).qtyFor('pipe'), 6);
    c2.dispose();

    final durable = await store.getAll();
    expect(jsonDecode(durable[otherUserPrefKey] as String).single['qty'], 9);
  });

  test('Fix 5a: Explicit clear() then replacing with same qty during pending checkout preserves new basket', () async {
    final keyA = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final keyB = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-B';
    final store = InMemorySharedPreferencesStore.withData({
      keyA: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 2},
      ]),
      keyB: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 7},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final c = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
              const Customer(id: 'dealer-B', name: 'Dealer B'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c.read(activeDealerMembershipsProvider.future);
    await c.read(currentCustomerProvider.future);
    final cart = c.read(cartProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final snap = cart.captureCheckoutSnapshot(operationId: 'op-clear-same');
    expect(snap.submittedQtyByVariantId, {'pipe': 2});
    cart.clear();
    final pipe = Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 10, createdAt: DateTime(2026));
    cart.setVariantQty(pipe, 2);
    await cart.clearSubmittedBasketFromSnapshot(snap);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(cart.qtyFor('pipe'), 2);
    final durable = await store.getAll();
    expect(jsonDecode(durable[keyA] as String).single['qty'], 2);
    expect(jsonDecode(durable[keyB] as String).single['qty'], 7);
    c.dispose();
  });

  test('Fix 5b: Removing and re-adding one line of a multi-line cart preserves re-added line and isolates other user', () async {
    final keyA = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final otherKey = 'flutter.${AppConfig.target.cartKey}_cust-user-2_dealer-A';
    final store = InMemorySharedPreferencesStore.withData({
      keyA: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 2},
        {'id': 'elbow', 'series_id': 's1', 'name': 'Elbow', 'mrp': 15.0, 'qty': 3},
      ]),
      otherKey: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 9},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final c = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c.read(activeDealerMembershipsProvider.future);
    await c.read(currentCustomerProvider.future);
    final cart = c.read(cartProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final snap = cart.captureCheckoutSnapshot(operationId: 'op-multiline');
    cart.removeItem('pipe');
    final pipe = Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 10, createdAt: DateTime(2026));
    cart.setVariantQty(pipe, 2);

    await cart.clearSubmittedBasketFromSnapshot(snap);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(cart.qtyFor('pipe'), 2);
    expect(cart.qtyFor('elbow'), 0);
    final durable = await store.getAll();
    final savedA = jsonDecode(durable[keyA] as String) as List;
    expect(savedA.length, 1);
    expect(savedA.single['id'], 'pipe');
    expect(savedA.single['qty'], 2);
    expect(jsonDecode(durable[otherKey] as String).single['qty'], 9);
    c.dispose();
  });

  test('Fix 5c: Duplicate completion with same operationId is idempotent across edit and cold restart', () async {
    final keyA = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final store = InMemorySharedPreferencesStore.withData({
      keyA: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 6},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final c1 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c1.read(activeDealerMembershipsProvider.future);
    await c1.read(currentCustomerProvider.future);
    final cart = c1.read(cartProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final snap = CartCheckoutSnapshot(
      operationId: 'op-dup-1',
      userId: 'cust-user-1',
      scopeId: 'dealer-A',
      basketId: 'legacy',
      submittedQtyByVariantId: const {'pipe': 2},
      submittedLineIdsByVariantId: const {'pipe': 'legacy_pipe'},
    );
    await cart.clearSubmittedBasketFromSnapshot(snap);
    await cart.clearSubmittedBasketFromSnapshot(snap);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(cart.qtyFor('pipe'), 4);
    c1.dispose();

    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();
    final c2 = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c2.read(activeDealerMembershipsProvider.future);
    await c2.read(currentCustomerProvider.future);
    c2.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(c2.read(cartProvider.notifier).qtyFor('pipe'), 4);
    c2.dispose();
  });

  test('Fix 5d: Switching to Dealer B during pending save for Dealer A completes A without cancelling or leaking into B', () async {
    final keyA = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-A';
    final keyB = 'flutter.${AppConfig.target.cartKey}_cust-user-1_dealer-B';
    final store = InMemorySharedPreferencesStore.withData({
      keyA: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 2},
      ]),
      keyB: jsonEncode([
        {'id': 'elbow', 'series_id': 's1', 'name': 'Elbow', 'mrp': 15.0, 'qty': 7},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.resetStatic();

    final selectedDealer = StateProvider<Customer?>((ref) => const Customer(id: 'dealer-A', name: 'Dealer A'));
    final c = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
              const Customer(id: 'dealer-B', name: 'Dealer B'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => ref.watch(selectedDealer)),
      ],
    );
    await c.read(activeDealerMembershipsProvider.future);
    await c.read(currentCustomerProvider.future);
    c.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    final snapA = c.read(cartProvider.notifier).captureCheckoutSnapshot(operationId: 'op-switch');
    final pipe = Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 10, createdAt: DateTime(2026));
    c.read(cartProvider.notifier).setVariantQty(pipe, 5);
    // Immediately switch to Dealer B while A's save is queued
    c.read(selectedDealer.notifier).state = const Customer(id: 'dealer-B', name: 'Dealer B');
    await c.read(currentCustomerProvider.future);
    c.read(cartProvider);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // Dealer B shows 7 elbows, never A's pipes
    expect(c.read(cartProvider.notifier).qtyFor('elbow'), 7);
    expect(c.read(cartProvider.notifier).qtyFor('pipe'), 0);

    // Complete A's checkout while B is active
    await c.read(cartProvider.notifier).clearSubmittedBasketFromSnapshot(snapA);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // B stays 7, A on disk is 3 (5 - 2)
    expect(c.read(cartProvider.notifier).qtyFor('elbow'), 7);
    final durable = await store.getAll();
    expect(jsonDecode(durable[keyA] as String).single['qty'], 3);
    expect(jsonDecode(durable[keyB] as String).single['qty'], 7);
    c.dispose();
  });

  test('Fix 5e: Migrated legacy cart handles addItem/setQty/setVariantQty continuous edits and remove+readd replacement', () async {
    final legacyKey = '${AppConfig.target.cartKey}_cust-user-1';
    final scopedKey = '${legacyKey}_dealer-A';
    SharedPreferences.setMockInitialValues({
      legacyKey: jsonEncode([
        {'id': 'pipe', 'series_id': 's1', 'name': 'Pipe', 'mrp': 10.0, 'qty': 2},
        {'id': 'elbow', 'series_id': 's1', 'name': 'Elbow', 'mrp': 15.0, 'qty': 2},
      ]),
    });

    final c = ProviderContainer(
      overrides: [
        authProvider.overrideWith(() => _ActiveCustomerAuth()),
        activeDealerMembershipsProvider.overrideWith((ref) async => [
              const Customer(id: 'dealer-A', name: 'Dealer A'),
            ]),
        currentCustomerProvider.overrideWith((ref) async => const Customer(id: 'dealer-A', name: 'Dealer A')),
      ],
    );
    await c.read(activeDealerMembershipsProvider.future);
    await c.read(currentCustomerProvider.future);
    final cart = c.read(cartProvider.notifier);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final pipe = Variant(id: 'pipe', seriesId: 's1', name: 'Pipe', mrp: 10, createdAt: DateTime(2026));
    final elbow = Variant(id: 'elbow', seriesId: 's1', name: 'Elbow', mrp: 15, createdAt: DateTime(2026));
    final snap = cart.captureCheckoutSnapshot(operationId: 'op-migrated-multi');

    // Continuous edits via addItem + setVariantQty on pipe (2 -> 3 -> 5), remove+readd on elbow (2 -> 0 -> 2)
    cart.addItem(pipe);
    cart.setVariantQty(pipe, 5);
    cart.removeItem('elbow');
    cart.setQty('elbow', 2); // Not present so no-op; re-add via setVariantQty
    cart.setVariantQty(elbow, 2);

    await cart.clearSubmittedBasketFromSnapshot(snap);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(cart.qtyFor('pipe'), 3, reason: 'Continuous migrated line deducts 2 from 5 -> 3');
    expect(cart.qtyFor('elbow'), 2, reason: 'Removed & re-added migrated line survives intact');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final saved = jsonDecode(prefs.getString(scopedKey)!) as List;
    expect(saved.firstWhere((e) => e['id'] == 'pipe')['qty'], 3);
    expect(saved.firstWhere((e) => e['id'] == 'elbow')['qty'], 2);
    c.dispose();
  });
}
