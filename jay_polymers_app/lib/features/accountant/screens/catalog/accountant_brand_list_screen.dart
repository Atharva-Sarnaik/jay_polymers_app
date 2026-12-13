import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/router/app_router.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/responsive.dart';
import '../../../../shared/models/models.dart';
import '../../../admin/screens/brand_list_screen.dart' show brandsProvider;

class AccountantBrandListScreen extends ConsumerWidget {
  const AccountantBrandListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final brandsAsync = ref.watch(brandsProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
            child: Row(
              children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Catalog', style: Theme.of(context).textTheme.displayMedium),
                    const SizedBox(height: 4),
                    Text('Select a brand to manage discounts', style: Theme.of(context).textTheme.bodyMedium),
                  ]),
                ),
                IconButton(
                  icon: const Icon(Icons.search),
                  onPressed: () => context.push(AppRoutes.accountantSearch),
                ),
              ],
            ),
          ),
          Expanded(
            child: brandsAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (brands) => brands.isEmpty
                  ? Center(child: Text('No brands available', style: Theme.of(context).textTheme.bodyMedium))
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final cols = Responsive.gridColumns(
                          constraints.maxWidth,
                          mobile: 1,
                          tablet: 2,
                          desktop: 3,
                          wideDesktop: 4,
                        );
                        final pad = Responsive.pagePadding(context);
                        if (cols == 1) {
                          return ListView.builder(
                            padding: pad,
                            itemCount: brands.length,
                            itemBuilder: (_, i) => _BrandCard(
                              brand: brands[i],
                              onTapSeries: () => context.push(
                                AppRoutes.accountantSeries.replaceFirst(':brandId', brands[i].id),
                              ),
                            ),
                          );
                        }
                        return GridView.builder(
                          padding: pad,
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            childAspectRatio: 2.8,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                          ),
                          itemCount: brands.length,
                          itemBuilder: (_, i) => _BrandCard(
                            brand: brands[i],
                            onTapSeries: () => context.push(
                              AppRoutes.accountantSeries.replaceFirst(':brandId', brands[i].id),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrandCard extends StatelessWidget {
  final Brand brand;
  final VoidCallback onTapSeries;

  const _BrandCard({required this.brand, required this.onTapSeries});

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
                    Text('Tap to view series →', style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
