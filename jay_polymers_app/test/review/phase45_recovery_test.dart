import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:jay_polymers_app/core/db/checkout_coordinator.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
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
  const dealer = Customer(id:'dealer-A',name:'A');
  ProviderContainer openCart(){
    final c=ProviderContainer(overrides:[
      authProvider.overrideWith(()=>_TestAuth('user-A')),
      activeCustomerProvider.overrideWith((ref)=>dealer),
    ]);
    c.listen(cartProvider,(_,_) {});
    return c;
  }
  Future<int> dbQty() async {
    final row=await OfflineRepository.readScopedCartFromDb(ownerUserId:'user-A',scopeId:'dealer-A');
    if(row==null)return 0;
    final items=jsonDecode(row['items_json'] as String) as List;
    return items.isEmpty?0:items.single['qty'] as int;
  }

  for(final mode in ['normal','failed mirror','missing mirror']){
    test('Restart after editing a pending basket with $mode',() async{
      LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
      final original=SharedPreferencesStorePlatform.instance;
      SharedPreferences.resetStatic();
      final store=_FailMirror();
      SharedPreferencesStorePlatform.instance=store;
      addTearDown((){SharedPreferences.resetStatic();SharedPreferencesStorePlatform.instance=original;});
      final c=openCart();
      await Future<void>.delayed(const Duration(milliseconds:100));
      final cart=c.read(cartProvider.notifier);
      cart.setVariantQty(pipe,2);
      final orig=cart.beginCheckoutOperation();
      await cart.ensurePendingDraftId(operation:orig);
      expect(await dbQty(),2);
      store.fail=mode=='failed mirror';
      cart.setVariantQty(pipe,6);
      for(int i=0;i<60 && await dbQty()!=6;i++) {await Future<void>.delayed(const Duration(milliseconds:20));}
      await Future<void>.delayed(const Duration(milliseconds:100));
      expect(await dbQty(),6);
      expect(store.didFail,store.fail);
      c.dispose();
      SharedPreferences.resetStatic();
      if(mode=='missing mirror') SharedPreferences.setMockInitialValues({});
      await LocalDatabase.instance.db.close();
      LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
      final next=openCart();
      addTearDown(next.dispose);
      await Future<void>.delayed(const Duration(milliseconds:150));
      final restored=next.read(cartProvider.notifier);
      expect(restored.qtyFor('pipe'),6,reason:'SQLite has the new six-unit basket');
      expect(restored.beginCheckoutOperation().localDraftId,isNot(orig.localDraftId),
        reason:'An edited basket must not reuse the two-unit submission identity');
    });
  }
  for(final mode in ['fresh','uncertain','expired']){
    test('Foreground checkout after $mode',()async{
      LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
      final c=openCart();
      addTearDown(c.dispose);
      await Future<void>.delayed(const Duration(milliseconds:100));
      final cart=c.read(cartProvider.notifier);
      cart.setVariantQty(pipe,2);
      final op=cart.beginCheckoutOperation();
      await cart.ensurePendingDraftId(operation:op);
      if(mode!='fresh'){
        await OfflineRepository.persistOrderIdempotent(localId:op.localDraftId,customerId:dealer.id,
          customerName:dealer.name,items:op.items,ownerUserId:'user-A');
        final gen=await OfflineRepository.claimOrderForSyncWithGeneration(localId:op.localDraftId,
          ownerUserId:'user-A',leaseOwner:'old',leaseDuration:const Duration(seconds:-1));
        expect(gen,isNotNull);
        if(mode=='uncertain'){
          await OfflineRepository.markOrderAwaitingConfirmation(op.localDraftId,StateError('reply lost'),
              expectedLeaseOwner:'old',expectedClaimGeneration:gen);
        }
      }
      var sends=0;
      await CheckoutCoordinator.execute(operation:cart.beginCheckoutOperation(),customer:dealer,
        settings:const AppSettings(id:'s'),isOnline:true,cartNotifier:cart,creditCheck:(_)async=>null,
        offlineSave:({required localId,required customerId,required customerName,required items,required ownerUserId})async=>fail('online'),
        onlineSubmit:({required customerId,required localDraftId,required items})async{
          sends++;
          return OrderSubmissionResult.fromRpc({'order_id':'remote','local_draft_id':localDraftId,
            'customer_id':customerId,'submitted_by_user_id':'user-A','line_count':1,'payable_paise':20000,
            'items':items.map((e)=>e.toJson()).toList()});
        });
      expect(sends,mode=='fresh'?1:0,reason:'Existing uncertain requests require receipt lookup before another attempt');
    });
  }
}
class _FailMirror extends InMemorySharedPreferencesStore{
  _FailMirror():super.withData({});
  bool fail=false,didFail=false;
  @override
  Future<bool> setValue(String type,String key,Object value)async{
    if(fail && value is String && value.startsWith('[')){didFail=true;return false;}
    return super.setValue(type,key,value);
  }
}
