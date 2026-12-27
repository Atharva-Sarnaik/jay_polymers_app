import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_theme.dart';
import '../models/models.dart';
import 'app_buttons.dart';
import 'app_card.dart';
import 'product_thumbnail.dart';

/// Shared B2B product ordering row/card inspired by mobile B2B order flows:
/// displays thumbnail, variant details, HSN/packaging, live stock dot,
/// net/MRP pricing, and instant Add -> Added + Qty stepper controls.
class CatalogVariantTile extends StatelessWidget {
  final Variant variant;
  final int qty;
  final NumberFormat currencyFmt;
  final ValueChanged<int> onQtyChanged;

  const CatalogVariantTile({
    super.key,
    required this.variant,
    required this.qty,
    required this.currencyFmt,
    required this.onQtyChanged,
  });

  @override
  Widget build(BuildContext context) {
    final v = variant;
    final isInCart = qty > 0;
    final hasDiscount = v.currentDiscountRate > 0;
    final discountedPrice = v.discountedMrp;
    final step = v.stdPkgQty > 0 ? v.stdPkgQty : 1;

    return AppCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      backgroundColor: isInCart
          ? AppTheme.accentTint.withValues(alpha: 0.28)
          : AppTheme.surfacePrimary,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 430;
          final stockDotColor =
              v.stockQty > 0 ? AppTheme.statusSuccess : AppTheme.textMuted;
          final stockText = v.stockQty > 0
              ? '${v.stockQty % 1 == 0 ? v.stockQty.toInt() : v.stockQty} in stock'
              : 'Pkg $step';

          final headerMeta = Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (v.hsnCode != null && v.hsnCode!.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceHover,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text('HSN ${v.hsnCode}', style: AppTheme.monoCodeSmall),
                ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(color: stockDotColor, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    stockText,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: stockDotColor,
                    ),
                  ),
                ],
              ),
              Text(
                'Box: ${v.boxPkgQty}',
                style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
              ),
            ],
          );

          final pricingRow = Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                currencyFmt.format(hasDiscount ? discountedPrice : v.mrp),
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
              if (hasDiscount) ...[
                Text(
                  currencyFmt.format(v.mrp),
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppTheme.textMuted,
                    decoration: TextDecoration.lineThrough,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppTheme.accentTint,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    '${v.currentDiscountRate.toStringAsFixed(0)}% Off',
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.accentPrimary,
                    ),
                  ),
                ),
              ],
            ],
          );

          final addOrStepper = isInCart
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppTheme.statusSuccessBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.check_rounded, size: 13, color: AppTheme.statusSuccess),
                          SizedBox(width: 4),
                          Text(
                            'Added',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.statusSuccess,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    AppQtyStepper(
                      value: qty,
                      step: step,
                      onChanged: onQtyChanged,
                    ),
                  ],
                )
              : OutlinedButton.icon(
                  onPressed: () => onQtyChanged(step),
                  icon: const Icon(Icons.add_shopping_cart_rounded, size: 15),
                  label: const Text('Add'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.accentPrimary,
                    backgroundColor: AppTheme.surfacePrimary,
                    side: const BorderSide(color: AppTheme.cardBorder, width: 1),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ProductThumbnail(
                imageUrl: v.imageUrl,
                productName: v.name,
                size: compact ? 64 : 74,
                borderRadius: 10,
                innerPadding: 6,
                enableLightbox: true,
                memCacheSize: 280,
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
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 5),
                    headerMeta,
                    const SizedBox(height: 7),
                    if (compact) ...[
                      pricingRow,
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: addOrStepper,
                      ),
                    ] else
                      Row(
                        children: [
                          Expanded(child: pricingRow),
                          const SizedBox(width: 8),
                          addOrStepper,
                        ],
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
