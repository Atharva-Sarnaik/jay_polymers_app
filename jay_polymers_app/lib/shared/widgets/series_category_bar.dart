// ─────────────────────────────────────────────────────────────
// series_category_bar.dart — Shared Pipes vs Fittings filter bar & badge
// ─────────────────────────────────────────────────────────────
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../models/models.dart';

/// Filters [seriesList] by [selectedCategory] ('All', 'Pipes', or 'Fittings').
List<Series> filterSeriesByCategory(List<Series> seriesList, String selectedCategory) {
  if (selectedCategory == 'All') return seriesList;
  return seriesList.where((s) => s.category == selectedCategory).toList();
}

/// Horizontal filter chips for splitting a brand's series into Pipes vs Fittings.
class SeriesCategoryBar extends StatelessWidget {
  final List<Series> seriesList;
  final String selectedCategory;
  final ValueChanged<String> onSelected;
  final EdgeInsetsGeometry padding;

  const SeriesCategoryBar({
    super.key,
    required this.seriesList,
    required this.selectedCategory,
    required this.onSelected,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 0),
  });

  @override
  Widget build(BuildContext context) {
    final pipesCount = seriesList.where((s) => s.category == 'Pipes').length;
    final fittingsCount = seriesList.length - pipesCount;

    final options = [
      ('All', seriesList.length, Icons.apps_rounded),
      ('Pipes', pipesCount, Icons.linear_scale_rounded),
      ('Fittings', fittingsCount, Icons.settings_input_component_outlined),
    ];

    return Padding(
      padding: padding,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: options.map((opt) {
            final key = opt.$1;
            final count = opt.$2;
            final icon = opt.$3;
            final isSelected = selectedCategory == key;

            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => onSelected(key),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: isSelected ? AppTheme.accentTint : AppTheme.surfacePrimary,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isSelected ? AppTheme.accentPrimary : AppTheme.cardBorder,
                      width: isSelected ? 1.0 : 0.5,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        icon,
                        size: 15,
                        color: isSelected ? AppTheme.accentPrimary : AppTheme.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '$key ($count)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                          color: isSelected ? AppTheme.accentHover : AppTheme.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}

/// Compact pill badge showing whether a series is classified as Pipes or Fittings.
class SeriesCategoryBadge extends StatelessWidget {
  final String category;
  const SeriesCategoryBadge({super.key, required this.category});

  @override
  Widget build(BuildContext context) {
    final isPipes = category == 'Pipes';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isPipes ? AppTheme.accentTint : AppTheme.surfaceHover,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: isPipes ? AppTheme.accentPrimary.withValues(alpha: 0.25) : AppTheme.cardBorder,
          width: 0.5,
        ),
      ),
      child: Text(
        category,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: isPipes ? AppTheme.accentPrimary : AppTheme.textSecondary,
        ),
      ),
    );
  }
}
