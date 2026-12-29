import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/pricing/money_engine.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/core/supabase/pages.dart';

void main() {
  test(
    'refresh of dealer A leaves dealer B scope intact and does not refresh prices',
    () async {
      for (final owner in ['A', 'B']) {
        await OfflineRepository.cacheCustomers(
          ownerUserId: owner,
          customers: [Customer(id: owner, name: owner)],
        );
      }
      await OfflineRepository.cacheCustomers(ownerUserId: 'A', customers: []);
      expect(
        (await OfflineRepository.getCachedCustomers(
          ownerUserId: 'B',
        )).single.id,
        'B',
      );
      await OfflineRepository.cacheBrands([], ownerUserId: 'B');
      expect(
        await OfflineRepository.isCacheFresh(
          ownerUserId: 'B',
          resource: 'variants:series',
        ),
        false,
      );
    },
  );
  test('short API pages with ties still return the complete list', () async {
    final rows = await collectPages(
      (id) async => id == 'c'
          ? []
          : [
              {
                'id': id == null
                    ? 'a'
                    : id == 'a'
                    ? 'b'
                    : 'c',
                'name': 'same',
              },
            ],
      sortBy: 'name',
    );
    expect(rows.map((r) => r['id']), ['a', 'b', 'c']);
    await expectLater(
      collectPages(
        (_) async => [
          {'id': 'a'},
        ],
      ),
      throwsStateError,
    );
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    LocalDatabase.instance.db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await LocalDatabase.instance.db.close();
  });
  test('refreshed empty assignment list removes prior dealer', () async {
    await OfflineRepository.cacheCustomers(
      ownerUserId: 'A',
      customers: const [Customer(id: 'd1', name: 'Dealer')],
    );
    await OfflineRepository.cacheCustomers(
      ownerUserId: 'A',
      customers: const [],
    );
    final rows = await OfflineRepository.getCachedCustomers(ownerUserId: 'A');
    expect(rows.length, 0);
  });
  test('retired product removed by empty active series refresh', () async {
    final v = Variant(
      id: 'v1',
      seriesId: 's1',
      name: 'Pipe',
      mrp: 100,
      createdAt: DateTime(2026),
    );
    await OfflineRepository.cacheVariants(
      [v],
      seriesId: 's1',
      ownerUserId: 'A',
    );
    await OfflineRepository.cacheVariants([], seriesId: 's1', ownerUserId: 'A');
    await OfflineRepository.cacheBrands([], ownerUserId: 'A');
    expect(
      await OfflineRepository.isCacheFresh(
        ownerUserId: 'A',
        resource: 'brands',
        maxAge: OfflineRepository.defaultOfflineAccessWindow,
      ),
      true,
    );
    expect((await OfflineRepository.getCachedVariants('s1')).length, 0);
  });
  test('customer projection computes actual 12 percent product payable', () {
    final v = Variant.fromJson({
      'id': 'v',
      'series_id': 's',
      'name': 'Pipe',
      'mrp': 100,
      'gst_rate_pct': 12,
      'std_pkg_qty': 1,
      'box_pkg_qty': 1,
      'created_at': '2026-01-01T00:00:00Z',
      'current_discount_rate': 0,
      'is_active': true,
    });
    final q = MoneyEngine.computeQuote(
      lines: [
        MoneyLineInput(
          variantId: v.id,
          qty: 1,
          mrp: v.mrp,
          stdDiscountPct: v.currentDiscountRate,
          gstRatePct: v.gstRatePct,
        ),
      ],
    );
    expect(q.payablePaise, 11200);
  });
}
