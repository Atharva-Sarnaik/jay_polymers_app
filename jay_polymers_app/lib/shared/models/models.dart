// ─────────────────────────────────────────────────────────────
// models.dart — Core data models (plain Dart classes)
// These mirror the Supabase schema and are used throughout.
// ─────────────────────────────────────────────────────────────

class Brand {
  final String id;
  final String name;
  final String? logoUrl;
  final DateTime createdAt;

  const Brand({required this.id, required this.name, this.logoUrl, required this.createdAt});

  factory Brand.fromJson(Map<String, dynamic> j) => Brand(
        id: j['id'] as String,
        name: j['name'] as String,
        logoUrl: j['logo_url'] as String?,
        createdAt: DateTime.parse(j['created_at'] as String),
      );

  Map<String, dynamic> toInsertJson() => {'name': name, 'logo_url': logoUrl};
}

class CatalogCategory {
  final String id;
  final String brandId;
  final String? systemKey;
  final String name;
  final String? description;
  final String? imageUrl;
  final String? iconKey;
  final int sortOrder;
  final bool isPublished;
  final int catalogVersion;
  final int productCount;
  final double? configuredDiscountPct;
  final int? configuredDiscountRevision;
  final String? discountDisplayLabel;

  const CatalogCategory({
    required this.id,
    required this.brandId,
    this.systemKey,
    required this.name,
    this.description,
    this.imageUrl,
    this.iconKey,
    this.sortOrder = 100,
    this.isPublished = true,
    this.catalogVersion = 1,
    this.productCount = 0,
    this.configuredDiscountPct,
    this.configuredDiscountRevision,
    this.discountDisplayLabel,
  });

  bool get isAllProducts => systemKey == 'ALL';
  bool get isPipes => systemKey == 'PIPES';
  bool get isFittings => systemKey == 'FITTINGS';
  bool get isSystemCategory => systemKey != null && systemKey!.isNotEmpty;
  bool get isCustom => !isSystemCategory;

  factory CatalogCategory.fromJson(Map<String, dynamic> j) => CatalogCategory(
        id: j['id'] as String,
        brandId: j['brand_id'] as String,
        systemKey: j['system_key'] as String?,
        name: j['name'] as String,
        description: j['description'] as String?,
        imageUrl: j['image_url'] as String?,
        iconKey: j['icon_key'] as String?,
        sortOrder: (j['sort_order'] as num?)?.toInt() ?? 100,
        isPublished: j['is_published'] as bool? ?? true,
        catalogVersion: (j['catalog_version'] as num?)?.toInt() ?? 1,
        productCount: (j['product_count'] as num?)?.toInt() ?? 0,
        configuredDiscountPct: (j['configured_discount_pct'] as num?)?.toDouble(),
        configuredDiscountRevision:
            (j['configured_discount_revision'] as num?)?.toInt(),
        discountDisplayLabel: j['discount_display_label'] as String?,
      );
}

class CategoryDiscountEntry {
  final String id;
  final String categoryId;
  final double ratePct;
  final int pricingRevision;
  final DateTime effectiveFrom;
  final DateTime? expiresAt;
  final bool isActive;
  final DateTime? removedAt;
  final String rateState;

  const CategoryDiscountEntry({
    required this.id,
    required this.categoryId,
    required this.ratePct,
    required this.pricingRevision,
    required this.effectiveFrom,
    this.expiresAt,
    this.isActive = true,
    this.removedAt,
    this.rateState = 'Previous',
  });

  factory CategoryDiscountEntry.fromJson(Map<String, dynamic> j) =>
      CategoryDiscountEntry(
        id: j['id'] as String,
        categoryId: j['category_id'] as String,
        ratePct: (j['rate_pct'] as num).toDouble(),
        pricingRevision: (j['pricing_revision'] as num?)?.toInt() ?? 0,
        effectiveFrom: DateTime.parse(j['effective_from'] as String),
        expiresAt: j['expires_at'] != null
            ? DateTime.tryParse(j['expires_at'] as String)
            : null,
        isActive: j['is_active'] as bool? ?? true,
        removedAt: j['removed_at'] != null
            ? DateTime.tryParse(j['removed_at'] as String)
            : null,
        rateState: j['rate_state'] as String? ?? 'Previous',
      );
}

