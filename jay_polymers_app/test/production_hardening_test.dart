import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/order_submission_service.dart';
import 'package:jay_polymers_app/features/admin/screens/kpi_dashboard_screen.dart';
import 'package:jay_polymers_app/shared/models/models.dart';
import 'package:jay_polymers_app/shared/widgets/catalog_helpers.dart';

void main() {
  group('OrderSubmissionService', () {
    test('encodeItems maps payloads to server RPC format', () {
      final encoded = OrderSubmissionService.encodeItems(const [
        OrderLinePayload(variantId: 'var-1', qty: 10),
        OrderLinePayload(variantId: 'var-2', qty: 25),
      ]);
      expect(encoded, [
        {'variant_id': 'var-1', 'qty': 10},
        {'variant_id': 'var-2', 'qty': 25},
      ]);
    });

    test('OrderSubmissionResult.fromRpc parses deduplicated flag safely', () {
      final res = OrderSubmissionResult.fromRpc({
        'order_id': 'ord-123',
        'deduplicated': true,
      });
      expect(res.orderId, 'ord-123');
      expect(res.deduplicated, isTrue);
    });
  });

  group('SQL KPI & Order join models', () {
    test('KpiSummary.fromRpcJson parses server summary and recent_orders', () {
      final summary = KpiSummary.fromRpcJson({
        'pending_orders': 12,
        'submitted_count': 5,
        'chit_count': 4,
        'discounted_count': 3,
        'invoiced_orders': 8,
        'unpaid_invoices': 2,
        'active_customers': 45,
        'pending_approvals': 1,
        'total_invoiced_revenue': 152400.5,
        'recent_orders': [
          {
            'id': 'ord-99',
            'customer_name': 'Shree Pipe Traders',
            'status': 'SUBMITTED',
            'payment_status': 'UNPAID',
            'item_count': 18,
            'amount': 4200,
            'created_at': '2026-12-13T10:00:00Z',
          },
        ],
      });

      expect(summary.totalPipelineOrders, 20);
      expect(summary.totalInvoicedRevenue, 152400.5);
      expect(summary.recentOrders.length, 1);
      expect(summary.recentOrders.first.customerName, 'Shree Pipe Traders');
      expect(summary.recentOrders.first.itemCount, 18);
    });

    test('Order.fromJson parses joined customerName and employeeName without N+1 queries', () {
      final order = Order.fromJson({
        'id': 'ord-1',
        'customer_id': 'cust-1',
        'employee_id': 'emp-1',
        'status': 'SUBMITTED',
        'created_at': '2026-12-13T10:00:00Z',
        'updated_at': '2026-12-13T10:00:00Z',
        'customers': {'name': 'Kisan Agencies'},
        'profiles': {'full_name': 'Rohan Rep'},
      });

      expect(order.customerName, 'Kisan Agencies');
      expect(order.employeeName, 'Rohan Rep');
    });
  });

  group('CatalogBulkActionBar', () {
    testWidgets('shows count, Select All, and Archive callback triggers cleanly', (tester) async {
      bool deleted = false;
      bool selectedAll = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CatalogBulkActionBar(
              selectedCount: 2,
              totalCount: 5,
              busy: false,
              onSelectAll: () => selectedAll = true,
              onClearSelection: () {},
              onCancel: () {},
              onDeleteSelected: () => deleted = true,
            ),
          ),
        ),
      );

      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Select All (5)'), findsOneWidget);
      await tester.tap(find.text('Select All (5)'));
      expect(selectedAll, isTrue);
      await tester.tap(find.text('Archive (2)'));
      expect(deleted, isTrue);
    });
  });
}
