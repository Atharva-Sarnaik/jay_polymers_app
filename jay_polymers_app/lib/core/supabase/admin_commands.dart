import 'supabase_client.dart';

/// Require a returned row for updates. A filtered-out write must not look successful.
abstract final class AdminCommands {
  static Future<void> saveBrand(String? id, String name, String? logo) async {
    final fields = {'name': name, 'logo_url': logo};
    if (id == null) {
      await supabase.from('brands').insert(fields);
    } else {
      await supabase
          .from('brands')
          .update(fields)
          .eq('id', id)
          .select('id')
          .single();
    }
  }

  static Future<void> saveSeries(
    String? id,
    String brandId,
    String name,
    String? image,
    String category,
  ) async {
    final fields = {
      'name': name,
      'hero_image_url': image,
      'category': category,
    };
    if (id == null) {
      await supabase.from('series').insert({...fields, 'brand_id': brandId});
    } else {
      // Migration 015 propagates the image in this same transaction.
      await supabase
          .from('series')
          .update(fields)
          .eq('id', id)
          .select('id')
          .single();
    }
  }

  static Future<void> saveCustomer(
    String? id,
    Map<String, dynamic> fields,
  ) async {
    if (id == null) {
      await supabase.from('customers').insert(fields);
    } else {
      await supabase
          .from('customers')
          .update(fields)
          .eq('id', id)
          .select('id')
          .single();
    }
  }

  static Future<void> setActive(String id, bool active) => saveCustomer(id, {
    'is_active': active,
    'lifecycle_state': active ? 'ACTIVE' : 'DISABLED',
  });

  static Future<void> assign(String customer, String rep, bool enabled) async {
    final table = supabase.from('employee_customer_assignments');
    if (enabled) {
      await table.insert({
        'employee_id': rep,
        'customer_id': customer,
        'assigned_by': supabase.auth.currentUser!.id,
      });
    } else {
      await table
          .delete()
          .eq('employee_id', rep)
          .eq('customer_id', customer)
          .select('customer_id')
          .single();
    }
  }
}