class Series {
  static const List<String> categories = ['Pipes', 'Fittings'];

  final String id;
  final String brandId;
  final String name;
  final String? heroImageUrl;
  final String category;
  final DateTime createdAt;
  final int? productCount;

  const Series({
    required this.id,
    required this.brandId,
    required this.name,
    this.heroImageUrl,
    this.category = 'Fittings',
    required this.createdAt,
    this.productCount,
  });

  factory Series.fromJson(Map<String, dynamic> j) => Series(
        id: j['id'] as String,
        brandId: j['brand_id'] as String,
        name: j['name'] as String,
        heroImageUrl: j['hero_image_url'] as String?,
        category: (j['category'] as String?) == 'Pipes' ? 'Pipes' : 'Fittings',
        createdAt: DateTime.parse(j['created_at'] as String),
        productCount: (j['product_count'] as num?)?.toInt(),
      );

  /// Infer default category from series name for bulk imports.
  static String inferCategory(String seriesName) {
    final lower = seriesName.toLowerCase();
    const fittingKeywords = [
      'cock',
      'grommet',
      'grovmet',
      'clip',
      'bend',
      'collar',
      'nipple',
      'flange',
      'connector',
      'connet',
      'valve',
      'saddle',
      'elbow',
      'tee',
      'coupler',
      'reducer',
      'cap',
      'joint',
      'union',
      'joiner',
      'take off',
    ];
    if (lower.contains('pipe') && !fittingKeywords.any(lower.contains)) {
      return 'Pipes';
    }
    return 'Fittings';
  }
}

class Variant {
  final int catalogVersion;
  final String? catalogBrand;
  final String? catalogSeries;
  final String? sku;
  final String id;
  final String seriesId;
  final String name;
  final double mrp;
  final int stdPkgQty;
  final int boxPkgQty;
  final String? hsnCode;
  final String? imageUrl;
  final bool isActive;
  final String? tallyStockItemName;
  final String? tallyGuid;
  final String tallyUnit;
  final double gstRatePct;
  final double stockQty;
  final DateTime createdAt;
  // Denormalized for display
  final double currentDiscountRate;
  final List<SpecAttribute> specs;
  final List<String> categoryIds;

  const Variant({
    this.catalogVersion=1,
    this.catalogBrand,
    this.catalogSeries,
    this.sku,
    required this.id,
    required this.seriesId,
    required this.name,
    required this.mrp,
    this.stdPkgQty = 1,
    this.boxPkgQty = 1,
    this.hsnCode,
    this.imageUrl,
    this.isActive = true,
    this.tallyStockItemName,
    this.tallyGuid,
    this.tallyUnit = 'Nos',
    this.gstRatePct = 18.0,
    this.stockQty = 0,
    required this.createdAt,
    this.currentDiscountRate = 0,
    this.specs = const [],
    this.categoryIds = const [],
  });

