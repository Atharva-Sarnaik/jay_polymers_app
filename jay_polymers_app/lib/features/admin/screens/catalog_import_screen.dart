import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../../core/catalog/catalog_csv.dart';
import '../../../core/catalog/catalog_commands.dart';
import '../../../core/config/app_config.dart';

class CatalogImportScreen extends StatefulWidget {
  const CatalogImportScreen({super.key});
  @override
  State<CatalogImportScreen> createState() => _CatalogImportScreenState();
}

class _CatalogImportScreenState extends State<CatalogImportScreen> {
  final brand = TextEditingController();
  CatalogFile? batch;
  Map<String, dynamic>? request;
  Map<String, dynamic>? preview;
  bool busy = false;
  String message = '';
  @override
  void dispose() {
    brand.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    setState(() {
      busy = true;
      batch = null;
      preview = null;
      request = null;
      message = '';
    });
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv'],
        withData: true,
      );
      if (result == null || !mounted) return;
      final file = result.files.single;
      final parsed = CatalogFile.parse(
        file.name,
        file.bytes!,
        fallbackBrand: brand.text,
      );
      batch = parsed;
      if (!parsed.publishable) {
        message =
            'Review required. No rows were published.\n${parsed.issues.entries.map((e) => "${e.key} (${e.value})").join(" · ")}';
        return;
      }
      request = {
        'kind': 'import',
        'file': parsed.file,
        'format': parsed.format,
        'rows': parsed.rows,
      };
      preview = await previewCatalog(request!);
      final changes = preview!['changes'] as List;
      int count(String action) =>
          changes.where((e) => e['action'] == action).length;
      message =
          "${count('ADD')} additions · ${count('UPDATE')} updates · ${count('UNCHANGED')} unchanged";
    } catch (e) {
      message = 'Review blocked. Check the file format and selected brand. [CAT-01]';
      preview = null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> publish() async {
    final plan = preview!;
    final data = request!;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Publish ${batch!.file}?'),
        content: Text(
          '${AppConfig.target.environment} · ${batch!.brands.join(", ")}\n$message\nConfirm the SKUs, source prices and units have been verified.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Publish'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => busy = true);
    try {
      final affected = await publishCatalog(plan['token'], data);
      message =
          'Published $affected changes. Unchanged products kept their IDs and prices.';
      batch = null;
    } catch (e) {
      message =
          'Check the catalog before publishing again. [CAT-02]';
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          preview = null;
          request = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = batch;
    return Scaffold(
      appBar: AppBar(title: const Text('Review catalog CSV')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Target · ${AppConfig.target.environment}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Text(
                'Supply brand, series, SKU, variant_name, unit and positive MRP. Only use the fallback brand for a single-brand CSV without a brand column.',
              ),
              TextField(
                controller: brand,
                enabled: !busy && file == null,
                decoration: const InputDecoration(
                  labelText: 'Fallback brand (optional)',
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                children: [
                  OutlinedButton(
                    onPressed: busy ? null : pick,
                    child: const Text('Choose CSV'),
                  ),
                  if (file != null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                              batch = null;
                              request = null;
                              preview = null;
                              message = '';
                            }),
                      child: const Text('Discard'),
                    ),
                  if (preview != null)
                    FilledButton(
                      onPressed: busy ? null : publish,
                      child: const Text('Review and publish'),
                    ),
                ],
              ),
              if (busy) const LinearProgressIndicator(),
              if (file != null)
                Text(
                  '${file.file} · ${file.rows.length} rows · ${file.brands.length} brands',
                ),
              if (message.isNotEmpty) SelectableText(message),
              if (file != null)
                Expanded(
                  child: ListView.builder(
                    itemCount: file.rows.length,
                    itemBuilder: (_, i) {
                      final row = file.rows[i];
                      final change = preview?['changes'][i];
                      return ListTile(
                        leading: Text('#${row["row"]}'),
                        title: Text(
                          "${row['brand']} / ${row['series']} / ${row['name']} ${row['size']}",
                        ),
                        subtitle: Text(
                          [
                            "SKU ${row['sku']} · ${row['unit']} · HSN ${row['hsn_code']}",
                            if (change != null)
                              "${change['action']} · GST ${change['gst']}% · Pack ${change['pkg']} / ${change['box']}",
                            if (row['errors'].isNotEmpty)
                              row['errors'].join(', '),
                          ].join('\n'),
                        ),
                        trailing: Text(
                          "${change?['old_mrp'] == null ? '' : '₹${change['old_mrp']} → '}₹${row['mrp'] ?? '?'}",
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
