// Fixture app for a disposable emulator only. It never initializes Supabase,
// connectivity, sync or Tally. The normal application has no route to it.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const target = AppConfig.target;
  if (!Platform.isAndroid ||
      !kDebugMode ||
      target.error != null ||
      target.environment != 'local' ||
      target.url != 'http://127.0.0.1:54321' ||
      target.clientKey != 'sb_publishable_synthetic_test_only') {
    throw StateError('Upgrade fixture requires the Android local test build.');
  }
  final prefs = await SharedPreferences.getInstance();
  await LocalDatabase.instance.init();
  final db = LocalDatabase.instance.db;
  final container = ProviderContainer();
  try {
    if (prefs.containsKey(target.cartKey) ||
        (await db.select(db.localOrders).get()).isNotEmpty ||
        (await db.select(db.localOrderLineItems).get()).isNotEmpty) {
      throw StateError('Use an empty test installation.');
    }
    final items = [
      for (final n in [1, 2])
        CartItem(
          variant: Variant(
            id: 'fixture-$n',
            name: 'Synthetic pipe $n',
            seriesId: 'test',
            mrp: 123.45,
            currentDiscountRate: 4.5,
            createdAt: DateTime(2026),
          ),
          qty: n,
        ),
    ];
    await OfflineRepository.saveOfflineOrder(
      localId: 'phase0-pending',
      customerId: 'synthetic',
      customerName: 'Synthetic dealer',
      items: items,
    );
    container.read(cartProvider.notifier).setVariantQty(items.last.variant, 2);
    for (var i = 0; i < 50 && !prefs.containsKey(target.cartKey); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!prefs.containsKey(target.cartKey)) {
      throw StateError('Cart not persisted');
    }
  } finally {
    container.dispose();
    await db.close();
  }
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('Synthetic order and cart saved')),
    ),
  );
}
