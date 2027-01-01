import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/config/app_settings_provider.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:jay_polymers_app/features/accountant/screens/counter_billing_screen.dart';
import 'package:jay_polymers_app/features/admin/screens/tally_settings_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

class _FakeAuth extends AuthNotifier {
  @override
  AuthState build() => AuthState(
        user: sb.User(
          id: 'acct-demo',
          appMetadata: const {},
          userMetadata: const {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.accountant,
      );
}

class _FailingPrefsStore extends InMemorySharedPreferencesStore {
  _FailingPrefsStore(super.data) : super.withData();
  bool failWrites = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failWrites) return false;
    return super.setValue(valueType, key, value);
  }
}

Widget _wrap({
  required TallyConfig? tallyConfig,
  AppSettings settings = const AppSettings(id: 'test', companyName: 'Sandbox'),
}) =>
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        authProvider.overrideWith(_FakeAuth.new),
        tallyConfigProvider.overrideWith((ref) async => tallyConfig),
        appSettingsProvider.overrideWith((ref) async => settings),
      ],
      child: const MaterialApp(home: CounterBillingScreen()),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Fix #1: New Draft activates the new persisted draft and preserves original', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.binding.setSurfaceSize(const Size(1700, 1100));
    await t.pumpWidget(_wrap(tallyConfig: null));
    await t.pumpAndSettle();

    String header() => t.widget<Text>(find.textContaining('Draft ctr-')).data!;
    final oldHeader = header();

    await t.tap(find.text('New Draft'));
    await t.pumpAndSettle();

    final saved = await CounterDraftStore.loadAll('acct-demo');
    final activeId = await CounterDraftStore.loadActiveDraftId('acct-demo');
    expect(saved, hasLength(2));
    expect(header(), isNot(oldHeader));
    expect(header(), contains(activeId!.substring(0, 12)));
    expect(saved.any((d) => oldHeader.contains(d.draftId.substring(0, 12))), isTrue);
  });

  testWidgets('Fix #1: restart restores explicitly activated draft', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.binding.setSurfaceSize(const Size(1700, 1100));

    final a = CounterDraft.create(ownerUserId: 'acct-demo').withNotes('Draft A note');
    final b = CounterDraft.create(ownerUserId: 'acct-demo').withNotes('Draft B note');
    await CounterDraftStore.saveDraft(a);
    await CounterDraftStore.saveDraft(b);
    await CounterDraftStore.setActiveDraftId('acct-demo', a.draftId);
    // Simulate a late background save to draft B after A was activated!
    await CounterDraftStore.saveDraft(b.withNotes('Draft B late background save'));

    await t.pumpWidget(_wrap(tallyConfig: null));
    await t.pumpAndSettle();

    final header = t.widget<Text>(find.textContaining('Draft ctr-')).data!;
    expect(header, contains(a.draftId.substring(0, 12)));
    expect(find.text('Draft A note'), findsOneWidget);
  });

  testWidgets('Fix #3: failed notes save blocks New Draft and keeps notes + Retry Save Notes visible', (t) async {
    final store = _FailingPrefsStore({});
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();
    await t.binding.setSurfaceSize(const Size(1700, 1100));

    await t.pumpWidget(_wrap(tallyConfig: null));
    await t.pumpAndSettle();

    String header() => t.widget<Text>(find.textContaining('Draft ctr-')).data!;
    final originalHeader = header();

    await t.enterText(
      find.widgetWithText(TextField, 'Counter Notes / PO ref (optional)'),
      'Critical PO note',
    );
    await t.pump();

    // Fail storage write when trying to create New Draft.
    store.failWrites = true;
    await t.tap(find.text('New Draft'));
    await t.pumpAndSettle();

    expect(header(), originalHeader);
    expect(find.text('Critical PO note'), findsOneWidget);
    expect(find.text('Retry Save Notes'), findsOneWidget);
    expect(await CounterDraftStore.loadAll('acct-demo'), hasLength(1));

    // Restore storage and retry save -> now New Draft succeeds and preserves original note!
    store.failWrites = false;
    await t.tap(find.text('Retry Save Notes'));
    await t.pumpAndSettle();
    expect(find.text('Retry Save Notes'), findsNothing);

    await t.tap(find.text('New Draft'));
    await t.pumpAndSettle();
    expect(header(), isNot(originalHeader));
    final saved = await CounterDraftStore.loadAll('acct-demo');
    expect(saved, hasLength(2));
    expect(saved.any((d) => d.notes == 'Critical PO note'), isTrue);
  });

  testWidgets('Fix #4: invalid/maintenance/disabled configs block new checkout while valid standalone & recovery work', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.binding.setSurfaceSize(const Size(1700, 1100));

    // 1. Null / unconfigured
    await t.pumpWidget(_wrap(tallyConfig: null));
    await t.pumpAndSettle();
    expect(find.text('Configuration Unavailable'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);

    // 2. Maintenance mode
    await t.pumpWidget(_wrap(
      tallyConfig: const TallyConfig(
        id: 'cfg',
        host: 'http://127.0.0.1:19000',
        companyName: 'Sandbox Co',
        isEnabled: false,
        issuerMode: 'MAINTENANCE',
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text('Configuration Unavailable'), findsOneWidget);
    expect(find.textContaining('paused for maintenance'), findsOneWidget);

    // 3. Valid authorized STANDALONE mode shows explicit standalone label
    await t.pumpWidget(_wrap(
      tallyConfig: const TallyConfig(
        id: 'cfg',
        host: 'http://127.0.0.1:19000',
        companyName: '',
        isEnabled: false,
        issuerMode: 'STANDALONE',
        standaloneAuthorizedBy: 'admin-1',
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text('Create Order & Issue Standalone Invoice'), findsOneWidget);
    expect(find.text('Configuration Unavailable'), findsNothing);

    // 4. Existing submitted order remains recoverable even in MAINTENANCE mode!
    final submitted = CounterDraft.create(ownerUserId: 'acct-demo').copyWith(
      remoteOrderId: 'ord-existing-123456',
    );
    await CounterDraftStore.saveDraft(submitted);
    await CounterDraftStore.setActiveDraftId('acct-demo', submitted.draftId);
    await t.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        authProvider.overrideWith(_FakeAuth.new),
        tallyConfigProvider.overrideWith((ref) async => const TallyConfig(
              id: 'cfg',
              host: 'http://127.0.0.1:19000',
              companyName: 'Sandbox Co',
              isEnabled: false,
              issuerMode: 'MAINTENANCE',
            )),
        appSettingsProvider.overrideWith((ref) async => const AppSettings(id: 'test', companyName: 'Sandbox')),
      ],
      child: const MaterialApp(home: CounterBillingScreen()),
    ));
    await t.pumpAndSettle();
    expect(find.text('Resume Order & Invoice'), findsOneWidget);
  });
}
