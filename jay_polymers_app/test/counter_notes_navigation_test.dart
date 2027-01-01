import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/core/router/app_router.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/features/accountant/screens/counter_billing_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

class _FakeAuth extends AuthNotifier {
  final bool authenticated;
  _FakeAuth({this.authenticated = true});

  @override
  AuthState build() => authenticated
      ? AuthState(
          user: sb.User(
            id: 'acct-nav-test',
            appMetadata: const {},
            userMetadata: const {},
            aud: 'authenticated',
            createdAt: '',
          ),
          role: AppRole.accountant,
        )
      : const AuthState();
}

class _ControllablePrefsStore extends InMemorySharedPreferencesStore {
  _ControllablePrefsStore(super.data) : super.withData();
  bool failWrites = false;
  bool throwOnWrite = false;
  Completer<void>? delayGate;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final gate = delayGate;
    if (gate != null) {
      await gate.future;
    }
    if (throwOnWrite) {
      throw Exception('Disk full');
    }
    if (failWrites) return false;
    return super.setValue(valueType, key, value);
  }
}

Widget _wrapRouter(GoRouter router, {bool authenticated = true}) => ProviderScope(
      key: UniqueKey(),
      overrides: [
        authProvider.overrideWith(() => _FakeAuth(authenticated: authenticated)),
        tallyConfigProvider.overrideWith((ref) async => null),
        appSettingsProvider.overrideWith(
          (ref) async => const AppSettings(id: 'test', companyName: 'Sandbox'),
        ),
      ],
      child: MaterialApp.router(routerConfig: router),
    );

