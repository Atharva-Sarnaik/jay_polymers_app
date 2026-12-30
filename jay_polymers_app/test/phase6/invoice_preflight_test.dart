import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/supabase/billing_commands.dart';

void main() {
  test('describeReserveError maps known pre-send invoice failures clearly', () {
    expect(
      BillingCommands.describeReserveError(
        'PostgrestException(message: Tally route or master setup required)',
      ),
      contains('Tally Sync'),
    );
    expect(
      BillingCommands.describeReserveError('Incomplete seller profile'),
      contains('Seller Address'),
    );
    expect(
      BillingCommands.describeReserveError('Order not ready for issuance'),
      contains('warehouse chit'),
    );
    expect(
      BillingCommands.describeReserveError('Stale order'),
      contains('Refresh the order'),
    );
    expect(
      BillingCommands.describeReserveError('Customer inactive or credit exceeded'),
      contains('credit limit'),
    );
    expect(
      BillingCommands.describeReserveError('Issuer not authorized or stale'),
      contains('Tally Settings'),
    );
    expect(
      BillingCommands.describeReserveError('Original Tally route required'),
      contains('original Tally route'),
    );
    expect(
      BillingCommands.describeReserveError('Invalid invoice print details'),
      contains('delivery or reference details'),
    );
    expect(
      BillingCommands.describeReserveError('Forbidden'),
      contains('Admin or Accountant'),
    );
    // Unknown errors return null so safe generic recovery message is preserved.
    expect(BillingCommands.describeReserveError('socket closed'), isNull);
  });
}
