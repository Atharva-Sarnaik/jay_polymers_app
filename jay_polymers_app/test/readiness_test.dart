import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;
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
  test('allRows requests ascending key order across pages', () async {
    final dataset = [
      {'id': '00000000-0000-0000-0000-000000000003', 'name': 'Alpha'},
      {'id': '00000000-0000-0000-0000-000000000001', 'name': 'Gamma'},
      {'id': '00000000-0000-0000-0000-000000000002', 'name': 'Beta'},
    ];
    final seenOrders = <String?>[];
    final seenCursors = <String?>[];
    final httpClient = MockClient((req) async {
      final order = req.url.queryParameters['order'];
      final gtFilter = req.url.queryParameters['id'];
      seenOrders.add(order);
      seenCursors.add(gtFilter);

      var rows = List<Map<String, dynamic>>.from(dataset);
      if (gtFilter != null && gtFilter.startsWith('gt.')) {
        final cursor = gtFilter.substring(3);
        rows = rows.where((r) => (r['id'] as String).compareTo(cursor) > 0).toList();
      }
      final descending = order?.contains('.desc.') ?? false;
      rows.sort((a, b) {
        final cmp = (a['id'] as String).compareTo(b['id'] as String);
        return descending ? -cmp : cmp;
      });
      // Force multi-page fetching (2 rows on page 1, 1 on page 2, 0 on page 3).
      final page = rows.take(2).toList();
      return http.Response(
        jsonEncode(page),
        200,
        request: req,
        headers: {'content-type': 'application/json'},
      );
    });
    final client = PostgrestClient('https://example.invalid/rest/v1', httpClient: httpClient);
    final rows = await allRows(
      client.from('brands').select().isFilter('archived_at', null),
      sortBy: 'name',
    );
    expect(seenOrders, everyElement('id.asc.nullslast'));
    expect(seenCursors, [
      null,
      'gt.00000000-0000-0000-0000-000000000002',
      'gt.00000000-0000-0000-0000-000000000003',
    ]);
    expect(rows.map((r) => r['name']), ['Alpha', 'Beta', 'Gamma']);
  });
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
