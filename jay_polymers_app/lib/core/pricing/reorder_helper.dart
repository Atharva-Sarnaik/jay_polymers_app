import '../../shared/models/models.dart';
import 'money_engine.dart';

enum ReorderDecision { merge, replace, cancel }

class ReorderLinePreview {
  final String variantId;
  final String name;
  final int requestedQty;
  final int existingCartQty;
  final int mergedQty;
  final bool available;
  final bool priceChanged;
  final double oldMrp;
  final double currentMrp;
  final bool pkgValid;
  final String? issue;

  const ReorderLinePreview({
    required this.variantId,
    required this.name,
    required this.requestedQty,
    required this.existingCartQty,
    required this.mergedQty,
    required this.available,
    required this.priceChanged,
    required this.oldMrp,
    required this.currentMrp,
    required this.pkgValid,
    this.issue,
  });
}

class ReorderPlan {
  final List<ReorderLinePreview> lines;
  final List<CartItem> validItems;
  final bool hasOverlaps;
  final bool hasUnavailable;
  final bool hasPriceChanges;
  final bool hasPkgIssues;

  const ReorderPlan({
    required this.lines,
    required this.validItems,
    required this.hasOverlaps,
    required this.hasUnavailable,
    required this.hasPriceChanges,
    required this.hasPkgIssues,
  });

  /// Builds an explicit reorder preview comparing historical order lines against
  /// the current catalog and current cart quantities (`O07`).
  factory ReorderPlan.build({
    required List<OrderLineItem> historicalLines,
    required Map<String, Variant> currentCatalogById,
    required List<CartItem> currentCart,
    required bool enforcePkgMultiples,
  }) {
    final existingByVariant = <String, int>{
      for (final ci in currentCart) ci.variant.id: ci.qty,
    };

    final previews = <ReorderLinePreview>[];
    final validItems = <CartItem>[];
    bool hasOverlaps = false;
    bool hasUnavailable = false;
    bool hasPriceChanges = false;
    bool hasPkgIssues = false;

    for (final line in historicalLines) {
      final variant = currentCatalogById[line.variantId];
      final existingQty = existingByVariant[line.variantId] ?? 0;
      if (existingQty > 0) hasOverlaps = true;

      if (variant == null || !variant.isActive) {
        hasUnavailable = true;
        previews.add(ReorderLinePreview(
          variantId: line.variantId,
          name: line.variantName ?? line.variantId,
          requestedQty: line.qty,
          existingCartQty: existingQty,
          mergedQty: existingQty,
          available: false,
          priceChanged: false,
          oldMrp: line.mrpSnapshot,
          currentMrp: line.mrpSnapshot,
          pkgValid: false,
          issue: 'Item is unavailable or inactive.',
        ));
        continue;
      }

      final priceChanged = (variant.mrp - line.mrpSnapshot).abs() > 0.001;
      if (priceChanged) hasPriceChanges = true;
      final pkgErr = MoneyEngine.validatePackageQty(
        variant: variant,
        qty: line.qty,
        enforcePkgMultiples: enforcePkgMultiples,
      );
      final pkgValid = pkgErr == null;
      if (!pkgValid) hasPkgIssues = true;

      previews.add(ReorderLinePreview(
        variantId: variant.id,
        name: variant.name,
        requestedQty: line.qty,
        existingCartQty: existingQty,
        mergedQty: existingQty + line.qty,
        available: true,
        priceChanged: priceChanged,
        oldMrp: line.mrpSnapshot,
        currentMrp: variant.mrp,
        pkgValid: pkgValid,
        issue: pkgErr,
      ));

      if (pkgValid) {
        validItems.add(CartItem(variant: variant, qty: line.qty));
      }
    }

    return ReorderPlan(
      lines: previews,
      validItems: validItems,
      hasOverlaps: hasOverlaps,
      hasUnavailable: hasUnavailable,
      hasPriceChanges: hasPriceChanges,
      hasPkgIssues: hasPkgIssues,
    );
  }

  /// Applies the user's explicit decision (`merge`, `replace`, or `cancel`)
  /// returning a new list of [CartItem]s without mutating input lists.
  List<CartItem> applyDecision({
    required ReorderDecision decision,
    required List<CartItem> currentCart,
  }) {
    if (decision == ReorderDecision.cancel) {
      return List<CartItem>.from(currentCart);
    }
    if (decision == ReorderDecision.replace) {
      return validItems.map((i) => CartItem(variant: i.variant, qty: i.qty)).toList();
    }
    // Merge: keep existing lines and sum overlapping quantities
    final byId = <String, CartItem>{
      for (final ci in currentCart)
        ci.variant.id: CartItem(variant: ci.variant, qty: ci.qty, lineId: ci.lineId),
    };
    for (final incoming in validItems) {
      final existing = byId[incoming.variant.id];
      if (existing != null) {
        byId[incoming.variant.id] = CartItem(
          variant: existing.variant,
          qty: existing.qty + incoming.qty,
          lineId: existing.lineId,
        );
      } else {
        byId[incoming.variant.id] = CartItem(variant: incoming.variant, qty: incoming.qty);
      }
    }
    return byId.values.toList();
  }
}
