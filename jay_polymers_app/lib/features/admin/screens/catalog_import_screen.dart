import 'dart:convert';
import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/theme/app_theme.dart';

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
        backgroundColor: isError ? AppTheme.errorRed : AppTheme.successGreen,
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
        return; // User canceled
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
      final fields = Csv(lineDelimiter: '\n').decode(csvString);

      if (fields.isEmpty) {
        throw Exception("CSV is empty");
      }

      // Check header
      final header = fields.first.map((e) => e.toString().trim().toLowerCase()).toList();
      final nameIndex = header.indexOf('product name');
      final mrpIndex = header.indexOf('mrp');
      final sizeIndex = header.indexOf('size');
      final seriesIndex = header.indexOf('series');

      if (nameIndex == -1 || mrpIndex == -1 || seriesIndex == -1) {
        throw Exception("CSV must contain 'Product Name', 'MRP', and 'series' columns.");
      }

      setState(() => _statusMessage = 'Fetching existing catalog data...');

      // Fetch existing series and variants for this brand
      final existingSeries = await _supabase
          .from('series')
          .select('id, name')
          .eq('brand_id', _selectedBrandId!);
      
      final Map<String, String> seriesMap = {
        for (var s in existingSeries) 
          (s['name'] as String).toLowerCase().trim(): s['id'] as String
      };

      // To avoid massive variant loads, we will just fetch all variants for the brand
      // by joining series. But we can also just fetch variants for the found series.
      // Since it's a small dataset, it's fine.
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

      // Skip header (i=1)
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

        // 1. Ensure Series Exists
        if (!seriesMap.containsKey(seriesKey)) {
          final res = await _supabase.from('series').insert({
            'brand_id': _selectedBrandId,
            'name': seriesName,
          }).select('id').single();
          seriesMap[seriesKey] = res['id'] as String;
          addedSeriesCount++;
        }

        final seriesId = seriesMap[seriesKey]!;

        // Determine final variant name (combine size if present and not in name)
        String finalName = productName;
        if (size.isNotEmpty && !finalName.toLowerCase().contains(size.toLowerCase())) {
           finalName = '$finalName - $size';
        }

        // 2. Ensure Variant Exists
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

      // Batch insert variants in chunks of 100 to avoid timeouts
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
      appBar: AppBar(
        title: const Text('Bulk Import Catalog'),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Card(
              elevation: 4,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(32.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.upload_file,
                      size: 64,
                      color: AppTheme.statusSubmitted,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Import CSV Catalog',
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Select a brand and upload a CSV file containing columns: Product Name, MRP, Size, series',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: AppTheme.textSecondary,
                          ),
                    ),
                    const SizedBox(height: 32),
                    if (_brands.isEmpty)
                      const CircularProgressIndicator()
                    else
                      DropdownButtonFormField<String>(
                        decoration: const InputDecoration(
                          labelText: 'Select Brand',
                          border: OutlineInputBorder(),
                        ),
                        value: _selectedBrandId,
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
                    const SizedBox(height: 32),
                    if (_isLoading)
                      Column(
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 16),
                          if (_statusMessage != null)
                            Text(
                              _statusMessage!,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w500, color: AppTheme.statusSubmitted),
                            ),
                        ],
                      )
                    else
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size.fromHeight(50),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8)),
                        ),
                        onPressed: _importCsv,
                        icon: const Icon(Icons.file_upload),
                        label: const Text('Pick CSV File'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
