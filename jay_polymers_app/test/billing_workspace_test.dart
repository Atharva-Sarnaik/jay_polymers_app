import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/auth/approval_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/router/app_router.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/features/accountant/screens/order_queue_screen.dart';
import 'package:jay_polymers_app/features/accountant/screens/order_detail_screen.dart';
import 'package:jay_polymers_app/features/accountant/screens/counter_billing_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/shared/widgets/adaptive_shell.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

class _Staff extends AuthNotifier {
  _Staff(this.role);
  final AppRole role;
  String? notesAtSignOut;

  @override
  Future<void> signOut() async {
    notesAtSignOut = (await CounterDraftStore.loadAll(role.name)).single.notes;
    state = const AuthState();
  }

  @override
  AuthState build() => AuthState(
    role: role,
    user: sb.User(
      id: role.name,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      createdAt: '',
    ),
  );
}

final _order = Order(
  id: '12345678',
  customerId: 'customer1',
  customerName: 'Dealer',
  status: 'CHIT_GENERATED',
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

class _Queue extends OrderQueueController {
  @override
  Future<OrderQueueState> build() async => OrderQueueState(orders: [_order]);
}

void main() {
  for (final role in [AppRole.admin, AppRole.accountant]) {
    for (final width in [360.0, 1440.0]) {
      testWidgets('$role queue and new bill at $width', (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 800);
        addTearDown(tester.view.reset);
        final container = ProviderContainer(
          overrides: [
            authProvider.overrideWith(() => _Staff(role)),
            approvalLifecycleProvider.overrideWith(
              (ref) async => AccountLifecycleState.active,
            ),
            tallyConfigProvider.overrideWith((ref) async => null),
            appSettingsProvider.overrideWith(
              (ref) async =>
                  const AppSettings(id: 'test', companyName: 'Sandbox'),
            ),
            orderQueueControllerProvider.overrideWith(_Queue.new),
            orderDetailProvider.overrideWith((ref, id) async => _order),
            pendingApprovalCountsProvider.overrideWith((ref) async => {}),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(routerProvider);
        addTearDown(router.dispose);
        final root = '/${role.name}';
        for (final suffix in ['', '/discount', '/invoice']) {
          final match = router.configuration.findMatch(
            Uri.parse('$root/orders/123$suffix'),
          );
          expect(match.pathParameters['orderId'], '123');
        }
        router.go('$root/queue');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(OrderQueueScreen), findsOneWidget);
        final shell = tester.widget<AdaptiveShell>(find.byType(AdaptiveShell));
        expect(shell.navItems[shell.selectedIndex].label, 'Queue');
        for (final label in ['Catalog', 'Settings', 'Queue', 'New Bill']) {
          expect(shell.navItems.where((it) => it.label == label), hasLength(1));
        }
        router.refresh();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Apply Discount'));
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '$root/orders/12345678/discount');
        await tester.tap(find.byIcon(Icons.arrow_back_rounded).first);
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '$root/queue');
        for (final suffix in ['', '/discount', '/invoice']) {
          router.go('$root/orders/12345678$suffix');
          await tester.pumpAndSettle();
          expect(router.state.uri.path, '$root/orders/12345678$suffix');
          await tester.tap(find.byIcon(Icons.arrow_back_rounded).first);
          await tester.pumpAndSettle();
          expect(router.state.uri.path, '$root/queue');
        }
        await tester.tap(
          find.descendant(
            of: find.byType(OrderQueueScreen),
            matching: find.text('New Bill'),
          ),
        );
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '$root/new-bill');
        expect(find.byType(CounterBillingScreen), findsOneWidget);
        router.go('$root/queue');
        await tester.pumpAndSettle();
        expect(find.byType(OrderQueueScreen), findsOneWidget);
        router.go('$root/new-bill');
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
          'draft-$root',
        );
        final staff = container.read(authProvider.notifier) as _Staff;
        tester.widget<AdaptiveShell>(find.byType(AdaptiveShell)).onSignOut();
        await tester.pumpAndSettle();
        expect(staff.notesAtSignOut, 'draft-$root');
        expect(await CounterDraftStore.loadAll('other-user'), isEmpty);
        expect(router.state.uri.path, AppRoutes.login);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
