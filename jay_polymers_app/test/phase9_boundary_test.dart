import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('feature widgets cannot write tables or issue invoices directly', () {
    final mutations = RegExp(
      r"""\.from\s*\(\s*['"][a-z_]+['"]\s*\)\s*\.(insert|update|delete|upsert)\s*\(|\.rpc\s*\(\s*['"](manage_staff_account|revoke_staff_invitation|invite_staff_member|review_legacy_customer|revoke_dealer_invitation|revoke_dealer_membership|create_dealer_invitation|stage_receipts|review_receipts|record_manual_allocation|fulfil_order|accept_invitation_by_token|reserve_invoice_day|freeze_invoice_day|issue_print_invoice|invoice_print_profile|invoice_event|issue_invoice|apply_discounts_atomic)['"]|\.functions\.invoke\s*\(\s*['"]generate-(chit|invoice)['"]""",
    );
    for (final file in Directory(
      'lib/features',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      expect(
        mutations.hasMatch(file.readAsStringSync()),
        isFalse,
        reason: file.path,
      );
    }
  });
}
