import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

import 'support/native_sqlite.dart';

void main() {
  test(
    'restore a closed Drift database with a pending order and all lines',
    () async {
      useTestSqlite();
      final folder = await Directory.systemTemp.createTemp('jp-offline-test-');
      addTearDown(() => folder.delete(recursive: true));
      final original = File('${folder.path}/original.db');
      final db = AppDatabase(NativeDatabase(original));
      LocalDatabase.instance.db = db;
      late OfflineOrderBundle before;
      try {
        await OfflineRepository.saveOfflineOrder(
          localId: 'pending',
          customerId: 'sandbox',
          customerName: 'Sandbox',
          items: [
            for (final n in [1, 2])
              CartItem(
                variant: Variant(
                  id: 'v$n',
                  name: 'Pipe $n',
                  seriesId: 'test',
                  mrp: 123.45,
                  currentDiscountRate: 4.5,
                  createdAt: DateTime(2026),
                ),
                qty: n,
              ),
          ],
        );
        before = (await OfflineRepository.getPendingOrders()).single;
      } finally {
        await db.close();
      }
      final backup = await original.copy('${folder.path}/backup.db');
      final recovered = await backup.copy('${folder.path}/restored.db');
      final restored = AppDatabase(NativeDatabase(recovered));
      LocalDatabase.instance.db = restored;
      addTearDown(restored.close);
      final after = (await OfflineRepository.getPendingOrders()).single;
      expect(after.order, before.order);
      expect(after.order.pendingSync, isTrue);
      expect(after.order.remoteId, isNull);
      expect(after.items, hasLength(2));
      expect(after.items, unorderedEquals(before.items));
    },
  );
}
