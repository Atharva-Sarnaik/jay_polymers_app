import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/tally/stock_auto_match.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

void main() {
  Variant v(int i, {String? linked, String? guid}) => Variant(
    id: 'v$i',
    name: 'Pipe   $i',
    seriesId: 's',
    mrp: 100,
    createdAt: DateTime(2026),
    tallyStockItemName: linked,
    tallyGuid: guid,
    hsnCode: '1234',
  );
  TallyStockItem stock(
    int i, {
    String? guid,
    String unit = 'Nos',
    String hsn = '1234',
  }) => TallyStockItem(
    name: 'PIPE $i',
    guid: guid ?? 'g$i',
    baseUnits: unit,
    hsnCode: hsn,
  );
  test('2315 variants against 2215 masters take 23 bounded writes', () async {
    final links = planStockLinks(
      List.generate(2315, (i) => v(i)),
      List.generate(2215, (i) => stock(i)),
    );
    expect(links.length, 2215);
    var calls = 0;
    expect(
      await saveStockLinks(links, (b) async {
        calls++;
        expect(b.length, lessThanOrEqualTo(100));
        return b.length;
      }, (_) {}),
      2215,
    );
    expect(calls, 23);
  });
  test('do not overwrite links, conflicting identities or ambiguous names', () {
    expect(
      planStockLinks(
        [
          v(0),
          v(0),
          v(1, linked: 'already'),
          v(2, guid: 'other'),
          v(3),
          v(4),
          v(5),
          v(6),
          v(7),
          v(8),
        ],
        [
          stock(0),
          stock(1),
          stock(2),
          stock(3, unit: 'Kg'),
          stock(4, hsn: '999'),
          stock(5),
          stock(5),
          stock(6, guid: 'same'),
          stock(7, guid: 'same'),
          stock(8, guid: ''),
        ],
      ),
      isEmpty,
    );
  });
  test(
    'an interrupted run reports only acknowledged links and stops',
    () async {
      var n = 0, calls = 0;
      await expectLater(
        saveStockLinks(List.generate(230, (_) => <String, dynamic>{}), (
          b,
        ) async {
          if (++calls == 2) throw StateError('offline');
          return 97;
        }, (x) => n = x),
        throwsStateError,
      );
      expect(n, 97);
      expect(calls, 2);
    },
  );
  test(
    'Supabase safe update rejection stops once and identifies migration 048',
    () async {
      const error = PostgrestException(
        message: 'UPDATE requires a WHERE clause',
        code: '21000',
      );
      var calls = 0;
      await expectLater(
        saveStockLinks(
          [
            {'id': 'a'},
            {'id': 'b'},
          ],
          (links) async {
            calls++;
            throw error;
          },
          (_) => fail('No save confirmed'),
        ),
        throwsA(same(error)),
      );
      expect(calls, 1);
      expect(stockMatchError(error), contains('048'));
      expect(
        stockMatchError(
          const PostgrestException(message: 'different error', code: '21000'),
        ),
        isNot(contains('048')),
      );
    },
  );
  test('migration guidance does not expose database details', () {
    final msg = stockMatchError(
      const PostgrestException(message: 'secret row', code: 'PGRST202'),
    );
    expect(msg, contains('047'));
    expect(msg, isNot(contains('secret row')));
  });
}
