import 'dart:async';

import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:jay_polymers_app/core/auth/auth_provider.dart';
import 'package:jay_polymers_app/core/db/local_database.dart';
import 'package:jay_polymers_app/core/db/offline_repository.dart';
import 'package:jay_polymers_app/core/db/sync_service.dart';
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
  for(final mode in ['valid','missing count','fractional count']){
    test('Initial offline submission receipt with $mode', () async {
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
          'items':items.map((e)=>e.toJson()).toList(),if(mode!='missing count') 'line_count': mode=='valid'?1:1.8, 'payable_paise':20000});
      }),
    ]);
    addTearDown(c.dispose);
    c.read(authProvider);
    c.read(isOnlineProvider);
    c.read(syncAutoTriggerProvider);
    await Future<void>.delayed(const Duration(milliseconds:500));
    final pending=await OfflineRepository.getPendingOrders(ownerUserId:'user-A');
    expect([sends,pending.length],[1,mode=='valid'?0:1],
      reason:'Only a complete receipt with a valid line count can acknowledge a draft');
    });
  }
}
