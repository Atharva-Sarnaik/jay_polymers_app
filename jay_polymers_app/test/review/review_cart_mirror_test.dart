import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String uid;
  _TestAuth(this.uid);
  @override
  AuthState build() => AuthState(
        user: sb.User(
          id: uid,
          appMetadata: const {'app_role': 'employee'},
          userMetadata: const {},
          aud: 'authenticated',
          createdAt: '',
        ),
        role: AppRole.employee,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;
  const dealerA = Customer(id: 'dealer-A', name: 'Dealer A');
  final pipe = Variant(
    id: 'pipe',
    seriesId: 's',
    name: 'Pipe',
    mrp: 100,
    gstRatePct: 18,
    tallyUnit: 'Nos',
    createdAt: DateTime(2026),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_review_n05_');
    dbFile = File('${tempDir.path}/review_n05.sqlite');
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

  test('Control: normal cart write persists to both SharedPreferences and SQLite', () async {
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
    ]);
    addTearDown(c.dispose);
    final sub = c.listen(cartProvider, (_, __) {});
    addTearDown(sub.close);

    await Future<void>.delayed(const Duration(milliseconds: 80));
    c.read(cartProvider.notifier).setVariantQty(pipe, 2);
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final dbRow = await OfflineRepository.readScopedCartFromDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-A',
    );
    expect(dbRow, isNotNull);
    final items = jsonDecode(dbRow!['items_json'] as String) as List;
    expect(items.single['qty'], 2);
  });

  test('N05: cart recovery restores intact SQLite cart when SharedPreferences is missing', () async {
    final itemsJson = jsonEncode([
      {
        'id': pipe.id,
        'series_id': pipe.seriesId,
        'name': pipe.name,
        'mrp': pipe.mrp,
        'std_pkg_qty': pipe.stdPkgQty,
        'box_pkg_qty': pipe.boxPkgQty,
        'hsn_code': pipe.hsnCode,
        'gst_rate_pct': pipe.gstRatePct,
        'tally_unit': pipe.tallyUnit,
        'current_discount_rate': pipe.currentDiscountRate,
        'created_at': pipe.createdAt.toIso8601String(),
        'qty': 2,
        'line_id': 'line-1',
      }
    ]);
    await OfflineRepository.saveScopedCartToDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-A',
      revision: 'rev-1',
      itemsJson: itemsJson,
      pendingDraftId: 'draft-1',
    );

    SharedPreferences.setMockInitialValues({});
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
    ]);
    addTearDown(c.dispose);
    final sub = c.listen(cartProvider, (_, __) {});
    addTearDown(sub.close);

    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(
      c.read(cartProvider.notifier).qtyFor('pipe'),
      2,
      reason: 'N05: intact SQLite scoped cart must be restored when SharedPreferences is missing',
    );
  });

  test('N06: submitted quantities are removed from SQLite scoped cart after cleanup', () async {
    final c = ProviderContainer(overrides: [
      authProvider.overrideWith(() => _TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref) => dealerA),
    ]);
    addTearDown(c.dispose);
    final sub = c.listen(cartProvider, (_, __) {});
    addTearDown(sub.close);

    await Future<void>.delayed(const Duration(milliseconds: 80));
    c.read(cartProvider.notifier).setVariantQty(pipe, 2);
    await Future<void>.delayed(const Duration(milliseconds: 120));

    final op = c.read(cartProvider.notifier).beginCheckoutOperation();
    await c.read(cartProvider.notifier).clearSubmittedBasketFromSnapshot(op.snapshot);
    await Future<void>.delayed(const Duration(milliseconds: 120));

    expect(c.read(cartProvider.notifier).qtyFor('pipe'), 0);
    final dbRow = await OfflineRepository.readScopedCartFromDb(
      ownerUserId: 'user-A',
      scopeId: 'dealer-A',
    );
    expect(
      dbRow,
      isNull,
      reason: 'N06: SQLite scoped cart must not retain submitted quantities after successful cleanup',
    );
  });
}