GoRouter _buildGuardedRouter({
  required bool Function() isAuthenticated,
}) =>
    GoRouter(
      initialLocation: AppRoutes.accountantNewBill,
      routes: [
        GoRoute(
          path: AppRoutes.accountantNewBill,
          onExit: (context, _) {
            if (!isAuthenticated()) return true;
            return CounterBillingExitGuard.requestExit();
          },
          builder: (_, _) => const CounterBillingScreen(),
        ),
        GoRoute(
          path: AppRoutes.accountantQueue,
          builder: (_, _) => const Scaffold(body: Text('Queue Screen')),
        ),
        GoRoute(
          path: AppRoutes.accountantDashboard,
          builder: (_, _) => const Scaffold(body: Text('Overview Screen')),
        ),
        GoRoute(
          path: AppRoutes.accountantBrands,
          builder: (_, _) => const Scaffold(body: Text('Catalog Screen')),
        ),
        GoRoute(
          path: AppRoutes.accountantTallySettings,
          builder: (_, _) => const Scaffold(body: Text('Tally Screen')),
        ),
        GoRoute(
          path: AppRoutes.accountantSettings,
          builder: (_, _) => const Scaffold(body: Text('Settings Screen')),
        ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _ControllablePrefsStore store;

  setUp(() {
    store = _ControllablePrefsStore({});
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
  });

  group('Back navigation unsaved notes protection', () {
    testWidgets('clean back exits immediately with zero dialogs', (t) async {
      await t.binding.setSurfaceSize(const Size(1700, 1100));
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith(_FakeAuth.new),
          tallyConfigProvider.overrideWith((ref) async => null),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettings(id: 't', companyName: 'Sandbox'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: Text('Home'))),
      ));
      await t.pumpAndSettle();

      final nav = t.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute(builder: (_) => const CounterBillingScreen()));
      await t.pumpAndSettle();

      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Unsaved Notes'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('immediate back flushes valid notes and persists across restart', (t) async {
      await t.binding.setSurfaceSize(const Size(1700, 1100));
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith(_FakeAuth.new),
          tallyConfigProvider.overrideWith((ref) async => null),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettings(id: 't', companyName: 'Sandbox'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: Text('Home'))),
      ));
      await t.pumpAndSettle();

      final nav = t.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute(builder: (_) => const CounterBillingScreen()));
      await t.pumpAndSettle();

      await t.enterText(
        find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
        'PO-9988-SAVE',
      );
      await t.pump();
      await nav.maybePop();
      await t.pumpAndSettle();

      expect(find.text('Unsaved Notes'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      final saved = await CounterDraftStore.loadAll('acct-nav-test');
      expect(saved.single.notes, 'PO-9988-SAVE');
      expect(t.takeException(), isNull);
    });

    testWidgets('back before debounce with false or throwing write blocks exit, supports Stay & Retry, then exits after retry', (t) async {
      await t.binding.setSurfaceSize(const Size(1700, 1100));
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith(_FakeAuth.new),
          tallyConfigProvider.overrideWith((ref) async => null),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettings(id: 't', companyName: 'Sandbox'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: Text('Home'))),
      ));
      await t.pumpAndSettle();

      final nav = t.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute(builder: (_) => const CounterBillingScreen()));
      await t.pumpAndSettle();

      await t.enterText(
        find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
        'Must not lose this',
      );
      await t.pump();

      store.failWrites = true;
      // Rapid double back should produce at most ONE dialog!
      await nav.maybePop();
      await nav.maybePop();
      await t.pumpAndSettle();

      expect(find.text('Unsaved Notes'), findsOneWidget);
      expect(nav.canPop(), isTrue);
      expect(t.takeException(), isNull);

      // Stay & Retry keeps screen & note intact
      await t.tap(find.text('Stay & Retry'));
      await t.pumpAndSettle();
      expect(find.text('Unsaved Notes'), findsNothing);
      expect(find.text('Must not lose this'), findsOneWidget);

      // Throwing write also shows Unsaved Notes cleanly with zero unhandled errors
      store
        ..failWrites = false
        ..throwOnWrite = true;
      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Unsaved Notes'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.tap(find.text('Stay & Retry'));
      await t.pumpAndSettle();

      // Restore storage -> back now saves and pops exactly once!
      store.throwOnWrite = false;
      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      final saved = await CounterDraftStore.loadAll('acct-nav-test');
      expect(saved.single.notes, 'Must not lose this');
      expect(t.takeException(), isNull);
    });

    testWidgets('Discard Notes & Leave keeps previous saved notes and exits cleanly without resurrecting discarded edit', (t) async {
      final seeded = CounterDraft.create(ownerUserId: 'acct-nav-test')
          .withNotes('Original saved note');
      await CounterDraftStore.saveDraft(seeded);
      await CounterDraftStore.setActiveDraftId('acct-nav-test', seeded.draftId);

      await t.binding.setSurfaceSize(const Size(1700, 1100));
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith(_FakeAuth.new),
          tallyConfigProvider.overrideWith((ref) async => null),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettings(id: 't', companyName: 'Sandbox'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: Text('Home'))),
      ));
      await t.pumpAndSettle();

      final nav = t.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute(builder: (_) => const CounterBillingScreen()));
      await t.pumpAndSettle();

      await t.enterText(
        find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
        'Discarded unsaved edit',
      );
      await t.pump();
      store.failWrites = true;

      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Unsaved Notes'), findsOneWidget);

      await t.tap(find.text('Discard Notes & Leave'));
      await t.pumpAndSettle();

      expect(find.text('Home'), findsOneWidget);
      expect(t.takeException(), isNull);
      final saved = await CounterDraftStore.loadAll('acct-nav-test');
      expect(saved.single.notes, 'Original saved note');
    });

    testWidgets('Discard Notes & Leave with throwing write rolls back cache and keeps original saved note', (t) async {
      final seeded = CounterDraft.create(ownerUserId: 'acct-nav-test')
          .withNotes('Original saved note');
      await CounterDraftStore.saveDraft(seeded);
      await CounterDraftStore.setActiveDraftId('acct-nav-test', seeded.draftId);

      await t.binding.setSurfaceSize(const Size(1700, 1100));
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          authProvider.overrideWith(_FakeAuth.new),
          tallyConfigProvider.overrideWith((ref) async => null),
          appSettingsProvider.overrideWith(
            (ref) async => const AppSettings(id: 't', companyName: 'Sandbox'),
          ),
        ],
        child: const MaterialApp(home: Scaffold(body: Text('Home'))),
      ));
      await t.pumpAndSettle();

      final nav = t.state<NavigatorState>(find.byType(Navigator));
      nav.push(MaterialPageRoute(builder: (_) => const CounterBillingScreen()));
      await t.pumpAndSettle();

      await t.enterText(
        find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
        'Discarded unsaved edit',
      );
      await t.pump();
      store.throwOnWrite = true;

      await nav.maybePop();
      await t.pumpAndSettle();
      expect(find.text('Unsaved Notes'), findsOneWidget);

      await t.tap(find.text('Discard Notes & Leave'));
      await t.pumpAndSettle();

      expect(find.text('Home'), findsOneWidget);
      expect(t.takeException(), isNull);
      final saved = await CounterDraftStore.loadAll('acct-nav-test');
      expect(saved.single.notes, 'Original saved note');
    });
  });

  group('Production GoRoute.onExit & sidebar route protection', () {
    for (final dest in const [
      (path: AppRoutes.accountantQueue, label: 'Queue Screen'),
      (path: AppRoutes.accountantDashboard, label: 'Overview Screen'),
      (path: AppRoutes.accountantBrands, label: 'Catalog Screen'),
      (path: AppRoutes.accountantTallySettings, label: 'Tally Screen'),
      (path: AppRoutes.accountantSettings, label: 'Settings Screen'),
    ]) {
      testWidgets('blocks GoRouter exit to ${dest.label} when notes write fails', (t) async {
        await t.binding.setSurfaceSize(const Size(1700, 1100));
        final router = _buildGuardedRouter(isAuthenticated: () => true);
        await t.pumpWidget(_wrapRouter(router));
        await t.pumpAndSettle();

        await t.enterText(
          find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
          'Protect before ${dest.label}',
        );
        await t.pump();
        store.failWrites = true;

        router.go(dest.path);
        await t.pumpAndSettle();

        expect(find.text(dest.label), findsNothing);
        expect(find.text('Unsaved Notes'), findsOneWidget);
        expect(t.takeException(), isNull);

        // Explicitly discard -> proceeds to destination once!
        await t.tap(find.text('Discard Notes & Leave'));
        await t.pumpAndSettle();
        expect(find.text(dest.label), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('forced unauthenticated redirect bypasses Unsaved Notes dialog cleanly with zero unhandled errors', (t) async {
      var authed = true;
      await t.binding.setSurfaceSize(const Size(1700, 1100));
      final router = _buildGuardedRouter(isAuthenticated: () => authed);
      await t.pumpWidget(_wrapRouter(router));
      await t.pumpAndSettle();

      await t.enterText(
        find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
        'Session expiring note',
      );
      await t.pump();
      store.failWrites = true;
      authed = false;

      router.go(AppRoutes.accountantQueue);
      await t.pumpAndSettle();

      expect(find.text('Unsaved Notes'), findsNothing);
      expect(find.text('Queue Screen'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('typing B during delayed save of A preserves B without stale dirty clear', (t) async {
      await t.binding.setSurfaceSize(const Size(1700, 1100));
      final router = _buildGuardedRouter(isAuthenticated: () => true);
      await t.pumpWidget(_wrapRouter(router));
      await t.pumpAndSettle();

      final field = find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)');
      store.delayGate = Completer<void>();
      await t.enterText(field, 'Notes A');
      await t.pump(const Duration(milliseconds: 400));

      // Edit B while save A is still blocked on delayGate
      await t.enterText(field, 'Notes B');
      await t.pump();

      store.delayGate!.complete();
      store.delayGate = null;
      await t.pumpAndSettle();

      router.go(AppRoutes.accountantQueue);
      await t.pumpAndSettle();
      expect(find.text('Queue Screen'), findsOneWidget);
      final saved = await CounterDraftStore.loadAll('acct-nav-test');
      expect(saved.single.notes, 'Notes B');
      expect(t.takeException(), isNull);
    });
  });
}
