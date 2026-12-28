import 'dart:async';

import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sq;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
import 'package:jay_polymers_app/features/rep/providers/cart_provider.dart';
import 'package:jay_polymers_app/core/providers/connectivity_provider.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

class _TestAuth extends AuthNotifier {
  final String? uid;
  _TestAuth(this.uid);
  @override
  AuthState build() => uid == null
      ? const AuthState()
      : AuthState(
          user: sb.User(
            id: uid!,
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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('jay_p4_sqlite_');
    dbFile = File('${tempDir.path}/test_offline.sqlite');
  });

  tearDown(() async {
    try {
      await LocalDatabase.instance.db.close();
    } catch (_) {}
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });


  final pipe = Variant(id: 'pipe', seriesId:'s', name: 'Pipe', mrp:100, createdAt:DateTime(2026));
  for (final which in ['valid','no-actor','no-dealer','wrong-request','wrong-notes','inconsistent-count']) {
    test('Lost response, then lookup with $which receipt', () async {
      LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
      await OfflineRepository.saveOfflineOrder(
        localId:'draft-A', customerId:'dealer-A', customerName:'Dealer A',
        ownerUserId:'user-A', notes:'Monday', items:[CartItem(variant:pipe, qty:2)]);
      await OfflineRepository.markOrderAwaitingConfirmation('draft-A', TimeoutException('lost reply'));
      await LocalDatabase.instance.db.close();
      LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
      var lookups=0;
      var sends=0;
      final c=ProviderContainer(overrides:[
        authProvider.overrideWith(()=>_TestAuth('user-A')),
        isOnlineProvider.overrideWithValue(true),
        syncLookupReceiptFnProvider.overrideWithValue(({required customerId,required localDraftId}) async {
          lookups++;
          return OrderReceiptLookupResult.fromRpc({
            'found':true, 'order_id':'remote-A',
            'local_draft_id':which=='wrong-request'?'draft-B':'draft-A',
            'customer_id':which=='no-dealer'?null:'dealer-A',
            'submitted_by_user_id':which=='no-actor'?null:'user-A',
            'notes':which=='wrong-notes'?'Tuesday':'Monday',
            'items':[{'variant_id':'pipe','qty':2}],
            'line_count':which=='inconsistent-count'?2:1,
          });
        }),
        syncSubmitFnProvider.overrideWithValue(({required customerId, required items, required localDraftId,notes,clientCreatedAt,expectedPayablePaise}) async {
          sends++;
          throw StateError('A lookup match or mismatch must not submit a second order');
        }),
      ]);
      addTearDown(c.dispose);
      final count=await c.read(syncServiceProvider).syncPendingOrders(ignoreRetryDelay:true);
      final pending=await OfflineRepository.getPendingOrders(ownerUserId:'user-A');
      expect([lookups,sends],[1,0]);
      if(which=='valid'){
        expect([count,pending.length],[1,0]);
      } else {
        expect([count,pending.length],[0,1], reason:'Unverified receipt must not clear the local queue');
        expect(pending.single.items.single.qty,2);
        expect(pending.single.order.syncState,OfflineSyncStates.needsReview);
      }
    });
  }
  test('A v1 backup retains the committed WAL row after an unclean exit', () async {
    final raw=sq.sqlite3.open(dbFile.path);
    try {
      raw.execute('PRAGMA journal_mode=WAL');
      raw.execute('PRAGMA wal_autocheckpoint=0');
      raw.execute('PRAGMA user_version = 1');
      raw.execute('CREATE TABLE pending (id INTEGER PRIMARY KEY)');
      raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      raw.execute('INSERT INTO pending(id) VALUES(7)');
      expect(raw.select('SELECT COUNT(*) AS n FROM pending').single['n'],1);
      // Keep the connection open so SQLite cannot checkpoint on close.
      final backup=await LocalDatabase.createPreUpgradeBackup(dbFile);
      final read=sq.sqlite3.open(backup!.path);
      try {
        expect(read.select('SELECT COUNT(*) AS n FROM pending').single['n'],1,
            reason:'A committed row in the write-ahead log must survive in the recovery copy');
      } finally {read.dispose();}
    } finally {raw.dispose();}
  });

  test('Changing the active rep dealer cannot show the previous basket', () async {
    const a=Customer(id:'dealer-A',name:'Dealer A');
    const b=Customer(id:'dealer-B',name:'Dealer B');
    LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
    final c=ProviderContainer(overrides:[
      authProvider.overrideWith(()=>_TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref)=>a),
    ]);
    addTearDown(c.dispose);
    final sub=c.listen(cartProvider,(_,_) {});
    addTearDown(sub.close);
    await Future<void>.delayed(const Duration(milliseconds:100));
    c.read(cartProvider.notifier).setVariantQty(pipe,2);
    await Future<void>.delayed(const Duration(milliseconds:100));
    c.read(activeCustomerProvider.notifier).state=b;
    await Future<void>.delayed(const Duration(milliseconds:100));
    final bQty=c.read(cartProvider.notifier).qtyFor('pipe');
    c.read(activeCustomerProvider.notifier).state=a;
    await Future<void>.delayed(const Duration(milliseconds:100));
    expect([bQty,c.read(cartProvider.notifier).qtyFor('pipe')],[0,2]);
  });
  test('Pending count refreshes on queue and confirmation without rebuilding stream', () async {
    LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
    final counts=<int>[];
    final subscription=OfflineRepository.watchPendingSyncCount(ownerUserId:'user-A').distinct().listen(counts.add);
    try {
      await Future<void>.delayed(const Duration(milliseconds:150));
      expect(counts,[0]);
      await OfflineRepository.saveOfflineOrder(localId:'order-A',customerId:'dealer-A',customerName:'A',
          ownerUserId:'user-A',items:[CartItem(variant:pipe,qty:2)]);
      await Future<void>.delayed(const Duration(milliseconds:150));
      expect((await OfflineRepository.getPendingOrders(ownerUserId:'user-A')).length,1);
      await OfflineRepository.markOrderConfirmed('order-A','remote-A');
      await Future<void>.delayed(const Duration(milliseconds:150));
      expect(counts,[0,1,0]);
    } finally {await subscription.cancel();}
  });
  test('Cold startup already online with a qualified active user drains its queue', () async {
    LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
    await OfflineRepository.saveOfflineOrder(localId:'order-A',customerId:'dealer-A',customerName:'A',
          ownerUserId:'user-A',items:[CartItem(variant:pipe,qty:2)]);
    var sends=0;
    final c=ProviderContainer(overrides:[
      authProvider.overrideWith(()=>_TestAuth('user-A')),
      isOnlineProvider.overrideWithValue(true),
      syncLookupReceiptFnProvider.overrideWithValue(({required customerId,required localDraftId}) async =>
        const OrderReceiptLookupResult(found:false)),
      syncSubmitFnProvider.overrideWithValue(({required customerId, required items, required localDraftId,notes,clientCreatedAt,expectedPayablePaise}) async {
        sends++;
        return OrderSubmissionResult.fromRpc({'order_id':'remote-A','customer_id':customerId,
          'local_draft_id':localDraftId,'submitted_by_user_id':'user-A','deduplicated':false,
          'items':items.map((e)=>e.toJson()).toList(),'line_count':1});
      }),
    ]);
    addTearDown(c.dispose);
    c.read(authProvider);
    c.read(isOnlineProvider);
    c.read(syncAutoTriggerProvider);
    await Future<void>.delayed(const Duration(milliseconds:500));
    final pending=await OfflineRepository.getPendingOrders(ownerUserId:'user-A');
    expect([sends,pending.length],[1,0]);
  });
}
