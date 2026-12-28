import 'package:flutter/material.dart';
import '../supabase/supabase_client.dart';

Future<Map<String, dynamic>> previewCatalog(
  Map<String, dynamic> request,
) async => Map<String, dynamic>.from(
  await supabase.rpc('preview_catalog', params: {'p_request': request}) as Map,
);

Future<int> publishCatalog(String token, Map<String, dynamic> request) async =>
    await supabase.rpc(
          'publish_catalog',
          params: {'p_token': token, 'p_request': request},
        )
        as int;

Future<int?> confirmPricing(
  BuildContext context,
  Map<String, dynamic> request, {
  bool Function()? unchanged,
}) async {
  final preview = await previewCatalog(request);
  if (!context.mounted) return null;
  if (unchanged?.call() == false) {
    throw StateError('Selection changed. Preview again.');
  }
  final details = request['kind'] == 'discount'
      ? "Set the standard discount to ${request['rate']}%"
      : [
          if (request['gst'] != null) "Set GST to ${request['gst']}%",
          if (request['hsn'] != null) "Set HSN to ${request['hsn']}",
        ].join(' and ');
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Confirm pricing change'),
      content: Text(
        "$details for ${preview['count']} active products? This takes effect immediately.",
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Apply'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return null;
  if (unchanged?.call() == false) {
    throw StateError('Selection changed. Preview again.');
  }
  return publishCatalog(preview['token'] as String, request);
}
