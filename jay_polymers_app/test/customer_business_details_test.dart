import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/config/gst_states.dart';
import 'package:jay_polymers_app/features/customer/providers/customer_provider.dart';
import 'package:jay_polymers_app/features/customer/screens/customer_business_details_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  group('GstStates', () {
    test('validates GSTIN format and derives state code', () {
      expect(GstStates.isValidGstin('27ABCDE1234F1Z5'), isTrue);
      expect(GstStates.isValidGstin('27abcde1234f1z5'), isTrue);
      expect(GstStates.gstinStateCode('27ABCDE1234F1Z5'), '27');
      expect(GstStates.isValidGstin('99ABCDE1234F1Z5'), isFalse);
      expect(GstStates.isValidGstin('INVALID'), isFalse);
      expect(GstStates.isValidStateCode('27'), isTrue);
      expect(GstStates.isValidStateCode('99'), isFalse);
    });

    test('detects incomplete or conflicting dealer tax details', () {
      expect(
        GstStates.needsDealerTaxDetails(const Customer(id: 'c1', name: 'A')),
        isTrue,
      );
      expect(
        GstStates.needsDealerTaxDetails(
          const Customer(
            id: 'c1',
            name: 'A',
            gstRegistrationType: 'REGISTERED',
            gstin: '27ABCDE1234F1Z5',
            stateCode: '27',
          ),
        ),
        isFalse,
      );
      expect(
        GstStates.needsDealerTaxDetails(
          const Customer(
            id: 'c1',
            name: 'A',
            gstRegistrationType: 'REGISTERED',
            gstin: '27ABCDE1234F1Z5',
            stateCode: '24',
          ),
        ),
        isTrue,
      );
      expect(
        GstStates.needsDealerTaxDetails(
          const Customer(
            id: 'c1',
            name: 'A',
            gstRegistrationType: 'UNREGISTERED',
            stateCode: '27',
          ),
        ),
        isFalse,
      );
      expect(
        GstStates.needsDealerTaxDetails(
          const Customer(
            id: 'c1',
            name: 'A',
            gstRegistrationType: 'UNREGISTERED',
          ),
        ),
        isTrue,
      );
    });
  });

  group('describeCheckoutError', () {
    test('maps GST supply-state errors clearly', () {
      final both = describeCheckoutError(
        'PostgrestException(message: AMBIGUOUS_SUPPLY_STATE: Both seller and buyer state codes are missing)',
      );
      expect(both.openBusinessDetails, isTrue);
      expect(both.message, contains('Business Details'));
      expect(both.message, contains('Seller GSTIN'));

      final seller = describeCheckoutError(
        'AMBIGUOUS_SUPPLY_STATE: Seller state code is missing',
      );
      expect(seller.openBusinessDetails, isFalse);
      expect(seller.message, contains('Seller GSTIN'));

      final buyer = describeCheckoutError(
        'AMBIGUOUS_SUPPLY_STATE: Unregistered buyer requires explicit place-of-supply state_code',
      );
      expect(buyer.openBusinessDetails, isTrue);

      final quote = describeCheckoutError('QUOTE_CHANGED: refresh');
      expect(quote.message, contains('Price changed'));
      expect(quote.openBusinessDetails, isFalse);

      final generic = describeCheckoutError('network timeout');
      expect(generic.message, contains('[ORD-01]'));
      expect(generic.openBusinessDetails, isFalse);
    });
  });

  group('CustomerBusinessDetailsScreen', () {
    testWidgets('validates and saves GST Registered details', (tester) async {
      Map<String, dynamic>? saved;
      final dealer = const Customer(
        id: 'dealer-1',
        name: 'Jay Trading Co',
        gstRegistrationType: 'UNKNOWN',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentCustomerProvider.overrideWith((ref) async => dealer),
            saveDealerBusinessDetailsProvider.overrideWithValue(
              ({
                required customerId,
                required gstRegistrationType,
                gstin,
                stateCode,
                address,
                phone,
              }) async {
                saved = {
                  'customerId': customerId,
                  'gstRegistrationType': gstRegistrationType,
                  'gstin': gstin,
                  'stateCode': stateCode,
                  'address': address,
                  'phone': phone,
                };
                return saved!;
              },
            ),
          ],
          child: const MaterialApp(home: CustomerBusinessDetailsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Complete your GST registration'),
        findsOneWidget,
      );

      // Invalid GSTIN is blocked locally without calling save.
      await tester.enterText(find.byType(TextField).first, 'BADGSTIN');
      final saveBtn = find.text('Save Business Details');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pump();
      expect(saved, isNull);
      expect(find.textContaining('valid 15-character GSTIN'), findsOneWidget);

      // Valid GSTIN derives state code and calls save.
      await tester.enterText(
        find.byType(TextField).first,
        '27abcde1234f1z5',
      );
      await tester.enterText(find.byType(TextField).at(1), '9876543210');
      await tester.enterText(find.byType(TextField).at(2), 'Pune, MH');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(saved, {
        'customerId': 'dealer-1',
        'gstRegistrationType': 'REGISTERED',
        'gstin': '27ABCDE1234F1Z5',
        'stateCode': '27',
        'address': 'Pune, MH',
        'phone': '9876543210',
      });
    });

    testWidgets('saves Unregistered dealer with explicit state code',
        (tester) async {
      Map<String, dynamic>? saved;
      final dealer = const Customer(
        id: 'dealer-2',
        name: 'Unregistered Shop',
        gstRegistrationType: 'UNKNOWN',
      );

      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentCustomerProvider.overrideWith((ref) async => dealer),
            saveDealerBusinessDetailsProvider.overrideWithValue(
              ({
                required customerId,
                required gstRegistrationType,
                gstin,
                stateCode,
                address,
                phone,
              }) async {
                saved = {
                  'customerId': customerId,
                  'gstRegistrationType': gstRegistrationType,
                  'gstin': gstin,
                  'stateCode': stateCode,
                };
                return saved!;
              },
            ),
          ],
          child: const MaterialApp(home: CustomerBusinessDetailsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Unregistered'));
      await tester.pumpAndSettle();

      // Saving without state is blocked locally.
      final saveBtn = find.text('Save Business Details');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pump();
      expect(saved, isNull);
      expect(find.textContaining('Select your state'), findsOneWidget);

      final dropdown = find.byType(DropdownButtonFormField<String>);
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      final maharashtra = find.text('27 — Maharashtra');
      await tester.scrollUntilVisible(
        maharashtra,
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(maharashtra.last);
      await tester.pumpAndSettle();
      await tester.tap(maharashtra.last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(saved, {
        'customerId': 'dealer-2',
        'gstRegistrationType': 'UNREGISTERED',
        'gstin': null,
        'stateCode': '27',
      });
    });

    testWidgets('shows complete banner when GSTIN is already configured',
        (tester) async {
      const dealer = Customer(
        id: 'dealer-3',
        name: 'Complete Dealer',
        gstRegistrationType: 'REGISTERED',
        gstin: '27ABCDE1234F1Z5',
        stateCode: '27',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentCustomerProvider.overrideWith((ref) async => dealer),
          ],
          child: const MaterialApp(home: CustomerBusinessDetailsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('details are complete for ordering'),
        findsOneWidget,
      );
    });

    testWidgets('shows missing-migration error instead of bad GSTIN for PGRST202',
        (tester) async {
      const dealer = Customer(
        id: 'dealer-4',
        name: 'Unmigrated Server Test',
        gstRegistrationType: 'UNKNOWN',
      );
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentCustomerProvider.overrideWith((ref) async => dealer),
            saveDealerBusinessDetailsProvider.overrideWithValue(
              ({
                required customerId,
                required gstRegistrationType,
                gstin,
                stateCode,
                address,
                phone,
              }) async {
                throw Exception(
                  'PostgrestException(message: Could not find the function public.update_my_dealer_business_details(p_address, p_customer_id, p_gst_registration_type, p_gstin, p_phone, p_state_code) in the schema cache, code: PGRST202)',
                );
              },
            ),
          ],
          child: const MaterialApp(home: CustomerBusinessDetailsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, '27ABCDE1234F1Z5');
      final saveBtn = find.text('Save Business Details');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(find.textContaining('046_dealer_business_details.sql'), findsOneWidget);
      expect(find.textContaining('Could not save GSTIN'), findsNothing);
    });
  });
}
