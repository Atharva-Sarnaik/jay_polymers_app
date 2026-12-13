import 'package:flutter_test/flutter_test.dart';
import 'package:jay_polymers_app/core/config/app_config.dart';
import 'package:jay_polymers_app/shared/models/models.dart';

void main() {
  group('Variant image resolution', () {
    Map<String, dynamic> baseVariant({
      String? imageUrl,
      Map<String, dynamic>? series,
    }) =>
        {
          'id': 'var-1',
          'series_id': 'ser-1',
          'name': 'APVC Brass Elbow - 1/2"',
          'mrp': 125.0,
          'created_at': '2026-12-13T00:00:00Z',
          if (imageUrl != null) 'image_url': imageUrl,
          if (series != null) 'series': series,
        };

    test('uses variant image_url when present', () {
      final variant = Variant.fromJson(
        baseVariant(
          imageUrl: ' https://example.supabase.co/storage/v1/object/public/product-images/a.webp ',
          series: {'hero_image_url': 'https://example.supabase.co/series/fallback.webp'},
        ),
      );

      expect(
        variant.imageUrl,
        'https://example.supabase.co/storage/v1/object/public/product-images/a.webp',
      );
    });

    test('falls back to series hero_image_url when variant image_url is null or blank', () {
      final variant = Variant.fromJson(
        baseVariant(
          imageUrl: '   ',
          series: {'hero_image_url': 'https://example.supabase.co/series/fallback.webp'},
        ),
      );

      expect(variant.imageUrl, 'https://example.supabase.co/series/fallback.webp');
    });

    test('returns null when both variant and series images are blank or missing', () {
      final variant = Variant.fromJson(
        baseVariant(
          imageUrl: '',
          series: {'hero_image_url': '  '},
        ),
      );

      expect(variant.imageUrl, isNull);
    });

    test('exposes product-images bucket constant on AppConfig', () {
      expect(AppConfig.bucketProductImages, 'product-images');
    });
  });
}
