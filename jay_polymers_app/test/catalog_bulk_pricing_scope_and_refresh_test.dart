import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/catalog_category_commands.dart';
import 'package:jay_polymers_app/features/accountant/providers/counter_draft_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _ThrowOnWriteStore extends InMemorySharedPreferencesStore {
  _ThrowOnWriteStore(super.data) : super.withData();
  bool throwNow = false;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (throwNow) {
      throw Exception('Simulated disk full exception');
    }
    return super.setValue(valueType, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('CounterDraftStore rolls back optimistic cache when setString throws', () async {
    final store = _ThrowOnWriteStore({});
    SharedPreferencesStorePlatform.instance = store;
    SharedPreferences.resetStatic();

    final seeded = CounterDraft.create(ownerUserId: 'acct-throw')
        .withNotes('Original saved note');
    await CounterDraftStore.saveDraft(seeded);
    await CounterDraftStore.setActiveDraftId('acct-throw', seeded.draftId);

    store.throwNow = true;
    await expectLater(
      CounterDraftStore.saveDraft(seeded.withNotes('Should rollback')),
      throwsA(isA<Exception>()),
    );

    final after = await CounterDraftStore.loadAll('acct-throw');
    expect(after.single.notes, 'Original saved note');
  });

  test('CatalogMoveResult captures source/dest IDs cleanly', () {
    const res = CatalogMoveResult(
      movedVariantIds: ['v1', 'v2'],
      sourceBrandId: 'b1',
      sourceSeriesId: 's1',
      targetBrandId: 'b2',
      targetSeriesId: 's2',
      movedCount: 2,
      catalogRevision: 42,
    );
    expect(res.movedVariantIds, ['v1', 'v2']);
    expect(res.targetBrandId, 'b2');
    expect(res.movedCount, 2);
  });

  test('describeMoveError & describeCategoryError map critical server errors cleanly', () {
    expect(
      describeCategoryError('PostgrestException: 42501 Forbidden: active admin required'),
      contains('active Admin'),
    );
    expect(
      describeMoveError('COPY_RETIRED'),
      contains('retired'),
    );
    expect(
      describeCategoryError('CROSS_BRAND_CATEGORY'),
      contains('different brand'),
    );
  });
}
