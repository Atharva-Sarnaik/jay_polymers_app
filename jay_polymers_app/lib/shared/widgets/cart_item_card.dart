import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_theme.dart';
import '../models/models.dart';
import 'app_buttons.dart';
import 'app_card.dart';
import 'product_thumbnail.dart';

/// Shared B2B Cart line-item card with thumbnail, line total, discount chip,
/// and responsive quantity stepper + remove action.
class CartItemCard extends StatelessWidget {
  final CartItem item;
  final NumberFormat currencyFmt;
  final ValueChanged<int> onQtyChanged;
  final VoidCallback onRemove;
  final bool useStdStep;
  final bool showDiscounts;

  const CartItemCard({
    super.key,
    required this.item,
    required this.currencyFmt,
    required this.onQtyChanged,
    required this.onRemove,
    this.useStdStep = true,
    this.showDiscounts = true,
  });

  @override
  Widget build(BuildContext context) {
    final v = item.variant;
    final hasDiscount = showDiscounts && v.currentDiscountRate > 0;
    final unitNet = hasDiscount ? v.discountedMrp : v.mrp;
    final lineTotal = unitNet * item.qty;
    final step = useStdStep && v.stdPkgQty > 0 ? v.stdPkgQty : 1;

    return AppCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ProductThumbnail(
                imageUrl: v.imageUrl,
                productName: v.name,
                size: 54,
                borderRadius: 9,
                innerPadding: 5,
                enableLightbox: true,
                memCacheSize: 200,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      v.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${currencyFmt.format(unitNet)}/unit · MRP ${currencyFmt.format(v.mrp)}',
                      style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                currencyFmt.format(lineTotal),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: AppTheme.textPrimary,
                ),
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: AppTheme.dividerSubtle),
          ),
          Row(
            children: [
              if (hasDiscount)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.accentTint,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'Std ${v.currentDiscountRate.toStringAsFixed(0)}% Off',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.accentPrimary,
                    ),
                  ),
                )
              else
                Text(
                  'Pkg: $step pcs',
                  style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                ),
              const Spacer(),
              AppQtyStepper(
                value: item.qty,
                step: step,
                onChanged: onQtyChanged,
              ),
              const SizedBox(width: 6),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded, size: 19, color: AppTheme.errorRed),
                tooltip: 'Remove item',
                onPressed: onRemove,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
