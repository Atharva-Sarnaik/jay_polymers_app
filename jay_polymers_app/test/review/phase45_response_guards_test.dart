import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';

import 'package:jay_polymers_app/core/db/checkout_coordinator.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';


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
  for(final mode in ['explicit absence','missing found','null found']){
    test('Foreground checkout after $mode',()async{
      LocalDatabase.instance.db=AppDatabase(NativeDatabase(dbFile));
      final c=openCart();
      addTearDown(c.dispose);
      await Future<void>.delayed(const Duration(milliseconds:100));
      final cart=c.read(cartProvider.notifier);
      cart.setVariantQty(pipe,2);
      final op=cart.beginCheckoutOperation();
      await cart.ensurePendingDraftId(operation:op);
      {
        await OfflineRepository.persistOrderIdempotent(localId:op.localDraftId,customerId:dealer.id,
          customerName:dealer.name,items:op.items,ownerUserId:'user-A');
        final gen=await OfflineRepository.claimOrderForSyncWithGeneration(localId:op.localDraftId,
          ownerUserId:'user-A',leaseOwner:'old',leaseDuration:const Duration(seconds:-1));
        expect(gen,isNotNull);
        {
          await OfflineRepository.markOrderAwaitingConfirmation(op.localDraftId,StateError('reply lost'),
              expectedLeaseOwner:'old',expectedClaimGeneration:gen);
        }
      }
      var sends=0;
      await CheckoutCoordinator.execute(operation:cart.beginCheckoutOperation(),customer:dealer,
        settings:const AppSettings(id:'s'),isOnline:true,cartNotifier:cart,creditCheck:(_)async=>null,
        offlineSave:({required localId,required customerId,required customerName,required items,required ownerUserId})async=>fail('online'),
        lookupReceipt:({required customerId,required localDraftId}) async=> OrderReceiptLookupResult.fromRpc(<String,dynamic>{
          if(mode=='explicit absence')'found':false,
          if(mode=='null found')'found':null,
        }),
        onlineSubmit:({required customerId,required localDraftId,required items})async{
          sends++;
          return OrderSubmissionResult.fromRpc({'order_id':'remote','local_draft_id':localDraftId,
            'customer_id':customerId,'submitted_by_user_id':'user-A','line_count':1,'payable_paise':20000,
            'items':items.map((e)=>e.toJson()).toList()});
        });
      expect(sends,mode=='explicit absence'?1:0,reason:'Existing uncertain requests require receipt lookup before another attempt');
    });
  }

  for(final mode in ['verified','no company','other company']){
    test('Direct stock $mode',()async{
      try{
        final rows=await http.runWithClient(
          ()=>TallyClient.fetchStockSummary('http://127.0.0.1:19000','Test Co'),
          ()=>MockClient((r)async=>http.Response(
            '<ENVELOPE>'
            '${mode=="no company"?"":"<SVCURRENTCOMPANY>${mode=="verified"?"Test Co":"Other Co"}</SVCURRENTCOMPANY>"}'
            '<STOCKITEM NAME="Pipe"><BASEUNITS>Nos</BASEUNITS><CLOSINGBALANCE>37.25 Nos</CLOSINGBALANCE></STOCKITEM></ENVELOPE>',200)));
        if(mode=='verified'){expect(rows.single.closingQty,37.25);}
        else{expect(rows,isEmpty,reason:'Unverified company stock must not be usable');}
      }on TallyValidationException{if(mode=='verified')rethrow;}
    });
  }
}
