import 'dart:convert';
import 'package:flutter/material.dart';
import '../../core/supabase/billing_commands.dart';
import '../../core/tally/invoice_fields.dart';

const _profile = {
  'udyam': 'UDYAM registration and classification',
  'holder': 'Account holder',
  'bank': 'Bank name and account type',
  'account': 'Account number',
  'branch': 'Branch',
  'ifsc': 'IFSC',
  'upi': 'UPI ID for payment QR',
};
const _delivery = {
  'shipName': 'Consignee name',
  'shipAddress': 'Shipping address',
  'shipGstin': 'Consignee GSTIN / UIN',
  'shipState': 'State code',
  'delivery': 'Delivery note',
  'deliveryDate': 'Delivery note date',
  'payment': 'Mode / terms of payment',
  'reference': 'Reference number and date',
  'other': 'Other references',
  'po': "Buyer’s order number",
  'poDate': "Buyer’s order date",
  'dispatch': 'Dispatch document number',
  'through': 'Dispatched through',
  'destination': 'Destination',
  'terms': 'Terms of delivery',
  'remarks': 'Remarks',
  'opening': 'Previous balance (₹, negative for credit)',
  'credit': 'Today’s credit (₹, enter 0 if none)',
};

Future<void> editPaymentProfile(BuildContext context, String gstin) async {
  try {
    final current = await BillingCommands.profile(gstin);
    if (!context.mounted) return;
    final values = await invoiceDetailsDialog(context, current, profile: true);
    if (values == null) return;
    await BillingCommands.profile(gstin, save: values, expected: current);
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Payment details saved for future invoices.'),
        ),
      );
  } catch (_) {
    if (context.mounted)
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Payment profile unavailable or changed. Check the saved seller GSTIN and reload.',
          ),
        ),
      );
  }
}

Future<Map<String, String>?> invoiceDetailsDialog(
  BuildContext context,
  Map<String, String> initial, {
  bool profile = false,
  bool automatic = false,
}) {
  return showDialog<Map<String, String>>(
    context: context,
    builder: (_) => _Fields(initial, profile, automatic),
  );
}

class _Fields extends StatefulWidget {
  final Map<String, String> initial;
  final bool profile;
  final bool automatic;
  const _Fields(this.initial, this.profile, this.automatic);
  @override
  State<_Fields> createState() => _FieldsState();
}

class _FieldsState extends State<_Fields> {
  final form = GlobalKey<FormState>();
  late final fields = widget.profile
      ? _profile
      : {
          for (final e in _delivery.entries)
            if (!widget.automatic || !{'opening', 'credit'}.contains(e.key))
              e.key: e.value,
        };
  late final controls = {
    for (final k in fields.keys)
      k: TextEditingController(text: widget.initial[k]),
  };
  late bool separate = widget.initial.containsKey('shipName');
  final paste = TextEditingController();
  String? error;
  @override
  void dispose() {
    for (final c in controls.values) {
      c.dispose();
    }
    paste.dispose();
    super.dispose();
  }

  void importProfile() {
    try {
      final obj = Map<String, String>.from(jsonDecode(paste.text) as Map);
      if (obj.isEmpty || obj.keys.any((k) => !_profile.containsKey(k)))
        throw const FormatException();
      for (final k in fields.keys) {
        controls[k]!.text = obj[k] ?? '';
      }
      paste.clear();
      setState(() => error = null);
    } catch (_) {
      setState(() => error = 'Check the payment profile JSON.');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.profile ? 'Bank, UPI and UDYAM' : 'Delivery and invoice details',
    ),
    content: SizedBox(
      width: 490,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.profile) ...[
                const Text(
                  'Verify the payment destination before saving. Leave UPI blank to omit the QR.',
                ),
                ExpansionTile(
                  title: const Text('Import profile'),
                  children: [
                    TextField(
                      controller: paste,
                      maxLines: 3,
                      decoration: InputDecoration(
                        labelText: 'Paste profile JSON',
                        errorText: error,
                      ),
                    ),
                    TextButton(
                      onPressed: importProfile,
                      child: const Text('Load for review'),
                    ),
                  ],
                ),
              ] else ...[
                const Text(
                  'Optional print details. These are frozen when the invoice is reserved.',
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Ship to a different consignee'),
                  value: separate,
                  onChanged: (v) => setState(() => separate = v ?? false),
                ),
              ],
              if (widget.automatic)
                const Text(
                  'Balances include all Tally entries for the invoice date up to verification. Reprints keep these figures.',
                ),
              for (final entry in fields.entries)
                if (!entry.key.startsWith('ship') || separate) ...[
                  if (entry.key == 'opening')
                    const Text(
                      'Ledger information only. Enter both amounts for a closing balance. This does not record a payment.',
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: TextFormField(
                      key: ValueKey(entry.key),
                      controller: controls[entry.key],
                      maxLength: widget.profile
                          ? 90
                          : const [
                              'remarks',
                              'shipAddress',
                              'terms',
                            ].contains(entry.key)
                          ? 180
                          : 70,
                      decoration: InputDecoration(
                        labelText: entry.value,
                        counterText: '',
                      ),
                      validator: (v) {
                        final value = v!.trim();
                        if (separate &&
                            [
                              'shipName',
                              'shipAddress',
                              'shipState',
                            ].contains(entry.key) &&
                            value.isEmpty)
                          return 'Required for a different consignee';
                        if (entry.key == 'shipState' &&
                            !RegExp(r'^\d{2}$').hasMatch(value))
                          return 'Use two digits';
                        if (value.isEmpty) return null;
                        if (['opening', 'credit'].contains(entry.key) &&
                            (balancePaise(value) == null ||
                                entry.key == 'credit' && value.startsWith('-')))
                          return 'Enter a valid rupee amount without commas';
                        if (entry.key == 'upi' &&
                            paymentUri(
                                  value,
                                  controls['holder']!.text,
                                  'check',
                                  100,
                                ) ==
                                null)
                          return 'Check the UPI ID and account holder';
                        return null;
                      },
                    ),
                  ),
                ],
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate())
            Navigator.pop(context, {
              for (final e in controls.entries)
                if (e.value.text.trim().isNotEmpty &&
                    (separate || !e.key.startsWith('ship')))
                  e.key: e.value.text.trim(),
            });
        },
        child: Text(widget.profile ? 'Save payment details' : 'Use on invoice'),
      ),
    ],
  );
}
