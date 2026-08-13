// ─────────────────────────────────────────────────────────────
// brand_list_screen.dart — Admin: manage brands
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:io';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/config/app_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/router/app_router.dart';
import '../../../shared/models/models.dart';

// ── Provider ─────────────────────────────────────────────────

final brandsProvider = FutureProvider.autoDispose<List<Brand>>((ref) async {
  final data = await supabase.from('brands').select().order('name');
  return (data as List).map((j) => Brand.fromJson(j)).toList();
});

// ── Screen ───────────────────────────────────────────────────

class BrandListScreen extends ConsumerWidget {
  const BrandListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brandsAsync = ref.watch(brandsProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Header(
            title: 'Brands',
            subtitle: 'Manage your product brands',
            onAdd: () => _showBrandDialog(context, ref),
            onSearch: () => context.push(AppRoutes.adminSearch),
          ),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (brands) => brands.isEmpty
                  ? _EmptyState(
                      icon: Icons.category_outlined,
                      message: 'No brands yet',
                      action: 'Add Brand',
                      onAction: () => _showBrandDialog(context, ref),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(16),
                      itemCount: brands.length,
                      itemBuilder: (_, i) => _BrandCard(
                        brand: brands[i],
                        onEdit: () => _showBrandDialog(context, ref, brand: brands[i]),
                        onDelete: () => _deleteBrand(context, ref, brands[i].id),
                        onTapSeries: () => context.push(
                          AppRoutes.adminSeries.replaceFirst(':brandId', brands[i].id),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showBrandDialog(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Add Brand'),
      ),
    );
  }

  Future<void> _showBrandDialog(BuildContext context, WidgetRef ref, {Brand? brand}) async {
    await showDialog(
      context: context,
      builder: (_) => _BrandDialog(brand: brand, onSaved: () => ref.invalidate(brandsProvider)),
    );
  }

  Future<void> _deleteBrand(BuildContext context, WidgetRef ref, String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surfacePrimary,
        title: const Text('Delete Brand'),
        content: const Text('This will also delete all associated series and variants. Continue?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.errorRed, foregroundColor: Colors.white),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await supabase.from('brands').delete().eq('id', id);
      ref.invalidate(brandsProvider);
    }
  }
}

// ── Brand card ────────────────────────────────────────────────

class _BrandCard extends StatelessWidget {
  final Brand brand;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onTapSeries;

  const _BrandCard({required this.brand, required this.onEdit, required this.onDelete, required this.onTapSeries});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        onTap: onTapSeries,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              // Logo
              Container(
                width: 56, height: 56,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceHover,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: brand.logoUrl != null
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.network(brand.logoUrl!, fit: BoxFit.cover),
                      )
                    : const Icon(Icons.category_outlined, color: AppTheme.textMuted, size: 28),
              ),
              const SizedBox(width: 16),
              // Name
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(brand.name, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 2),
                    Text('Tap to manage series →', style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              // Actions
              IconButton(icon: const Icon(Icons.edit_outlined, size: 20), onPressed: onEdit, tooltip: 'Edit'),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 20, color: AppTheme.errorRed),
                onPressed: onDelete,
                tooltip: 'Delete',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Brand dialog ──────────────────────────────────────────────

class _BrandDialog extends StatefulWidget {
  final Brand? brand;
  final VoidCallback onSaved;
  const _BrandDialog({this.brand, required this.onSaved});

  @override
  State<_BrandDialog> createState() => _BrandDialogState();
}

class _BrandDialogState extends State<_BrandDialog> {
  final _nameCtrl = TextEditingController();
  bool _loading = false;
  String? _logoUrl;
  File? _pickedLogo;

  @override
  void initState() {
    super.initState();
    if (widget.brand != null) {
      _nameCtrl.text = widget.brand!.name;
      _logoUrl = widget.brand!.logoUrl;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickLogo() async {
    final picker = ImagePicker();
    final xfile = await picker.pickImage(source: ImageSource.gallery, maxWidth: 400, imageQuality: 85);
    if (xfile != null) setState(() => _pickedLogo = File(xfile.path));
  }

  Future<void> _save() async {
    if (_nameCtrl.text.trim().isEmpty) return;
    setState(() => _loading = true);
    try {
      String? logoUrl = _logoUrl;
      if (_pickedLogo != null) {
        final fileName = '${DateTime.now().millisecondsSinceEpoch}.jpg';
        await supabase.storage.from(AppConfig.bucketBrandLogos).upload(fileName, _pickedLogo!);
        logoUrl = supabase.storage.from(AppConfig.bucketBrandLogos).getPublicUrl(fileName);
      }

      if (widget.brand == null) {
        await supabase.from('brands').insert({'name': _nameCtrl.text.trim(), 'logo_url': logoUrl});
      } else {
        await supabase.from('brands').update({'name': _nameCtrl.text.trim(), 'logo_url': logoUrl}).eq('id', widget.brand!.id);
      }
      widget.onSaved();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error: $e')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.surfacePrimary,
      title: Text(widget.brand == null ? 'Add Brand' : 'Edit Brand'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Logo picker
            GestureDetector(
              onTap: _pickLogo,
              child: Container(
                width: 80, height: 80,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceHover,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppTheme.divider),
                ),
                child: _pickedLogo != null
                    ? ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.file(_pickedLogo!, fit: BoxFit.cover))
                    : _logoUrl != null
                        ? ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.network(_logoUrl!, fit: BoxFit.cover))
                        : const Icon(Icons.add_photo_alternate_outlined, color: AppTheme.textMuted, size: 32),
              ),
            ),
            const SizedBox(height: 4),
            Text('Tap to upload logo', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 20),
            TextField(
              controller: _nameCtrl,
              style: const TextStyle(color: AppTheme.textPrimary),
              decoration: const InputDecoration(labelText: 'Brand Name'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _loading ? null : _save,
          child: _loading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Save'),
        ),
      ],
    );
  }
}

// ── Reusable header + empty state ─────────────────────────────

class _Header extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback onAdd;
  final VoidCallback? onSearch;

  const _Header({required this.title, required this.subtitle, required this.onAdd, this.onSearch});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
      child: Row(
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: Theme.of(context).textTheme.displayMedium),
              const SizedBox(height: 4),
              Text(subtitle, style: Theme.of(context).textTheme.bodyMedium),
            ]),
          ),
          if (onSearch != null)
            IconButton(icon: const Icon(Icons.search), onPressed: onSearch!),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  final String action;
  final VoidCallback onAction;

  const _EmptyState({required this.icon, required this.message, required this.action, required this.onAction});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, size: 64, color: AppTheme.textMuted),
        const SizedBox(height: 16),
        Text(message, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 16),
        ElevatedButton.icon(onPressed: onAction, icon: const Icon(Icons.add), label: Text(action)),
      ]),
    );
  }
}