  static String? _nonEmpty(dynamic value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  factory Variant.fromJson(Map<String, dynamic> j) => Variant(
        catalogVersion: (j['catalog_version'] as num?)?.toInt()??1,
        catalogBrand:j['series']?['brands']?['name'] as String?,
        catalogSeries:j['series']?['name'] as String?,
        sku:_nonEmpty(j['sku']),
        id: j['id'] as String,
        seriesId: j['series_id'] as String,
        name: j['name'] as String,
        mrp: (j['mrp'] as num).toDouble(),
        stdPkgQty: j['std_pkg_qty'] as int? ?? 1,
        boxPkgQty: j['box_pkg_qty'] as int? ?? 1,
        hsnCode: j['hsn_code'] as String?,
        imageUrl: _nonEmpty(j['image_url']) ??
            (j['series'] is Map ? _nonEmpty(j['series']['hero_image_url']) : null),
        isActive: j['is_active'] as bool? ?? true,
        tallyStockItemName: j['tally_stock_item_name'] as String?,
        tallyGuid: j['tally_guid'] as String?,
        tallyUnit: j['tally_unit'] as String? ?? 'Nos',
        gstRatePct: (j['gst_rate_pct'] as num?)?.toDouble() ?? 18.0,
        stockQty: (j['stock_qty'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.parse(j['created_at'] as String),
        currentDiscountRate: (j['current_discount_rate'] as num?)?.toDouble() ?? 0,
        specs: (j['variant_spec_attributes'] as List<dynamic>? ?? [])
            .map((s) => SpecAttribute.fromJson(s as Map<String, dynamic>))
            .toList(),
        categoryIds: (j['category_ids'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );

  double get discountedMrp => mrp * (1 - currentDiscountRate / 100);
}

class SpecAttribute {
  final String id;
  final String variantId;
  final String key;
  final String value;
  final int sortOrder;

  const SpecAttribute({
    required this.id,
    required this.variantId,
    required this.key,
    required this.value,
    this.sortOrder = 0,
  });

  factory SpecAttribute.fromJson(Map<String, dynamic> j) => SpecAttribute(
        id: j['id'] as String,
        variantId: j['variant_id'] as String,
        key: j['key'] as String,
        value: j['value'] as String,
        sortOrder: j['sort_order'] as int? ?? 0,
      );
}

class DiscountRateEntry {
  final String id;
  final String variantId;
  final double ratePct;
  final DateTime effectiveFrom;
  final String rateState;
  final int pricingRevision;
  final bool isActive;
  final DateTime? removedAt;
  final String sourceKind;

  const DiscountRateEntry({
    required this.id,
    required this.variantId,
    required this.ratePct,
    required this.effectiveFrom,
    this.rateState = 'Previous',
    this.pricingRevision = 0,
    this.isActive = true,
    this.removedAt,
    this.sourceKind = 'PRODUCT',
  });

  factory DiscountRateEntry.fromJson(Map<String, dynamic> j) => DiscountRateEntry(
        id: j['id'] as String,
        variantId: j['variant_id'] as String,
        ratePct: (j['rate_pct'] as num).toDouble(),
        effectiveFrom: DateTime.parse(j['effective_from'] as String),
        rateState: j['rate_state'] as String? ?? 'Previous',
        pricingRevision: (j['pricing_revision'] as num?)?.toInt() ?? 0,
        isActive: j['is_active'] as bool? ?? true,
        removedAt: j['removed_at'] != null
            ? DateTime.tryParse(j['removed_at'] as String)
            : null,
        sourceKind: j['source_kind'] as String? ?? 'PRODUCT',
      );
}

class Customer {
  final String id;
  final String name;
  final String? phone;
  final String? email;
  final String? address;
  final String? gstin;
  final bool isActive;
  final double creditLimit;
  final bool isUnlimitedCredit;
  final String? tallyLedgerName;
  final String? tallyGuid;
  final String? createdByEmployeeId;
  final String? creatorName;
  final String? stateCode;
  final String gstRegistrationType;

  const Customer({
    required this.id,
    required this.name,
    this.phone,
    this.email,
    this.address,
    this.gstin,
    this.isActive = true,
    this.creditLimit = 0,
    this.isUnlimitedCredit = true,
    this.tallyLedgerName,
    this.tallyGuid,
    this.createdByEmployeeId,
    this.creatorName,
    this.stateCode,
    this.gstRegistrationType = 'UNKNOWN',
  });

  factory Customer.fromJson(Map<String, dynamic> j) {
    String? cName;
    if (j['profiles'] != null && j['profiles'] is Map) {
      cName = (j['profiles'] as Map)['full_name'] as String?;
    }
    final parsedLimit = (j['credit_limit'] as num?)?.toDouble() ?? 0;
    return Customer(
      id: j['id'] as String,
      name: j['name'] as String,
      phone: j['phone'] as String?,
      email: j['email'] as String?,
      address: j['address'] as String?,
      gstin: j['gstin'] as String?,
      isActive: j['is_active'] as bool? ?? true,
      creditLimit: parsedLimit,
      isUnlimitedCredit: j['is_unlimited_credit'] as bool? ?? (parsedLimit <= 0),
      tallyLedgerName: j['tally_ledger_name'] as String?,
      tallyGuid: j['tally_guid'] as String?,
      createdByEmployeeId: j['created_by_employee_id'] as String?,
      creatorName: cName,
      stateCode: j['state_code'] as String?,
      gstRegistrationType: j['gst_registration_type'] as String? ?? 'UNKNOWN',
    );
  }
}

class Order {
  final String id;
  final String customerId;
  final String? employeeId;
  final String status;
  final double? orderDiscountPct;
  final String? chitPdfUrl;
  final String? invoicePdfUrl;
  final String? invoiceNumber;
  final String paymentStatus;
  final double paidAmount;
  final int creditPaise;
  final int? outstandingPaise;
  final DateTime? dispatchedAt;
  final String? tallyVoucherNumber;
  final String? tallyVoucherGuid;
  final String? tallyMasterId;
  final String tallySyncStatus;
  final String? tallySyncError;
  final String? invoiceStage;
  final String? issuanceAttemptId;
  final Map<String, dynamic>? issuanceSnapshot;
  final DateTime? invoicedAt;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int currentPriceRevision;
  final int? acceptedPayablePaise;
  final int? payablePaise;
  final int? taxablePaise;
  final int? totalTaxPaise;
  final int? cgstPaise;
  final int? sgstPaise;
  final int? igstPaise;
  final int? roundOffPaise;
  final String? taxRegime;
  final DateTime? businessDate;
  final String orderOrigin;
  // Denormalized
  final String? customerName;
  final String? employeeName;
  final List<OrderLineItem> lineItems;

  const Order({
    required this.id,
    required this.customerId,
    this.employeeId,
    required this.status,
    this.orderDiscountPct,
    this.chitPdfUrl,
    this.invoicePdfUrl,
    this.invoiceNumber,
    this.paymentStatus = 'UNPAID',
    this.paidAmount = 0,
    this.creditPaise = 0,
    this.outstandingPaise,
    this.dispatchedAt,
    this.tallyVoucherNumber,
    this.tallyVoucherGuid,
    this.tallyMasterId,
    this.tallySyncStatus = 'NOT_POSTED',
    this.tallySyncError,
    this.invoiceStage,
    this.issuanceAttemptId,
    this.issuanceSnapshot,
    this.invoicedAt,
    required this.createdAt,
    required this.updatedAt,
    this.currentPriceRevision = 1,
    this.acceptedPayablePaise,
    this.payablePaise,
    this.taxablePaise,
    this.totalTaxPaise,
    this.cgstPaise,
    this.sgstPaise,
    this.igstPaise,
    this.roundOffPaise,
    this.taxRegime,
    this.businessDate,
    this.orderOrigin = 'STANDARD',
    this.customerName,
    this.employeeName,
    this.lineItems = const [],
  });

  factory Order.fromJson(Map<String, dynamic> j) => Order(
        id: j['id'] as String,
        customerId: j['customer_id'] as String,
        employeeId: j['employee_id'] as String?,
        status: j['status'] as String,
        orderDiscountPct: (j['order_discount_pct'] as num?)?.toDouble(),
        chitPdfUrl: j['chit_pdf_url'] as String?,
        invoicePdfUrl: j['invoice_pdf_url'] as String?,
        invoiceNumber: j['invoice_number'] as String?,
        paymentStatus: j['payment_status'] as String? ?? 'UNPAID',
        creditPaise: (j['credit_paise'] as num?)?.toInt() ?? 0,
        outstandingPaise: (j['outstanding_paise'] as num?)?.toInt(),
        dispatchedAt: DateTime.tryParse(j['dispatched_at'] as String? ?? ''),
        paidAmount: (j['paid_amount'] as num?)?.toDouble() ?? 0,
        tallyVoucherNumber: j['tally_voucher_number'] as String?,
        tallyVoucherGuid: j['tally_voucher_guid'] as String?,
        tallyMasterId: j['tally_master_id'] as String?,
        tallySyncStatus: j['tally_sync_status'] as String? ?? 'NOT_POSTED',
        tallySyncError: j['tally_sync_error'] as String?,
        invoiceStage:j['invoice_stage'] as String?,
        issuanceAttemptId: j['issuance_attempt_id'] as String?,
        issuanceSnapshot: j['issuance_snapshot'] is Map<String, dynamic>
            ? j['issuance_snapshot'] as Map<String, dynamic>
            : null,
        invoicedAt: j['invoiced_at'] != null
            ? DateTime.tryParse(j['invoiced_at'] as String)
            : null,
        createdAt: DateTime.parse(j['created_at'] as String),
        updatedAt: DateTime.parse(j['updated_at'] as String),
        currentPriceRevision: (j['current_price_revision'] as num?)?.toInt() ?? 1,
        acceptedPayablePaise: (j['accepted_payable_paise'] as num?)?.toInt(),
        payablePaise: (j['payable_paise'] as num?)?.toInt(),
        taxablePaise: (j['taxable_paise'] as num?)?.toInt(),
        totalTaxPaise: (j['total_tax_paise'] as num?)?.toInt(),
        cgstPaise: (j['cgst_paise'] as num?)?.toInt(),
        sgstPaise: (j['sgst_paise'] as num?)?.toInt(),
        igstPaise: (j['igst_paise'] as num?)?.toInt(),
        roundOffPaise: (j['round_off_paise'] as num?)?.toInt(),
        taxRegime: j['tax_regime'] as String?,
        businessDate: j['business_date'] != null
            ? DateTime.tryParse(j['business_date'] as String)
            : null,
        orderOrigin: j['order_origin'] as String? ?? 'STANDARD',
        customerName: j['customers']?['name'] as String?,
        employeeName: j['profiles']?['full_name'] as String?,
        lineItems: (j['order_line_items'] as List<dynamic>? ?? [])
            .map((l) => OrderLineItem.fromJson(l as Map<String, dynamic>))
            .toList(),
      );
}

class OrderLineItem {
  final String id;
  final String orderId;
  final String variantId;
  final int qty;
  final double mrpSnapshot;
  final double stdDiscountRateSnapshot;
  final double additionalDiscountRate;
  final double? effectiveUnitPrice;
  final double? lineTotal;
  // Denormalized
  final String? variantName;
  final String? seriesName;
  final String? brandName;
  final String? hsnCode;
  final String? stockNotice;
  final String? unitSnapshot;
  final double gstRatePct;
  final int? lineTaxablePaise;
  final int? lineTaxPaise;
  final int? lineTotalPaise;

  const OrderLineItem({
    required this.id,
    required this.orderId,
    required this.variantId,
    required this.qty,
    required this.mrpSnapshot,
    this.stdDiscountRateSnapshot = 0,
    this.additionalDiscountRate = 0,
    this.effectiveUnitPrice,
    this.lineTotal,
    this.variantName,
    this.seriesName,
    this.brandName,
    this.hsnCode,
    this.stockNotice,
    this.unitSnapshot,
    this.gstRatePct = 18.0,
    this.lineTaxablePaise,
    this.lineTaxPaise,
    this.lineTotalPaise,
  });

  factory OrderLineItem.fromJson(Map<String, dynamic> j) => OrderLineItem(
        id: j['id'] as String,
        orderId: j['order_id'] as String,
        variantId: j['variant_id'] as String,
        qty: j['qty'] as int,
        mrpSnapshot: (j['mrp_snapshot'] as num).toDouble(),
        stdDiscountRateSnapshot: (j['std_discount_rate_snapshot'] as num?)?.toDouble() ?? 0,
        additionalDiscountRate: (j['additional_discount_rate'] as num?)?.toDouble() ?? 0,
        effectiveUnitPrice: (j['effective_unit_price'] as num?)?.toDouble(),
        lineTotal: (j['line_total'] as num?)?.toDouble(),
        variantName: (j['variant_name_snapshot'] as String?) ?? (j['variants']?['name'] as String?),
        seriesName: (j['series_name_snapshot'] as String?) ?? (j['variants']?['series']?['name'] as String?),
        brandName: (j['brand_name_snapshot'] as String?) ?? (j['variants']?['series']?['brands']?['name'] as String?),
        hsnCode: (j['hsn_code_snapshot'] as String?) ?? (j['variants']?['hsn_code'] as String?),
        stockNotice: j['stock_notice'] as String?,
        unitSnapshot: j['unit_snapshot'] as String?,
        gstRatePct: (j['gst_rate_pct_snapshot'] as num?)?.toDouble() ??
            (j['variants']?['gst_rate_pct'] as num?)?.toDouble() ??
            18.0,
        lineTaxablePaise: (j['line_taxable_paise'] as num?)?.toInt(),
        lineTaxPaise: (j['line_tax_paise'] as num?)?.toInt(),
        lineTotalPaise: (j['line_total_paise'] as num?)?.toInt(),
      );

  /// Computed effective price (before order-level discount)
  double get computedUnitPrice =>
      mrpSnapshot * (1 - stdDiscountRateSnapshot / 100) * (1 - additionalDiscountRate / 100);

  double get computedLineTotal => computedUnitPrice * qty;
}

// ── Cart item (in-memory, before submission) ──────────────────

class CartItem {
  final Variant variant;
  int qty;
  final String? lineId;

  CartItem({required this.variant, this.qty = 1, this.lineId});
}

class TallyConfig {
  final String id;
  final String host;
  final String companyName;
  final String salesVoucherType;
  final String salesLedgerName;
  final String cgstLedgerName;
  final String sgstLedgerName;
  final String igstLedgerName;
  final String roundOffLedgerName;
  final bool isEnabled;
  final String? issuerMode;
  final int? configVersion;
  final String? standaloneAuthorizedBy;
  final bool workerModeEnabled;
  final bool directClientTallyDisabled;
  final String? companyGuid;
  final String? expectedFyStart;
  final DateTime? updatedAt;

  const TallyConfig({
    required this.id,
    this.host = 'http://localhost:9000',
    this.companyName = 'Jay Polymers',
    this.salesVoucherType = 'Sales',
    this.salesLedgerName = 'Sales GST',
    this.cgstLedgerName = 'CGST',
    this.sgstLedgerName = 'SGST',
    this.igstLedgerName = 'IGST',
    this.roundOffLedgerName = 'Round Off',
    this.isEnabled = true,
    this.issuerMode,
    this.configVersion,
    this.standaloneAuthorizedBy,
    this.workerModeEnabled = false,
    this.directClientTallyDisabled = false,
    this.companyGuid,
    this.expectedFyStart,
    this.updatedAt,
  });

  factory TallyConfig.fromJson(Map<String, dynamic> j) => TallyConfig(
        id: j['id'] as String,
        host: j['host'] as String? ?? 'http://localhost:9000',
        companyName: j['company_name'] as String? ?? 'Jay Polymers',
        salesVoucherType: j['sales_voucher_type'] as String? ?? 'Sales',
        salesLedgerName: j['sales_ledger_name'] as String? ?? 'Sales GST',
        cgstLedgerName: j['cgst_ledger_name'] as String? ?? 'CGST',
        sgstLedgerName: j['sgst_ledger_name'] as String? ?? 'SGST',
        igstLedgerName: j['igst_ledger_name'] as String? ?? 'IGST',
        roundOffLedgerName: j['round_off_ledger_name'] as String? ?? 'Round Off',
        isEnabled: j['is_enabled'] as bool? ?? true,
        issuerMode: j['issuer_mode'] as String?,
        configVersion: (j['config_version'] as num?)?.toInt(),
        standaloneAuthorizedBy: j['standalone_authorized_by'] as String?,
        workerModeEnabled: j['worker_mode_enabled'] as bool? ?? false,
        directClientTallyDisabled: j['direct_client_tally_disabled'] as bool? ?? false,
        companyGuid: j['company_guid'] as String?,
        expectedFyStart: j['expected_fy_start'] as String?,
        updatedAt: j['updated_at'] != null
            ? DateTime.tryParse(j['updated_at'] as String)
            : null,
      );

  TallyConfig copyWith({
    String? host,
    String? companyName,
    String? salesVoucherType,
    String? salesLedgerName,
    String? cgstLedgerName,
    String? sgstLedgerName,
    String? igstLedgerName,
    String? roundOffLedgerName,
    bool? isEnabled,
    String? issuerMode,
    int? configVersion,
    String? standaloneAuthorizedBy,
    bool? workerModeEnabled,
    bool? directClientTallyDisabled,
    String? companyGuid,
    String? expectedFyStart,
    DateTime? updatedAt,
  }) =>
      TallyConfig(
        id: id,
        host: host ?? this.host,
        companyName: companyName ?? this.companyName,
        salesVoucherType: salesVoucherType ?? this.salesVoucherType,
        salesLedgerName: salesLedgerName ?? this.salesLedgerName,
        cgstLedgerName: cgstLedgerName ?? this.cgstLedgerName,
        sgstLedgerName: sgstLedgerName ?? this.sgstLedgerName,
        igstLedgerName: igstLedgerName ?? this.igstLedgerName,
        roundOffLedgerName: roundOffLedgerName ?? this.roundOffLedgerName,
        isEnabled: isEnabled ?? this.isEnabled,
        issuerMode: issuerMode ?? this.issuerMode,
        configVersion: configVersion ?? this.configVersion,
        standaloneAuthorizedBy: standaloneAuthorizedBy ?? this.standaloneAuthorizedBy,
        workerModeEnabled: workerModeEnabled ?? this.workerModeEnabled,
        directClientTallyDisabled: directClientTallyDisabled ?? this.directClientTallyDisabled,
        companyGuid: companyGuid ?? this.companyGuid,
        expectedFyStart: expectedFyStart ?? this.expectedFyStart,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toUpdateJson() => {
        'host': host,
        'company_name': companyName,
        'sales_voucher_type': salesVoucherType,
        'sales_ledger_name': salesLedgerName,
        'cgst_ledger_name': cgstLedgerName,
        'sgst_ledger_name': sgstLedgerName,
        'igst_ledger_name': igstLedgerName,
        'round_off_ledger_name': roundOffLedgerName,
        'is_enabled': isEnabled,
        'updated_at': DateTime.now().toIso8601String(),
      };
}

class AppSettings {
  final String id;
  final String companyName;
  final String sellerGstin;
  final String? sellerStateCode;
  final String businessTimezone;
  final String sellerAddress;
  final String sellerPhone;
  final String sellerEmail;
  final String invoicePrefix;
  final String invoiceTerms;
  final double defaultGstRatePct;
  final bool roundOffEnabled;
  final double maxAccountantDiscountPct;
  final bool allowDiscountStacking;
  final bool enforcePkgMultiples;
  final bool requireChitBeforeInvoice;
  final bool enforceCreditLimit;
  final bool autoApproveCustomers;
  final bool customerSelfOrderEnabled;
  final bool customerShowDiscounts;
  final int settingsVersion;

  const AppSettings({
    required this.id,
    this.companyName = 'Jay Polymers',
    this.sellerGstin = '',
    this.sellerStateCode,
    this.businessTimezone = 'Asia/Kolkata',
    this.sellerAddress = '',
    this.sellerPhone = '',
    this.sellerEmail = '',
    this.invoicePrefix = 'JP',
    this.invoiceTerms = 'Goods once sold will not be taken back.',
    this.defaultGstRatePct = 18.0,
    this.roundOffEnabled = true,
    this.maxAccountantDiscountPct = 100.0,
    this.allowDiscountStacking = false,
    this.enforcePkgMultiples = false,
    this.requireChitBeforeInvoice = true,
    this.enforceCreditLimit = false,
    this.autoApproveCustomers = false,
    this.customerSelfOrderEnabled = true,
    this.customerShowDiscounts = true,
    this.settingsVersion = 1,
  });

  factory AppSettings.fromJson(Map<String, dynamic> j) => AppSettings(
        id: j['id'] as String? ?? '',
        companyName: j['company_name'] as String? ?? 'Jay Polymers',
        sellerGstin: j['seller_gstin'] as String? ?? '',
        sellerStateCode: j['seller_state_code'] as String?,
        businessTimezone: j['business_timezone'] as String? ?? 'Asia/Kolkata',
        sellerAddress: j['seller_address'] as String? ?? '',
        sellerPhone: j['seller_phone'] as String? ?? '',
        sellerEmail: j['seller_email'] as String? ?? '',
        invoicePrefix: j['invoice_prefix'] as String? ?? 'JP',
        invoiceTerms: j['invoice_terms'] as String? ?? 'Goods once sold will not be taken back.',
        defaultGstRatePct: (j['default_gst_rate_pct'] as num?)?.toDouble() ?? 18.0,
        roundOffEnabled: j['round_off_enabled'] as bool? ?? true,
        maxAccountantDiscountPct: (j['max_accountant_discount_pct'] as num?)?.toDouble() ?? 100.0,
        allowDiscountStacking: j['allow_discount_stacking'] as bool? ?? false,
        enforcePkgMultiples: j['enforce_pkg_multiples'] as bool? ?? false,
        requireChitBeforeInvoice: j['require_chit_before_invoice'] as bool? ?? true,
        enforceCreditLimit: j['enforce_credit_limit'] as bool? ?? false,
        autoApproveCustomers: j['auto_approve_customers'] as bool? ?? false,
        customerSelfOrderEnabled: j['customer_self_order_enabled'] as bool? ?? true,
        customerShowDiscounts: j['customer_show_discounts'] as bool? ?? true,
        settingsVersion: (j['settings_version'] as num?)?.toInt() ?? 1,
      );

  Map<String, dynamic> toUpdateJson({String? updatedBy}) => {
        'company_name': companyName,
        'seller_gstin': sellerGstin,
        'seller_address': sellerAddress,
        'seller_phone': sellerPhone,
        'seller_email': sellerEmail,
        'invoice_prefix': invoicePrefix,
        'invoice_terms': invoiceTerms,
        'default_gst_rate_pct': defaultGstRatePct,
        'round_off_enabled': roundOffEnabled,
        'max_accountant_discount_pct': maxAccountantDiscountPct,
        'allow_discount_stacking': allowDiscountStacking,
        'enforce_pkg_multiples': enforcePkgMultiples,
        'require_chit_before_invoice': requireChitBeforeInvoice,
        'enforce_credit_limit': enforceCreditLimit,
        'auto_approve_customers': autoApproveCustomers,
        'customer_self_order_enabled': customerSelfOrderEnabled,
        'customer_show_discounts': customerShowDiscounts,
        'updated_at': DateTime.now().toIso8601String(),
        if (updatedBy != null) 'updated_by': updatedBy,
      };
}
