// ─────────────────────────────────────────────────────────────
// brand_list_screen.dart — Admin: manage brands
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:io';

import '../../../core/supabase/supabase_client.dart';
import '../../../core/config/app_config.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/responsive.dart';
import '../../../core/router/app_router.dart';
import '../../../shared/models/models.dart';
import '../../../shared/widgets/app_card.dart';
import '../../../shared/widgets/app_buttons.dart';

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
            subtitle: 'Manage your product catalog brands',
            onAdd: () => _showBrandDialog(context, ref),
            onSearch: () => context.push(AppRoutes.adminSearch),
          ),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: AppTheme.accentPrimary),
              ),
              error: (e, _) => Center(
                child: Text('Error: $e', style: const TextStyle(color: AppTheme.errorRed)),
              ),
              data: (brands) => brands.isEmpty
                  ? _EmptyState(
                      icon: Icons.category_outlined,
                      message: 'No brands yet',
                      action: 'Add Brand',
                      onAction: () => _showBrandDialog(context, ref),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final cols = Responsive.gridColumns(
                          constraints.maxWidth,
                          mobile: 2,
                          tablet: 3,
                          desktop: 4,
                          wideDesktop: 5,
                        );
                        final pad = Responsive.pagePadding(context);
                        return GridView.builder(
                          padding: pad,
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            childAspectRatio: cols <= 2 ? 0.92 : 0.98,
                            crossAxisSpacing: 14,
                            mainAxisSpacing: 14,
                          ),
                          itemCount: brands.length,
                          itemBuilder: (_, i) => _BrandCard(
                            brand: brands[i],
                            onEdit: () => _showBrandDialog(context, ref, brand: brands[i]),
                            onDelete: () => _deleteBrand(context, ref, brands[i].id),
                            onTapSeries: () => context.push(
                              AppRoutes.adminSeries.replaceFirst(':brandId', brands[i].id),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showBrandDialog(context, ref),
        backgroundColor: AppTheme.accentPrimary,
        foregroundColor: AppTheme.accentText,
        icon: const Icon(Icons.add_rounded, size: 20),
        label: const Text('Add Brand', style: TextStyle(fontWeight: FontWeight.w600)),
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Text('Delete Brand', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        content: const Text(
          'This will permanently delete this brand and all its associated series and variants. Continue?',
          style: TextStyle(color: AppTheme.textSecondary, fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: AppTheme.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.errorRed,
              foregroundColor: Colors.white,
              elevation: 0,
            ),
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

  const _BrandCard({
    required this.brand,
    required this.onEdit,
    required this.onDelete,
    required this.onTapSeries,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      onTap: onTapSeries,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(14),
              child: brand.logoUrl != null
                  ? CachedNetworkImage(
                      imageUrl: brand.logoUrl!,
                      fit: BoxFit.contain,
                      memCacheWidth: 420,
                      memCacheHeight: 420,
                      placeholder: (_, _) => const Center(
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppTheme.accentPrimary),
                      ),
                      errorWidget: (_, _, _) => const Center(
                        child: Icon(Icons.category_outlined, color: AppTheme.accentPrimary, size: 38),
                      ),
                    )
                  : const Center(
                      child: Icon(Icons.category_outlined, color: AppTheme.accentPrimary, size: 38),
                    ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            decoration: const BoxDecoration(
              color: AppTheme.pageBackground,
              border: Border(top: BorderSide(color: AppTheme.cardBorder, width: 1)),
              borderRadius: BorderRadius.only(
                bottomLeft: Radius.circular(12),
                bottomRight: Radius.circular(12),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        brand.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                          color: AppTheme.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const Text(
                        'View series →',
                        style: TextStyle(fontSize: 10.5, color: AppTheme.textMuted),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.edit_outlined, size: 17, color: AppTheme.textSecondary),
                  padding: const EdgeInsets.all(6),
                  constraints: const BoxConstraints(),
                  onPressed: onEdit,
                  tooltip: 'Edit',
                ),
                const SizedBox(width: 2),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 17, color: AppTheme.errorRed),
                  padding: const EdgeInsets.all(6),
                  constraints: const BoxConstraints(),
                  onPressed: onDelete,
                  tooltip: 'Delete',
                ),
              ],
            ),
          ),
        ],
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
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      title: Text(
        widget.brand == null ? 'Add Brand' : 'Edit Brand',
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
      ),
      content: SizedBox(
        width: Responsive.dialogWidth(context, maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: _pickLogo,
              child: Container(
                width: double.infinity,
                height: 112,
                decoration: BoxDecoration(
                  color: (_pickedLogo != null || _logoUrl != null) ? Colors.white : AppTheme.pageBackground,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.cardBorder, width: 1),
                ),
                clipBehavior: Clip.antiAlias,
                child: _pickedLogo != null
                    ? Padding(padding: const EdgeInsets.all(8), child: Image.file(_pickedLogo!, fit: BoxFit.contain))
                    : _logoUrl != null
                        ? Padding(padding: const EdgeInsets.all(8), child: Image.network(_logoUrl!, fit: BoxFit.contain))
                        : const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.add_photo_alternate_outlined, color: AppTheme.textMuted, size: 30),
                              SizedBox(height: 6),
                              Text('Upload logo', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
                            ],
                          ),
              ),
            ),
            const SizedBox(height: 6),
            const Text('Tap to upload brand logo', style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
            const SizedBox(height: 20),
            TextField(
              controller: _nameCtrl,
              style: const TextStyle(color: AppTheme.textPrimary, fontSize: 14),
              decoration: const InputDecoration(labelText: 'Brand Name *'),
            ),
          ],
        ),
      ),
      actions: [
        AppSecondaryButton(
          label: 'Cancel',
          height: 38,
          onPressed: () => Navigator.pop(context),
        ),
        const SizedBox(width: 8),
        AppPrimaryButton(
          label: 'Save',
          height: 38,
          isLoading: _loading,
          onPressed: _save,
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
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
      decoration: const BoxDecoration(
        color: AppTheme.surfaceElevated,
        border: Border(bottom: BorderSide(color: AppTheme.cardBorder, width: 0.5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
            ]),
          ),
          if (onSearch != null)
            IconButton(
              icon: const Icon(Icons.search_rounded, size: 20, color: AppTheme.textSecondary),
              onPressed: onSearch!,
              tooltip: 'Search catalog',
            ),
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
        Icon(icon, size: 56, color: AppTheme.textMuted),
        const SizedBox(height: 14),
        Text(message, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppTheme.textPrimary)),
        const SizedBox(height: 16),
        AppPrimaryButton(label: action, icon: Icons.add, onPressed: onAction),
      ]),
    );
  }
}
