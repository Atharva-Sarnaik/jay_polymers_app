// ─────────────────────────────────────────────────────────────
// catalog_import_screen.dart — Admin: CSV catalog bulk import
// ─────────────────────────────────────────────────────────────
import 'dart:convert';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';

class CatalogImportScreen extends StatefulWidget {
  const CatalogImportScreen({super.key});

  @override
  State<CatalogImportScreen> createState() => _CatalogImportScreenState();
}

class _CatalogImportScreenState extends State<CatalogImportScreen> {
  final _supabase = Supabase.instance.client;
  bool _isLoading = false;
  String? _statusMessage;
  List<Map<String, dynamic>> _brands = [];
  String? _selectedBrandId;

  @override
  void initState() {
    super.initState();
    _loadBrands();
  }

  Future<void> _loadBrands() async {
    try {
      final res = await _supabase.from('brands').select().order('name');
      setState(() {
        _brands = List<Map<String, dynamic>>.from(res);
        if (_brands.isNotEmpty) {
          _selectedBrandId = _brands.first['id'] as String;
        }
      });
    } catch (e) {
      _showMessage('Failed to load brands: $e', isError: true);
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? AppTheme.errorRed : AppTheme.statusSuccess,
      ),
    );
  }

  Future<void> _importCsv() async {
    if (_selectedBrandId == null) {
      _showMessage('Please select a brand first', isError: true);
      return;
    }

    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv'],
        withData: true,
      );

      if (result == null || result.files.isEmpty) {
        return;
      }

      setState(() {
        _isLoading = true;
        _statusMessage = 'Reading file...';
      });

      final bytes = result.files.first.bytes;
      if (bytes == null) {
        throw Exception("Failed to read file bytes. Make sure withData: true is set.");
      }

      final csvString = utf8.decode(bytes);
      final fields = const CsvDecoder().convert(csvString);

      if (fields.isEmpty) {
        throw Exception("CSV is empty");
      }

      final header = fields.first.map((e) => e.toString().trim().toLowerCase()).toList();
      final nameIndex = header.indexOf('product name');
      final mrpIndex = header.indexOf('mrp');
      final sizeIndex = header.indexOf('size');
      final seriesIndex = header.indexOf('series');

      if (nameIndex == -1 || mrpIndex == -1 || seriesIndex == -1) {
        throw Exception("CSV must contain 'Product Name', 'MRP', and 'series' columns.");
      }

      setState(() => _statusMessage = 'Fetching existing catalog data...');

      final existingSeries = await _supabase
          .from('series')
          .select('id, name')
          .eq('brand_id', _selectedBrandId!);

      final Map<String, String> seriesMap = {
        for (var s in existingSeries)
          (s['name'] as String).toLowerCase().trim(): s['id'] as String
      };

      final existingVariants = await _supabase
          .from('variants')
          .select('id, name, series_id')
          .inFilter('series_id', seriesMap.values.toList().isEmpty ? ['00000000-0000-0000-0000-000000000000'] : seriesMap.values.toList());

      final Set<String> existingVariantKeys = {
        for (var v in existingVariants)
          '${v['series_id']}_${(v['name'] as String).toLowerCase().trim()}'
      };

      setState(() => _statusMessage = 'Processing rows...');

      int addedSeriesCount = 0;
      List<Map<String, dynamic>> variantsToInsert = [];

      for (int i = 1; i < fields.length; i++) {
        final row = fields[i];
        if (row.isEmpty || row.length <= nameIndex || row[nameIndex].toString().trim().isEmpty) continue;

        final productName = row[nameIndex].toString().trim();
        final rawMrp = row[mrpIndex];
        double mrp = 0.0;
        if (rawMrp is num) {
          mrp = rawMrp.toDouble();
        } else if (rawMrp is String) {
          mrp = double.tryParse(rawMrp.replaceAll(',', '')) ?? 0.0;
        }

        String size = '';
        if (sizeIndex != -1 && row.length > sizeIndex) {
          size = row[sizeIndex].toString().trim();
        }

        final seriesName = row[seriesIndex].toString().trim();
        final seriesKey = seriesName.toLowerCase();

        if (!seriesMap.containsKey(seriesKey)) {
          final res = await _supabase.from('series').insert({
            'brand_id': _selectedBrandId,
            'name': seriesName,
            'category': Series.inferCategory(seriesName),
          }).select('id').single();
          seriesMap[seriesKey] = res['id'] as String;
          addedSeriesCount++;
        }

        final seriesId = seriesMap[seriesKey]!;

        String finalName = productName;
        if (size.isNotEmpty && !finalName.toLowerCase().contains(size.toLowerCase())) {
          finalName = '$finalName - $size';
        }

        final variantKey = '${seriesId}_${finalName.toLowerCase()}';
        if (!existingVariantKeys.contains(variantKey)) {
          variantsToInsert.add({
            'series_id': seriesId,
            'name': finalName,
            'mrp': mrp,
            'is_active': true,
          });
          existingVariantKeys.add(variantKey);
        }
      }

      setState(() => _statusMessage = 'Uploading variants to database...');

      for (var i = 0; i < variantsToInsert.length; i += 100) {
        final end = (i + 100 < variantsToInsert.length) ? i + 100 : variantsToInsert.length;
        final batch = variantsToInsert.sublist(i, end);
        await _supabase.from('variants').insert(batch);
      }

      _showMessage('Import complete! Added $addedSeriesCount series and ${variantsToInsert.length} products.');
    } catch (e) {
      _showMessage('Import failed: $e', isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
            decoration: const BoxDecoration(
              color: AppTheme.surfaceElevated,
              border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
            ),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Bulk Import Catalog',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.textPrimary,
                    letterSpacing: -0.3,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Import price lists and product catalogs via CSV upload',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: AppCard(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            color: AppTheme.accentTint,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(
                            Icons.upload_file_rounded,
                            size: 32,
                            color: AppTheme.accentPrimary,
                          ),
                        ),
                        const SizedBox(height: 20),
                        const Text(
                          'Upload Catalog CSV',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Select the target brand, then upload a CSV with columns: Product Name, MRP, Size, Series.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textSecondary,
                            height: 1.4,
                          ),
                        ),
                        const SizedBox(height: 28),
                        if (_brands.isEmpty)
                          const CircularProgressIndicator(color: AppTheme.accentPrimary)
                        else
                          DropdownButtonFormField<String>(
                            decoration: const InputDecoration(
                              labelText: 'Target Brand',
                            ),
                            style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
                            dropdownColor: AppTheme.surfacePrimary,
                            initialValue: _selectedBrandId,
                            items: _brands.map((b) {
                              return DropdownMenuItem<String>(
                                value: b['id'] as String,
                                child: Text(b['name'] as String),
                              );
                            }).toList(),
                            onChanged: (val) {
                              setState(() {
                                _selectedBrandId = val;
                              });
                            },
                          ),
                        const SizedBox(height: 24),
                        if (_isLoading) ...[
                          const CircularProgressIndicator(color: AppTheme.accentPrimary),
                          const SizedBox(height: 16),
                          if (_statusMessage != null)
                            Text(
                              _statusMessage!,
                              style: const TextStyle(
                                fontWeight: FontWeight.w500,
                                color: AppTheme.accentPrimary,
                                fontSize: 13,
                              ),
                            ),
                        ] else
                          AppPrimaryButton(
                            label: 'Select & Upload CSV',
                            icon: Icons.file_upload_outlined,
                            width: double.infinity,
                            onPressed: _importCsv,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
