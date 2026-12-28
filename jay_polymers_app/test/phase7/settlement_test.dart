import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/tally/tally_client.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/core/tally/tally_payment_sync.dart';
import 'package:jay_polymers_app/features/accountant/screens/settlement_actions.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  test(
    'Only timestamps carrying a time zone can establish stock freshness',
    () {
      expect(TallyStockBalance.parseSourceTime(null), isNull);
      expect(TallyStockBalance.parseSourceTime('2026-07-01T11:30:00'), isNull);
      expect(
        TallyStockBalance.parseSourceTime('2026-07-01T11:30:00+05:30'),
        DateTime.utc(2026, 7, 1, 6),
      );
    },
  );
  test('Submission receipt retains the server stock warning', () {
    final result = OrderSubmissionResult.fromRpc({
      'order_id': '12345678-1111-1111-1111-111111111111',
      'items': [
        {'variant_id': 'v', 'qty': 1},
      ],
      'line_count': 1,
      'stock_notice': 'SHORT',
    });
    expect(result.stockNotice, 'SHORT');
  });
  const sale = {
    'bill': 'ORD-a',
    'party': 'Dealer',
    'balance': 1,
    'state': 'READY',
  };
  TallyPendingBill pending(
    double amount, {
    String party = 'Dealer',
    String bill = 'ORD-a',
  }) =>
      TallyPendingBill(billRef: bill, partyName: party, pendingAmount: amount);
  test('An empty or incomplete report cannot propose settlement', () {
    for (final bills in [
      <TallyPendingBill>[],
      [pending(0, party: 'Other')],
      [pending(0, bill: 'T-1')],
    ]) {
      final result = TallyPaymentSyncService.compare([sale], bills);
      expect(result.unknown, 1);
      expect(result.wouldMarkPaid, 0);
      expect(result.wouldMarkPartial, 0);
      expect(result.previewOnly, isTrue);
    }
  });
  test(
    'Compare previously paid bills, preserve a one-paise discrepancy and isolate legacy records',
    () {
      final result = TallyPaymentSyncService.compare(
        [
          sale,
          {...sale, 'bill': 'ORD-b', 'balance': 0},
          {...sale, 'bill': null},
          {...sale, 'state': 'REVIEW'},
        ],
        [pending(0), pending(0.01, bill: 'ORD-b')],
      );
      expect(result.checkedCount, 4);
      expect(result.discrepancies, 2);
      expect(result.unknown, 2);
      expect(result.markedPaid, 0);
      expect(
        TallyPaymentSyncService.compare([sale], [pending(.01)]).discrepancies,
        0,
      );
    },
  );
  test('Duplicate references and invalid amounts stop comparison', () {
    for (final rows in [
      [pending(1), pending(1, bill: 'ord-A')],
      [pending(double.nan)],
      [pending(-1)],
      [pending(1, party: '')],
    ]) {
      expect(
        () => TallyPaymentSyncService.compare([sale], rows),
        throwsFormatException,
      );
    }
  });
  test('Manual amounts are parsed as exact positive paise', () {
    expect(parseReceiptPaise('0.01'), 1);
    expect(parseReceiptPaise(' 1.2 '), 120);
    expect(parseReceiptPaise('3456.78'), 345678);
    for (final bad in ['0', '0.00', '-1', '12.345', '1e2', 'NaN', '1,23', '']) {
      expect(() => parseReceiptPaise(bad), throwsFormatException);
    }
  });
  Widget panel(String status, {String? stage, String sync = 'NOT_POSTED'}) =>
      MaterialApp(
        home: Scaffold(
          body: SettlementActions(
            order: Order(
              id: 'order',
              customerId: 'customer',
              status: status,
              invoiceStage: stage,
              tallySyncStatus: sync,
              invoiceNumber: stage == null ? null : 'INV-1',
              paidAmount: 1,
              outstandingPaise: 1,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026),
              lineItems: const [
                OrderLineItem(
                  id: 'line',
                  orderId: 'order',
                  variantId: 'v',
                  variantName: 'Pipe',
                  stockNotice: 'SHORT',
                  qty: 1,
                  mrpSnapshot: 1,
                ),
              ],
            ),
            refresh: () {},
          ),
        ),
      );
  testWidgets(
    'Pre-issue actions require a reason and closed orders cannot be cancelled again',
    (tester) async {
      await tester.pumpWidget(panel('SUBMITTED'));
      expect(find.textContaining('Stock short'), findsOneWidget);
      await tester.tap(find.text('Cancel order'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Required'), findsOneWidget);
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(panel('CANCELLED'));
      expect(find.text('Cancel order'), findsNothing);
    },
  );
  testWidgets(
    'Tally requires evidence, standalone shows linked reversal and no status picker',
    (tester) async {
      await tester.pumpWidget(
        panel('INVOICED', stage: 'READY', sync: 'POSTED'),
      );
      expect(find.text('Log provisional receipt'), findsOneWidget);
      expect(find.text('Review Tally allocations'), findsOneWidget);
      expect(find.text('Record dispatch'), findsOneWidget);
      expect(find.text('Cancel order'), findsNothing);
      expect(find.text('Reverse receipt'), findsNothing);
      expect(find.text('Outstanding ₹0.01'), findsOneWidget);
      await tester.pumpWidget(panel('INVOICED', stage: 'READY'));
      expect(find.text('Record receipt'), findsOneWidget);
      expect(find.text('Reverse receipt'), findsOneWidget);
      expect(find.text('Record credit note'), findsOneWidget);
      expect(find.byType(DropdownButton<String>), findsNothing);
    },
  );
}
