// ─────────────────────────────────────────────────────────────
// product_thumbnail.dart — Crisp studio product image & zoom lightbox
// ─────────────────────────────────────────────────────────────
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';

/// Renders a clean, pure-white studio thumbnail for a product variant or series.
///
/// Uses [BoxFit.contain] with generous internal padding so 800x800 WebP assets
/// never clip or collide with card edges, and optionally opens a zoomable
/// full-screen lightbox when tapped on tablet/mobile customer & rep screens.
class ProductThumbnail extends StatelessWidget {
  final String? imageUrl;
  final String productName;
  final String? subtitle;
  final double size;
  final double borderRadius;
  final double innerPadding;
  final bool enableLightbox;
  final int memCacheSize;
  final IconData fallbackIcon;

  const ProductThumbnail({
    super.key,
    required this.imageUrl,
    required this.productName,
    this.subtitle,
    this.size = 68,
    this.borderRadius = 12,
    this.innerPadding = 6,
    this.enableLightbox = false,
    this.memCacheSize = 240,
    this.fallbackIcon = Icons.inventory_2_outlined,
  });

  @override
  Widget build(BuildContext context) {
    final cleanUrl = imageUrl?.trim();
    final hasImage = cleanUrl != null && cleanUrl.isNotEmpty;

    final frame = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: AppTheme.cardBorder, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: hasImage
          ? Padding(
              padding: EdgeInsets.all(innerPadding),
              child: CachedNetworkImage(
                imageUrl: cleanUrl,
                fit: BoxFit.contain,
                memCacheWidth: memCacheSize,
                memCacheHeight: memCacheSize,
                fadeInDuration: const Duration(milliseconds: 160),
                fadeOutDuration: const Duration(milliseconds: 80),
                placeholder: (context, url) => _PlaceholderBox(
                  icon: fallbackIcon,
                  size: size,
                ),
                errorWidget: (context, url, error) => _PlaceholderBox(
                  icon: fallbackIcon,
                  size: size,
                ),
              ),
            )
          : _PlaceholderBox(icon: fallbackIcon, size: size),
    );

    if (!enableLightbox || !hasImage) {
      return frame;
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => showProductImageLightbox(
          context,
          imageUrl: cleanUrl,
          title: productName,
          subtitle: subtitle,
        ),
        borderRadius: BorderRadius.circular(borderRadius),
        child: Stack(
          children: [
            frame,
            Positioned(
              right: 4,
              bottom: 4,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppTheme.cardBorder, width: 0.8),
                ),
                child: const Icon(
                  Icons.search_rounded,
                  size: 12,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlaceholderBox extends StatelessWidget {
  final IconData icon;
  final double size;

  const _PlaceholderBox({required this.icon, required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.pageBackground,
      alignment: Alignment.center,
      child: Icon(
        icon,
        size: (size * 0.38).clamp(18.0, 42.0),
        color: AppTheme.textMuted.withValues(alpha: 0.5),
      ),
    );
  }
}

/// Full-screen pure-white studio image preview with pinch/double-tap zoom.
Future<void> showProductImageLightbox(
  BuildContext context, {
  required String imageUrl,
  required String title,
  String? subtitle,
}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.72),
    builder: (ctx) => Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (subtitle != null && subtitle.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text(
                              subtitle.toUpperCase(),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                                color: AppTheme.accentPrimary,
                              ),
                            ),
                          ),
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close_rounded, color: AppTheme.textSecondary),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: AppTheme.dividerSubtle),
            Expanded(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(20),
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 4.0,
                  child: Center(
                    child: CachedNetworkImage(
                      imageUrl: imageUrl,
                      fit: BoxFit.contain,
                      placeholder: (context, url) => const Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppTheme.accentPrimary,
                        ),
                      ),
                      errorWidget: (context, url, error) => const Icon(
                        Icons.inventory_2_outlined,
                        size: 56,
                        color: AppTheme.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: const BoxDecoration(
                color: AppTheme.pageBackground,
                borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.info_outline_rounded, size: 15, color: AppTheme.textMuted),
                  SizedBox(width: 6),
                  Text(
                    'Pinch or scroll to zoom product details',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
