// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'local_database.dart';

// ignore_for_file: type=lint
class $LocalBrandsTable extends LocalBrands
    with TableInfo<$LocalBrandsTable, LocalBrand> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalBrandsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _logoUrlMeta = const VerificationMeta(
    'logoUrl',
  );
  @override
  late final GeneratedColumn<String> logoUrl = GeneratedColumn<String>(
    'logo_url',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _cachedAtMeta = const VerificationMeta(
    'cachedAt',
  );
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
    'cached_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  @override
  List<GeneratedColumn> get $columns => [id, name, logoUrl, cachedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_brands';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalBrand> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('logo_url')) {
      context.handle(
        _logoUrlMeta,
        logoUrl.isAcceptableOrUnknown(data['logo_url']!, _logoUrlMeta),
      );
    }
    if (data.containsKey('cached_at')) {
      context.handle(
        _cachedAtMeta,
        cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalBrand map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalBrand(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      logoUrl: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}logo_url'],
      ),
      cachedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}cached_at'],
      )!,
    );
  }

  @override
  $LocalBrandsTable createAlias(String alias) {
    return $LocalBrandsTable(attachedDatabase, alias);
  }
}

class LocalBrand extends DataClass implements Insertable<LocalBrand> {
  final String id;
  final String name;
  final String? logoUrl;
  final DateTime cachedAt;
  const LocalBrand({
    required this.id,
    required this.name,
    this.logoUrl,
    required this.cachedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    if (!nullToAbsent || logoUrl != null) {
      map['logo_url'] = Variable<String>(logoUrl);
    }
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  LocalBrandsCompanion toCompanion(bool nullToAbsent) {
    return LocalBrandsCompanion(
      id: Value(id),
      name: Value(name),
      logoUrl: logoUrl == null && nullToAbsent
          ? const Value.absent()
          : Value(logoUrl),
      cachedAt: Value(cachedAt),
    );
  }

  factory LocalBrand.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalBrand(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      logoUrl: serializer.fromJson<String?>(json['logoUrl']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'name': serializer.toJson<String>(name),
      'logoUrl': serializer.toJson<String?>(logoUrl),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  LocalBrand copyWith({
    String? id,
    String? name,
    Value<String?> logoUrl = const Value.absent(),
    DateTime? cachedAt,
  }) => LocalBrand(
    id: id ?? this.id,
    name: name ?? this.name,
    logoUrl: logoUrl.present ? logoUrl.value : this.logoUrl,
    cachedAt: cachedAt ?? this.cachedAt,
  );
  LocalBrand copyWithCompanion(LocalBrandsCompanion data) {
    return LocalBrand(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      logoUrl: data.logoUrl.present ? data.logoUrl.value : this.logoUrl,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalBrand(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('logoUrl: $logoUrl, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, name, logoUrl, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalBrand &&
          other.id == this.id &&
          other.name == this.name &&
          other.logoUrl == this.logoUrl &&
          other.cachedAt == this.cachedAt);
}

class LocalBrandsCompanion extends UpdateCompanion<LocalBrand> {
  final Value<String> id;
  final Value<String> name;
  final Value<String?> logoUrl;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const LocalBrandsCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.logoUrl = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalBrandsCompanion.insert({
    required String id,
    required String name,
    this.logoUrl = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       name = Value(name);
  static Insertable<LocalBrand> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<String>? logoUrl,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (logoUrl != null) 'logo_url': logoUrl,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalBrandsCompanion copyWith({
    Value<String>? id,
    Value<String>? name,
    Value<String?>? logoUrl,
    Value<DateTime>? cachedAt,
    Value<int>? rowid,
  }) {
    return LocalBrandsCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      logoUrl: logoUrl ?? this.logoUrl,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (logoUrl.present) {
      map['logo_url'] = Variable<String>(logoUrl.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalBrandsCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('logoUrl: $logoUrl, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalSeriesTable extends LocalSeries
    with TableInfo<$LocalSeriesTable, LocalSery> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalSeriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _brandIdMeta = const VerificationMeta(
    'brandId',
  );
  @override
  late final GeneratedColumn<String> brandId = GeneratedColumn<String>(
    'brand_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _heroImageUrlMeta = const VerificationMeta(
    'heroImageUrl',
  );
  @override
  late final GeneratedColumn<String> heroImageUrl = GeneratedColumn<String>(
    'hero_image_url',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _cachedAtMeta = const VerificationMeta(
    'cachedAt',
  );
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
    'cached_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    brandId,
    name,
    heroImageUrl,
    cachedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_series';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalSery> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('brand_id')) {
      context.handle(
        _brandIdMeta,
        brandId.isAcceptableOrUnknown(data['brand_id']!, _brandIdMeta),
      );
    } else if (isInserting) {
      context.missing(_brandIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('hero_image_url')) {
      context.handle(
        _heroImageUrlMeta,
        heroImageUrl.isAcceptableOrUnknown(
          data['hero_image_url']!,
          _heroImageUrlMeta,
        ),
      );
    }
    if (data.containsKey('cached_at')) {
      context.handle(
        _cachedAtMeta,
        cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalSery map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalSery(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      brandId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}brand_id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      heroImageUrl: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}hero_image_url'],
      ),
      cachedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}cached_at'],
      )!,
    );
  }

  @override
  $LocalSeriesTable createAlias(String alias) {
    return $LocalSeriesTable(attachedDatabase, alias);
  }
}

class LocalSery extends DataClass implements Insertable<LocalSery> {
  final String id;
  final String brandId;
  final String name;
  final String? heroImageUrl;
  final DateTime cachedAt;
  const LocalSery({
    required this.id,
    required this.brandId,
    required this.name,
    this.heroImageUrl,
    required this.cachedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['brand_id'] = Variable<String>(brandId);
    map['name'] = Variable<String>(name);
    if (!nullToAbsent || heroImageUrl != null) {
      map['hero_image_url'] = Variable<String>(heroImageUrl);
    }
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  LocalSeriesCompanion toCompanion(bool nullToAbsent) {
    return LocalSeriesCompanion(
      id: Value(id),
      brandId: Value(brandId),
      name: Value(name),
      heroImageUrl: heroImageUrl == null && nullToAbsent
          ? const Value.absent()
          : Value(heroImageUrl),
      cachedAt: Value(cachedAt),
    );
  }

  factory LocalSery.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalSery(
      id: serializer.fromJson<String>(json['id']),
      brandId: serializer.fromJson<String>(json['brandId']),
      name: serializer.fromJson<String>(json['name']),
      heroImageUrl: serializer.fromJson<String?>(json['heroImageUrl']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'brandId': serializer.toJson<String>(brandId),
      'name': serializer.toJson<String>(name),
      'heroImageUrl': serializer.toJson<String?>(heroImageUrl),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  LocalSery copyWith({
    String? id,
    String? brandId,
    String? name,
    Value<String?> heroImageUrl = const Value.absent(),
    DateTime? cachedAt,
  }) => LocalSery(
    id: id ?? this.id,
    brandId: brandId ?? this.brandId,
    name: name ?? this.name,
    heroImageUrl: heroImageUrl.present ? heroImageUrl.value : this.heroImageUrl,
    cachedAt: cachedAt ?? this.cachedAt,
  );
  LocalSery copyWithCompanion(LocalSeriesCompanion data) {
    return LocalSery(
      id: data.id.present ? data.id.value : this.id,
      brandId: data.brandId.present ? data.brandId.value : this.brandId,
      name: data.name.present ? data.name.value : this.name,
      heroImageUrl: data.heroImageUrl.present
          ? data.heroImageUrl.value
          : this.heroImageUrl,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalSery(')
          ..write('id: $id, ')
          ..write('brandId: $brandId, ')
          ..write('name: $name, ')
          ..write('heroImageUrl: $heroImageUrl, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, brandId, name, heroImageUrl, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalSery &&
          other.id == this.id &&
          other.brandId == this.brandId &&
          other.name == this.name &&
          other.heroImageUrl == this.heroImageUrl &&
          other.cachedAt == this.cachedAt);
}

class LocalSeriesCompanion extends UpdateCompanion<LocalSery> {
  final Value<String> id;
  final Value<String> brandId;
  final Value<String> name;
  final Value<String?> heroImageUrl;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const LocalSeriesCompanion({
    this.id = const Value.absent(),
    this.brandId = const Value.absent(),
    this.name = const Value.absent(),
    this.heroImageUrl = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalSeriesCompanion.insert({
    required String id,
    required String brandId,
    required String name,
    this.heroImageUrl = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       brandId = Value(brandId),
       name = Value(name);
  static Insertable<LocalSery> custom({
    Expression<String>? id,
    Expression<String>? brandId,
    Expression<String>? name,
    Expression<String>? heroImageUrl,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (brandId != null) 'brand_id': brandId,
      if (name != null) 'name': name,
      if (heroImageUrl != null) 'hero_image_url': heroImageUrl,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalSeriesCompanion copyWith({
    Value<String>? id,
    Value<String>? brandId,
    Value<String>? name,
    Value<String?>? heroImageUrl,
    Value<DateTime>? cachedAt,
    Value<int>? rowid,
  }) {
    return LocalSeriesCompanion(
      id: id ?? this.id,
      brandId: brandId ?? this.brandId,
      name: name ?? this.name,
      heroImageUrl: heroImageUrl ?? this.heroImageUrl,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (brandId.present) {
      map['brand_id'] = Variable<String>(brandId.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (heroImageUrl.present) {
      map['hero_image_url'] = Variable<String>(heroImageUrl.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalSeriesCompanion(')
          ..write('id: $id, ')
          ..write('brandId: $brandId, ')
          ..write('name: $name, ')
          ..write('heroImageUrl: $heroImageUrl, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalVariantsTable extends LocalVariants
    with TableInfo<$LocalVariantsTable, LocalVariant> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalVariantsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _seriesIdMeta = const VerificationMeta(
    'seriesId',
  );
  @override
  late final GeneratedColumn<String> seriesId = GeneratedColumn<String>(
    'series_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mrpMeta = const VerificationMeta('mrp');
  @override
  late final GeneratedColumn<double> mrp = GeneratedColumn<double>(
    'mrp',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _stdPkgQtyMeta = const VerificationMeta(
    'stdPkgQty',
  );
  @override
  late final GeneratedColumn<int> stdPkgQty = GeneratedColumn<int>(
    'std_pkg_qty',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1),
  );
  static const VerificationMeta _boxPkgQtyMeta = const VerificationMeta(
    'boxPkgQty',
  );
  @override
  late final GeneratedColumn<int> boxPkgQty = GeneratedColumn<int>(
    'box_pkg_qty',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1),
  );
  static const VerificationMeta _hsnCodeMeta = const VerificationMeta(
    'hsnCode',
  );
  @override
  late final GeneratedColumn<String> hsnCode = GeneratedColumn<String>(
    'hsn_code',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _currentDiscountRateMeta =
      const VerificationMeta('currentDiscountRate');
  @override
  late final GeneratedColumn<double> currentDiscountRate =
      GeneratedColumn<double>(
        'current_discount_rate',
        aliasedName,
        false,
        type: DriftSqlType.double,
        requiredDuringInsert: false,
        defaultValue: const Constant(0),
      );
  static const VerificationMeta _cachedAtMeta = const VerificationMeta(
    'cachedAt',
  );
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
    'cached_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    seriesId,
    name,
    mrp,
    stdPkgQty,
    boxPkgQty,
    hsnCode,
    currentDiscountRate,
    cachedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_variants';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalVariant> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('series_id')) {
      context.handle(
        _seriesIdMeta,
        seriesId.isAcceptableOrUnknown(data['series_id']!, _seriesIdMeta),
      );
    } else if (isInserting) {
      context.missing(_seriesIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('mrp')) {
      context.handle(
        _mrpMeta,
        mrp.isAcceptableOrUnknown(data['mrp']!, _mrpMeta),
      );
    } else if (isInserting) {
      context.missing(_mrpMeta);
    }
    if (data.containsKey('std_pkg_qty')) {
      context.handle(
        _stdPkgQtyMeta,
        stdPkgQty.isAcceptableOrUnknown(data['std_pkg_qty']!, _stdPkgQtyMeta),
      );
    }
    if (data.containsKey('box_pkg_qty')) {
      context.handle(
        _boxPkgQtyMeta,
        boxPkgQty.isAcceptableOrUnknown(data['box_pkg_qty']!, _boxPkgQtyMeta),
      );
    }
    if (data.containsKey('hsn_code')) {
      context.handle(
        _hsnCodeMeta,
        hsnCode.isAcceptableOrUnknown(data['hsn_code']!, _hsnCodeMeta),
      );
    }
    if (data.containsKey('current_discount_rate')) {
      context.handle(
        _currentDiscountRateMeta,
        currentDiscountRate.isAcceptableOrUnknown(
          data['current_discount_rate']!,
          _currentDiscountRateMeta,
        ),
      );
    }
    if (data.containsKey('cached_at')) {
      context.handle(
        _cachedAtMeta,
        cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalVariant map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalVariant(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      seriesId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}series_id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      mrp: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}mrp'],
      )!,
      stdPkgQty: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}std_pkg_qty'],
      )!,
      boxPkgQty: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}box_pkg_qty'],
      )!,
      hsnCode: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}hsn_code'],
      ),
      currentDiscountRate: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}current_discount_rate'],
      )!,
      cachedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}cached_at'],
      )!,
    );
  }

  @override
  $LocalVariantsTable createAlias(String alias) {
    return $LocalVariantsTable(attachedDatabase, alias);
  }
}

class LocalVariant extends DataClass implements Insertable<LocalVariant> {
  final String id;
  final String seriesId;
  final String name;
  final double mrp;
  final int stdPkgQty;
  final int boxPkgQty;
  final String? hsnCode;
  final double currentDiscountRate;
  final DateTime cachedAt;
  const LocalVariant({
    required this.id,
    required this.seriesId,
    required this.name,
    required this.mrp,
    required this.stdPkgQty,
    required this.boxPkgQty,
    this.hsnCode,
    required this.currentDiscountRate,
    required this.cachedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['series_id'] = Variable<String>(seriesId);
    map['name'] = Variable<String>(name);
    map['mrp'] = Variable<double>(mrp);
    map['std_pkg_qty'] = Variable<int>(stdPkgQty);
    map['box_pkg_qty'] = Variable<int>(boxPkgQty);
    if (!nullToAbsent || hsnCode != null) {
      map['hsn_code'] = Variable<String>(hsnCode);
    }
    map['current_discount_rate'] = Variable<double>(currentDiscountRate);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  LocalVariantsCompanion toCompanion(bool nullToAbsent) {
    return LocalVariantsCompanion(
      id: Value(id),
      seriesId: Value(seriesId),
      name: Value(name),
      mrp: Value(mrp),
      stdPkgQty: Value(stdPkgQty),
      boxPkgQty: Value(boxPkgQty),
      hsnCode: hsnCode == null && nullToAbsent
          ? const Value.absent()
          : Value(hsnCode),
      currentDiscountRate: Value(currentDiscountRate),
      cachedAt: Value(cachedAt),
    );
  }

  factory LocalVariant.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalVariant(
      id: serializer.fromJson<String>(json['id']),
      seriesId: serializer.fromJson<String>(json['seriesId']),
      name: serializer.fromJson<String>(json['name']),
      mrp: serializer.fromJson<double>(json['mrp']),
      stdPkgQty: serializer.fromJson<int>(json['stdPkgQty']),
      boxPkgQty: serializer.fromJson<int>(json['boxPkgQty']),
      hsnCode: serializer.fromJson<String?>(json['hsnCode']),
      currentDiscountRate: serializer.fromJson<double>(
        json['currentDiscountRate'],
      ),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'seriesId': serializer.toJson<String>(seriesId),
      'name': serializer.toJson<String>(name),
      'mrp': serializer.toJson<double>(mrp),
      'stdPkgQty': serializer.toJson<int>(stdPkgQty),
      'boxPkgQty': serializer.toJson<int>(boxPkgQty),
      'hsnCode': serializer.toJson<String?>(hsnCode),
      'currentDiscountRate': serializer.toJson<double>(currentDiscountRate),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  LocalVariant copyWith({
    String? id,
    String? seriesId,
    String? name,
    double? mrp,
    int? stdPkgQty,
    int? boxPkgQty,
    Value<String?> hsnCode = const Value.absent(),
    double? currentDiscountRate,
    DateTime? cachedAt,
  }) => LocalVariant(
    id: id ?? this.id,
    seriesId: seriesId ?? this.seriesId,
    name: name ?? this.name,
    mrp: mrp ?? this.mrp,
    stdPkgQty: stdPkgQty ?? this.stdPkgQty,
    boxPkgQty: boxPkgQty ?? this.boxPkgQty,
    hsnCode: hsnCode.present ? hsnCode.value : this.hsnCode,
    currentDiscountRate: currentDiscountRate ?? this.currentDiscountRate,
    cachedAt: cachedAt ?? this.cachedAt,
  );
  LocalVariant copyWithCompanion(LocalVariantsCompanion data) {
    return LocalVariant(
      id: data.id.present ? data.id.value : this.id,
      seriesId: data.seriesId.present ? data.seriesId.value : this.seriesId,
      name: data.name.present ? data.name.value : this.name,
      mrp: data.mrp.present ? data.mrp.value : this.mrp,
      stdPkgQty: data.stdPkgQty.present ? data.stdPkgQty.value : this.stdPkgQty,
      boxPkgQty: data.boxPkgQty.present ? data.boxPkgQty.value : this.boxPkgQty,
      hsnCode: data.hsnCode.present ? data.hsnCode.value : this.hsnCode,
      currentDiscountRate: data.currentDiscountRate.present
          ? data.currentDiscountRate.value
          : this.currentDiscountRate,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalVariant(')
          ..write('id: $id, ')
          ..write('seriesId: $seriesId, ')
          ..write('name: $name, ')
          ..write('mrp: $mrp, ')
          ..write('stdPkgQty: $stdPkgQty, ')
          ..write('boxPkgQty: $boxPkgQty, ')
          ..write('hsnCode: $hsnCode, ')
          ..write('currentDiscountRate: $currentDiscountRate, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    seriesId,
    name,
    mrp,
    stdPkgQty,
    boxPkgQty,
    hsnCode,
    currentDiscountRate,
    cachedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalVariant &&
          other.id == this.id &&
          other.seriesId == this.seriesId &&
          other.name == this.name &&
          other.mrp == this.mrp &&
          other.stdPkgQty == this.stdPkgQty &&
          other.boxPkgQty == this.boxPkgQty &&
          other.hsnCode == this.hsnCode &&
          other.currentDiscountRate == this.currentDiscountRate &&
          other.cachedAt == this.cachedAt);
}

class LocalVariantsCompanion extends UpdateCompanion<LocalVariant> {
  final Value<String> id;
  final Value<String> seriesId;
  final Value<String> name;
  final Value<double> mrp;
  final Value<int> stdPkgQty;
  final Value<int> boxPkgQty;
  final Value<String?> hsnCode;
  final Value<double> currentDiscountRate;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const LocalVariantsCompanion({
    this.id = const Value.absent(),
    this.seriesId = const Value.absent(),
    this.name = const Value.absent(),
    this.mrp = const Value.absent(),
    this.stdPkgQty = const Value.absent(),
    this.boxPkgQty = const Value.absent(),
    this.hsnCode = const Value.absent(),
    this.currentDiscountRate = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalVariantsCompanion.insert({
    required String id,
    required String seriesId,
    required String name,
    required double mrp,
    this.stdPkgQty = const Value.absent(),
    this.boxPkgQty = const Value.absent(),
    this.hsnCode = const Value.absent(),
    this.currentDiscountRate = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       seriesId = Value(seriesId),
       name = Value(name),
       mrp = Value(mrp);
  static Insertable<LocalVariant> custom({
    Expression<String>? id,
    Expression<String>? seriesId,
    Expression<String>? name,
    Expression<double>? mrp,
    Expression<int>? stdPkgQty,
    Expression<int>? boxPkgQty,
    Expression<String>? hsnCode,
    Expression<double>? currentDiscountRate,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (seriesId != null) 'series_id': seriesId,
      if (name != null) 'name': name,
      if (mrp != null) 'mrp': mrp,
      if (stdPkgQty != null) 'std_pkg_qty': stdPkgQty,
      if (boxPkgQty != null) 'box_pkg_qty': boxPkgQty,
      if (hsnCode != null) 'hsn_code': hsnCode,
      if (currentDiscountRate != null)
        'current_discount_rate': currentDiscountRate,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalVariantsCompanion copyWith({
    Value<String>? id,
    Value<String>? seriesId,
    Value<String>? name,
    Value<double>? mrp,
    Value<int>? stdPkgQty,
    Value<int>? boxPkgQty,
    Value<String?>? hsnCode,
    Value<double>? currentDiscountRate,
    Value<DateTime>? cachedAt,
    Value<int>? rowid,
  }) {
    return LocalVariantsCompanion(
      id: id ?? this.id,
      seriesId: seriesId ?? this.seriesId,
      name: name ?? this.name,
      mrp: mrp ?? this.mrp,
      stdPkgQty: stdPkgQty ?? this.stdPkgQty,
      boxPkgQty: boxPkgQty ?? this.boxPkgQty,
      hsnCode: hsnCode ?? this.hsnCode,
      currentDiscountRate: currentDiscountRate ?? this.currentDiscountRate,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (seriesId.present) {
      map['series_id'] = Variable<String>(seriesId.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (mrp.present) {
      map['mrp'] = Variable<double>(mrp.value);
    }
    if (stdPkgQty.present) {
      map['std_pkg_qty'] = Variable<int>(stdPkgQty.value);
    }
    if (boxPkgQty.present) {
      map['box_pkg_qty'] = Variable<int>(boxPkgQty.value);
    }
    if (hsnCode.present) {
      map['hsn_code'] = Variable<String>(hsnCode.value);
    }
    if (currentDiscountRate.present) {
      map['current_discount_rate'] = Variable<double>(
        currentDiscountRate.value,
      );
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalVariantsCompanion(')
          ..write('id: $id, ')
          ..write('seriesId: $seriesId, ')
          ..write('name: $name, ')
          ..write('mrp: $mrp, ')
          ..write('stdPkgQty: $stdPkgQty, ')
          ..write('boxPkgQty: $boxPkgQty, ')
          ..write('hsnCode: $hsnCode, ')
          ..write('currentDiscountRate: $currentDiscountRate, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalOrdersTable extends LocalOrders
    with TableInfo<$LocalOrdersTable, LocalOrder> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalOrdersTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _customerIdMeta = const VerificationMeta(
    'customerId',
  );
  @override
  late final GeneratedColumn<String> customerId = GeneratedColumn<String>(
    'customer_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _customerNameMeta = const VerificationMeta(
    'customerName',
  );
  @override
  late final GeneratedColumn<String> customerName = GeneratedColumn<String>(
    'customer_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('DRAFT'),
  );
  static const VerificationMeta _pendingSyncMeta = const VerificationMeta(
    'pendingSync',
  );
  @override
  late final GeneratedColumn<bool> pendingSync = GeneratedColumn<bool>(
    'pending_sync',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("pending_sync" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _remoteIdMeta = const VerificationMeta(
    'remoteId',
  );
  @override
  late final GeneratedColumn<String> remoteId = GeneratedColumn<String>(
    'remote_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.dateTime,
    requiredDuringInsert: false,
    defaultValue: currentDateAndTime,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    customerId,
    customerName,
    status,
    pendingSync,
    remoteId,
    createdAt,
    updatedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_orders';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalOrder> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('customer_id')) {
      context.handle(
        _customerIdMeta,
        customerId.isAcceptableOrUnknown(data['customer_id']!, _customerIdMeta),
      );
    } else if (isInserting) {
      context.missing(_customerIdMeta);
    }
    if (data.containsKey('customer_name')) {
      context.handle(
        _customerNameMeta,
        customerName.isAcceptableOrUnknown(
          data['customer_name']!,
          _customerNameMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_customerNameMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('pending_sync')) {
      context.handle(
        _pendingSyncMeta,
        pendingSync.isAcceptableOrUnknown(
          data['pending_sync']!,
          _pendingSyncMeta,
        ),
      );
    }
    if (data.containsKey('remote_id')) {
      context.handle(
        _remoteIdMeta,
        remoteId.isAcceptableOrUnknown(data['remote_id']!, _remoteIdMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalOrder map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalOrder(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      customerId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}customer_id'],
      )!,
      customerName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}customer_name'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      pendingSync: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}pending_sync'],
      )!,
      remoteId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}remote_id'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.dateTime,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $LocalOrdersTable createAlias(String alias) {
    return $LocalOrdersTable(attachedDatabase, alias);
  }
}

class LocalOrder extends DataClass implements Insertable<LocalOrder> {
  final String id;
  final String customerId;
  final String customerName;
  final String status;
  final bool pendingSync;
  final String? remoteId;
  final DateTime createdAt;
  final DateTime updatedAt;
  const LocalOrder({
    required this.id,
    required this.customerId,
    required this.customerName,
    required this.status,
    required this.pendingSync,
    this.remoteId,
    required this.createdAt,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['customer_id'] = Variable<String>(customerId);
    map['customer_name'] = Variable<String>(customerName);
    map['status'] = Variable<String>(status);
    map['pending_sync'] = Variable<bool>(pendingSync);
    if (!nullToAbsent || remoteId != null) {
      map['remote_id'] = Variable<String>(remoteId);
    }
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    return map;
  }

  LocalOrdersCompanion toCompanion(bool nullToAbsent) {
    return LocalOrdersCompanion(
      id: Value(id),
      customerId: Value(customerId),
      customerName: Value(customerName),
      status: Value(status),
      pendingSync: Value(pendingSync),
      remoteId: remoteId == null && nullToAbsent
          ? const Value.absent()
          : Value(remoteId),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
    );
  }

  factory LocalOrder.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalOrder(
      id: serializer.fromJson<String>(json['id']),
      customerId: serializer.fromJson<String>(json['customerId']),
      customerName: serializer.fromJson<String>(json['customerName']),
      status: serializer.fromJson<String>(json['status']),
      pendingSync: serializer.fromJson<bool>(json['pendingSync']),
      remoteId: serializer.fromJson<String?>(json['remoteId']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'customerId': serializer.toJson<String>(customerId),
      'customerName': serializer.toJson<String>(customerName),
      'status': serializer.toJson<String>(status),
      'pendingSync': serializer.toJson<bool>(pendingSync),
      'remoteId': serializer.toJson<String?>(remoteId),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
    };
  }

  LocalOrder copyWith({
    String? id,
    String? customerId,
    String? customerName,
    String? status,
    bool? pendingSync,
    Value<String?> remoteId = const Value.absent(),
    DateTime? createdAt,
    DateTime? updatedAt,
  }) => LocalOrder(
    id: id ?? this.id,
    customerId: customerId ?? this.customerId,
    customerName: customerName ?? this.customerName,
    status: status ?? this.status,
    pendingSync: pendingSync ?? this.pendingSync,
    remoteId: remoteId.present ? remoteId.value : this.remoteId,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  LocalOrder copyWithCompanion(LocalOrdersCompanion data) {
    return LocalOrder(
      id: data.id.present ? data.id.value : this.id,
      customerId: data.customerId.present
          ? data.customerId.value
          : this.customerId,
      customerName: data.customerName.present
          ? data.customerName.value
          : this.customerName,
      status: data.status.present ? data.status.value : this.status,
      pendingSync: data.pendingSync.present
          ? data.pendingSync.value
          : this.pendingSync,
      remoteId: data.remoteId.present ? data.remoteId.value : this.remoteId,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalOrder(')
          ..write('id: $id, ')
          ..write('customerId: $customerId, ')
          ..write('customerName: $customerName, ')
          ..write('status: $status, ')
          ..write('pendingSync: $pendingSync, ')
          ..write('remoteId: $remoteId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    customerId,
    customerName,
    status,
    pendingSync,
    remoteId,
    createdAt,
    updatedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalOrder &&
          other.id == this.id &&
          other.customerId == this.customerId &&
          other.customerName == this.customerName &&
          other.status == this.status &&
          other.pendingSync == this.pendingSync &&
          other.remoteId == this.remoteId &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt);
}

class LocalOrdersCompanion extends UpdateCompanion<LocalOrder> {
  final Value<String> id;
  final Value<String> customerId;
  final Value<String> customerName;
  final Value<String> status;
  final Value<bool> pendingSync;
  final Value<String?> remoteId;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<int> rowid;
  const LocalOrdersCompanion({
    this.id = const Value.absent(),
    this.customerId = const Value.absent(),
    this.customerName = const Value.absent(),
    this.status = const Value.absent(),
    this.pendingSync = const Value.absent(),
    this.remoteId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalOrdersCompanion.insert({
    required String id,
    required String customerId,
    required String customerName,
    this.status = const Value.absent(),
    this.pendingSync = const Value.absent(),
    this.remoteId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       customerId = Value(customerId),
       customerName = Value(customerName);
  static Insertable<LocalOrder> custom({
    Expression<String>? id,
    Expression<String>? customerId,
    Expression<String>? customerName,
    Expression<String>? status,
    Expression<bool>? pendingSync,
    Expression<String>? remoteId,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (customerId != null) 'customer_id': customerId,
      if (customerName != null) 'customer_name': customerName,
      if (status != null) 'status': status,
      if (pendingSync != null) 'pending_sync': pendingSync,
      if (remoteId != null) 'remote_id': remoteId,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalOrdersCompanion copyWith({
    Value<String>? id,
    Value<String>? customerId,
    Value<String>? customerName,
    Value<String>? status,
    Value<bool>? pendingSync,
    Value<String?>? remoteId,
    Value<DateTime>? createdAt,
    Value<DateTime>? updatedAt,
    Value<int>? rowid,
  }) {
    return LocalOrdersCompanion(
      id: id ?? this.id,
      customerId: customerId ?? this.customerId,
      customerName: customerName ?? this.customerName,
      status: status ?? this.status,
      pendingSync: pendingSync ?? this.pendingSync,
      remoteId: remoteId ?? this.remoteId,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (customerId.present) {
      map['customer_id'] = Variable<String>(customerId.value);
    }
    if (customerName.present) {
      map['customer_name'] = Variable<String>(customerName.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (pendingSync.present) {
      map['pending_sync'] = Variable<bool>(pendingSync.value);
    }
    if (remoteId.present) {
      map['remote_id'] = Variable<String>(remoteId.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalOrdersCompanion(')
          ..write('id: $id, ')
          ..write('customerId: $customerId, ')
          ..write('customerName: $customerName, ')
          ..write('status: $status, ')
          ..write('pendingSync: $pendingSync, ')
          ..write('remoteId: $remoteId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalOrderLineItemsTable extends LocalOrderLineItems
    with TableInfo<$LocalOrderLineItemsTable, LocalOrderLineItem> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalOrderLineItemsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _orderIdMeta = const VerificationMeta(
    'orderId',
  );
  @override
  late final GeneratedColumn<String> orderId = GeneratedColumn<String>(
    'order_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _variantIdMeta = const VerificationMeta(
    'variantId',
  );
  @override
  late final GeneratedColumn<String> variantId = GeneratedColumn<String>(
    'variant_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _variantNameMeta = const VerificationMeta(
    'variantName',
  );
  @override
  late final GeneratedColumn<String> variantName = GeneratedColumn<String>(
    'variant_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _seriesNameMeta = const VerificationMeta(
    'seriesName',
  );
  @override
  late final GeneratedColumn<String> seriesName = GeneratedColumn<String>(
    'series_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _brandNameMeta = const VerificationMeta(
    'brandName',
  );
  @override
  late final GeneratedColumn<String> brandName = GeneratedColumn<String>(
    'brand_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _qtyMeta = const VerificationMeta('qty');
  @override
  late final GeneratedColumn<int> qty = GeneratedColumn<int>(
    'qty',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mrpSnapshotMeta = const VerificationMeta(
    'mrpSnapshot',
  );
  @override
  late final GeneratedColumn<double> mrpSnapshot = GeneratedColumn<double>(
    'mrp_snapshot',
    aliasedName,
    false,
    type: DriftSqlType.double,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _stdDiscountRateSnapshotMeta =
      const VerificationMeta('stdDiscountRateSnapshot');
  @override
  late final GeneratedColumn<double> stdDiscountRateSnapshot =
      GeneratedColumn<double>(
        'std_discount_rate_snapshot',
        aliasedName,
        false,
        type: DriftSqlType.double,
        requiredDuringInsert: false,
        defaultValue: const Constant(0),
      );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    orderId,
    variantId,
    variantName,
    seriesName,
    brandName,
    qty,
    mrpSnapshot,
    stdDiscountRateSnapshot,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_order_line_items';
  @override
  VerificationContext validateIntegrity(
    Insertable<LocalOrderLineItem> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('order_id')) {
      context.handle(
        _orderIdMeta,
        orderId.isAcceptableOrUnknown(data['order_id']!, _orderIdMeta),
      );
    } else if (isInserting) {
      context.missing(_orderIdMeta);
    }
    if (data.containsKey('variant_id')) {
      context.handle(
        _variantIdMeta,
        variantId.isAcceptableOrUnknown(data['variant_id']!, _variantIdMeta),
      );
    } else if (isInserting) {
      context.missing(_variantIdMeta);
    }
    if (data.containsKey('variant_name')) {
      context.handle(
        _variantNameMeta,
        variantName.isAcceptableOrUnknown(
          data['variant_name']!,
          _variantNameMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_variantNameMeta);
    }
    if (data.containsKey('series_name')) {
      context.handle(
        _seriesNameMeta,
        seriesName.isAcceptableOrUnknown(data['series_name']!, _seriesNameMeta),
      );
    } else if (isInserting) {
      context.missing(_seriesNameMeta);
    }
    if (data.containsKey('brand_name')) {
      context.handle(
        _brandNameMeta,
        brandName.isAcceptableOrUnknown(data['brand_name']!, _brandNameMeta),
      );
    } else if (isInserting) {
      context.missing(_brandNameMeta);
    }
    if (data.containsKey('qty')) {
      context.handle(
        _qtyMeta,
        qty.isAcceptableOrUnknown(data['qty']!, _qtyMeta),
      );
    } else if (isInserting) {
      context.missing(_qtyMeta);
    }
    if (data.containsKey('mrp_snapshot')) {
      context.handle(
        _mrpSnapshotMeta,
        mrpSnapshot.isAcceptableOrUnknown(
          data['mrp_snapshot']!,
          _mrpSnapshotMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_mrpSnapshotMeta);
    }
    if (data.containsKey('std_discount_rate_snapshot')) {
      context.handle(
        _stdDiscountRateSnapshotMeta,
        stdDiscountRateSnapshot.isAcceptableOrUnknown(
          data['std_discount_rate_snapshot']!,
          _stdDiscountRateSnapshotMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalOrderLineItem map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalOrderLineItem(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      orderId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}order_id'],
      )!,
      variantId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}variant_id'],
      )!,
      variantName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}variant_name'],
      )!,
      seriesName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}series_name'],
      )!,
      brandName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}brand_name'],
      )!,
      qty: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}qty'],
      )!,
      mrpSnapshot: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}mrp_snapshot'],
      )!,
      stdDiscountRateSnapshot: attachedDatabase.typeMapping.read(
        DriftSqlType.double,
        data['${effectivePrefix}std_discount_rate_snapshot'],
      )!,
    );
  }

  @override
  $LocalOrderLineItemsTable createAlias(String alias) {
    return $LocalOrderLineItemsTable(attachedDatabase, alias);
  }
}

class LocalOrderLineItem extends DataClass
    implements Insertable<LocalOrderLineItem> {
  final String id;
  final String orderId;
  final String variantId;
  final String variantName;
  final String seriesName;
  final String brandName;
  final int qty;
  final double mrpSnapshot;
  final double stdDiscountRateSnapshot;
  const LocalOrderLineItem({
    required this.id,
    required this.orderId,
    required this.variantId,
    required this.variantName,
    required this.seriesName,
    required this.brandName,
    required this.qty,
    required this.mrpSnapshot,
    required this.stdDiscountRateSnapshot,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['order_id'] = Variable<String>(orderId);
    map['variant_id'] = Variable<String>(variantId);
    map['variant_name'] = Variable<String>(variantName);
    map['series_name'] = Variable<String>(seriesName);
    map['brand_name'] = Variable<String>(brandName);
    map['qty'] = Variable<int>(qty);
    map['mrp_snapshot'] = Variable<double>(mrpSnapshot);
    map['std_discount_rate_snapshot'] = Variable<double>(
      stdDiscountRateSnapshot,
    );
    return map;
  }

  LocalOrderLineItemsCompanion toCompanion(bool nullToAbsent) {
    return LocalOrderLineItemsCompanion(
      id: Value(id),
      orderId: Value(orderId),
      variantId: Value(variantId),
      variantName: Value(variantName),
      seriesName: Value(seriesName),
      brandName: Value(brandName),
      qty: Value(qty),
      mrpSnapshot: Value(mrpSnapshot),
      stdDiscountRateSnapshot: Value(stdDiscountRateSnapshot),
    );
  }

  factory LocalOrderLineItem.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalOrderLineItem(
      id: serializer.fromJson<String>(json['id']),
      orderId: serializer.fromJson<String>(json['orderId']),
      variantId: serializer.fromJson<String>(json['variantId']),
      variantName: serializer.fromJson<String>(json['variantName']),
      seriesName: serializer.fromJson<String>(json['seriesName']),
      brandName: serializer.fromJson<String>(json['brandName']),
      qty: serializer.fromJson<int>(json['qty']),
      mrpSnapshot: serializer.fromJson<double>(json['mrpSnapshot']),
      stdDiscountRateSnapshot: serializer.fromJson<double>(
        json['stdDiscountRateSnapshot'],
      ),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'orderId': serializer.toJson<String>(orderId),
      'variantId': serializer.toJson<String>(variantId),
      'variantName': serializer.toJson<String>(variantName),
      'seriesName': serializer.toJson<String>(seriesName),
      'brandName': serializer.toJson<String>(brandName),
      'qty': serializer.toJson<int>(qty),
      'mrpSnapshot': serializer.toJson<double>(mrpSnapshot),
      'stdDiscountRateSnapshot': serializer.toJson<double>(
        stdDiscountRateSnapshot,
      ),
    };
  }

  LocalOrderLineItem copyWith({
    String? id,
    String? orderId,
    String? variantId,
    String? variantName,
    String? seriesName,
    String? brandName,
    int? qty,
    double? mrpSnapshot,
    double? stdDiscountRateSnapshot,
  }) => LocalOrderLineItem(
    id: id ?? this.id,
    orderId: orderId ?? this.orderId,
    variantId: variantId ?? this.variantId,
    variantName: variantName ?? this.variantName,
    seriesName: seriesName ?? this.seriesName,
    brandName: brandName ?? this.brandName,
    qty: qty ?? this.qty,
    mrpSnapshot: mrpSnapshot ?? this.mrpSnapshot,
    stdDiscountRateSnapshot:
        stdDiscountRateSnapshot ?? this.stdDiscountRateSnapshot,
  );
  LocalOrderLineItem copyWithCompanion(LocalOrderLineItemsCompanion data) {
    return LocalOrderLineItem(
      id: data.id.present ? data.id.value : this.id,
      orderId: data.orderId.present ? data.orderId.value : this.orderId,
      variantId: data.variantId.present ? data.variantId.value : this.variantId,
      variantName: data.variantName.present
          ? data.variantName.value
          : this.variantName,
      seriesName: data.seriesName.present
          ? data.seriesName.value
          : this.seriesName,
      brandName: data.brandName.present ? data.brandName.value : this.brandName,
      qty: data.qty.present ? data.qty.value : this.qty,
      mrpSnapshot: data.mrpSnapshot.present
          ? data.mrpSnapshot.value
          : this.mrpSnapshot,
      stdDiscountRateSnapshot: data.stdDiscountRateSnapshot.present
          ? data.stdDiscountRateSnapshot.value
          : this.stdDiscountRateSnapshot,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalOrderLineItem(')
          ..write('id: $id, ')
          ..write('orderId: $orderId, ')
          ..write('variantId: $variantId, ')
          ..write('variantName: $variantName, ')
          ..write('seriesName: $seriesName, ')
          ..write('brandName: $brandName, ')
          ..write('qty: $qty, ')
          ..write('mrpSnapshot: $mrpSnapshot, ')
          ..write('stdDiscountRateSnapshot: $stdDiscountRateSnapshot')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    orderId,
    variantId,
    variantName,
    seriesName,
    brandName,
    qty,
    mrpSnapshot,
    stdDiscountRateSnapshot,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalOrderLineItem &&
          other.id == this.id &&
          other.orderId == this.orderId &&
          other.variantId == this.variantId &&
          other.variantName == this.variantName &&
          other.seriesName == this.seriesName &&
          other.brandName == this.brandName &&
          other.qty == this.qty &&
          other.mrpSnapshot == this.mrpSnapshot &&
          other.stdDiscountRateSnapshot == this.stdDiscountRateSnapshot);
}

class LocalOrderLineItemsCompanion extends UpdateCompanion<LocalOrderLineItem> {
  final Value<String> id;
  final Value<String> orderId;
  final Value<String> variantId;
  final Value<String> variantName;
  final Value<String> seriesName;
  final Value<String> brandName;
  final Value<int> qty;
  final Value<double> mrpSnapshot;
  final Value<double> stdDiscountRateSnapshot;
  final Value<int> rowid;
  const LocalOrderLineItemsCompanion({
    this.id = const Value.absent(),
    this.orderId = const Value.absent(),
    this.variantId = const Value.absent(),
    this.variantName = const Value.absent(),
    this.seriesName = const Value.absent(),
    this.brandName = const Value.absent(),
    this.qty = const Value.absent(),
    this.mrpSnapshot = const Value.absent(),
    this.stdDiscountRateSnapshot = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalOrderLineItemsCompanion.insert({
    required String id,
    required String orderId,
    required String variantId,
    required String variantName,
    required String seriesName,
    required String brandName,
    required int qty,
    required double mrpSnapshot,
    this.stdDiscountRateSnapshot = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       orderId = Value(orderId),
       variantId = Value(variantId),
       variantName = Value(variantName),
       seriesName = Value(seriesName),
       brandName = Value(brandName),
       qty = Value(qty),
       mrpSnapshot = Value(mrpSnapshot);
  static Insertable<LocalOrderLineItem> custom({
    Expression<String>? id,
    Expression<String>? orderId,
    Expression<String>? variantId,
    Expression<String>? variantName,
    Expression<String>? seriesName,
    Expression<String>? brandName,
    Expression<int>? qty,
    Expression<double>? mrpSnapshot,
    Expression<double>? stdDiscountRateSnapshot,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (orderId != null) 'order_id': orderId,
      if (variantId != null) 'variant_id': variantId,
      if (variantName != null) 'variant_name': variantName,
      if (seriesName != null) 'series_name': seriesName,
      if (brandName != null) 'brand_name': brandName,
      if (qty != null) 'qty': qty,
      if (mrpSnapshot != null) 'mrp_snapshot': mrpSnapshot,
      if (stdDiscountRateSnapshot != null)
        'std_discount_rate_snapshot': stdDiscountRateSnapshot,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalOrderLineItemsCompanion copyWith({
    Value<String>? id,
    Value<String>? orderId,
    Value<String>? variantId,
    Value<String>? variantName,
    Value<String>? seriesName,
    Value<String>? brandName,
    Value<int>? qty,
    Value<double>? mrpSnapshot,
    Value<double>? stdDiscountRateSnapshot,
    Value<int>? rowid,
  }) {
    return LocalOrderLineItemsCompanion(
      id: id ?? this.id,
      orderId: orderId ?? this.orderId,
      variantId: variantId ?? this.variantId,
      variantName: variantName ?? this.variantName,
      seriesName: seriesName ?? this.seriesName,
      brandName: brandName ?? this.brandName,
      qty: qty ?? this.qty,
      mrpSnapshot: mrpSnapshot ?? this.mrpSnapshot,
      stdDiscountRateSnapshot:
          stdDiscountRateSnapshot ?? this.stdDiscountRateSnapshot,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (orderId.present) {
      map['order_id'] = Variable<String>(orderId.value);
    }
    if (variantId.present) {
      map['variant_id'] = Variable<String>(variantId.value);
    }
    if (variantName.present) {
      map['variant_name'] = Variable<String>(variantName.value);
    }
    if (seriesName.present) {
      map['series_name'] = Variable<String>(seriesName.value);
    }
    if (brandName.present) {
      map['brand_name'] = Variable<String>(brandName.value);
    }
    if (qty.present) {
      map['qty'] = Variable<int>(qty.value);
    }
    if (mrpSnapshot.present) {
      map['mrp_snapshot'] = Variable<double>(mrpSnapshot.value);
    }
    if (stdDiscountRateSnapshot.present) {
      map['std_discount_rate_snapshot'] = Variable<double>(
        stdDiscountRateSnapshot.value,
      );
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalOrderLineItemsCompanion(')
          ..write('id: $id, ')
          ..write('orderId: $orderId, ')
          ..write('variantId: $variantId, ')
          ..write('variantName: $variantName, ')
          ..write('seriesName: $seriesName, ')
          ..write('brandName: $brandName, ')
          ..write('qty: $qty, ')
          ..write('mrpSnapshot: $mrpSnapshot, ')
          ..write('stdDiscountRateSnapshot: $stdDiscountRateSnapshot, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $LocalBrandsTable localBrands = $LocalBrandsTable(this);
  late final $LocalSeriesTable localSeries = $LocalSeriesTable(this);
  late final $LocalVariantsTable localVariants = $LocalVariantsTable(this);
  late final $LocalOrdersTable localOrders = $LocalOrdersTable(this);
  late final $LocalOrderLineItemsTable localOrderLineItems =
      $LocalOrderLineItemsTable(this);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    localBrands,
    localSeries,
    localVariants,
    localOrders,
    localOrderLineItems,
  ];
}

typedef $$LocalBrandsTableCreateCompanionBuilder =
    LocalBrandsCompanion Function({
      required String id,
      required String name,
      Value<String?> logoUrl,
      Value<DateTime> cachedAt,
      Value<int> rowid,
    });
typedef $$LocalBrandsTableUpdateCompanionBuilder =
    LocalBrandsCompanion Function({
      Value<String> id,
      Value<String> name,
      Value<String?> logoUrl,
      Value<DateTime> cachedAt,
      Value<int> rowid,
    });

class $$LocalBrandsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalBrandsTable> {
  $$LocalBrandsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get logoUrl => $composableBuilder(
    column: $table.logoUrl,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
    column: $table.cachedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalBrandsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalBrandsTable> {
  $$LocalBrandsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get logoUrl => $composableBuilder(
    column: $table.logoUrl,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
    column: $table.cachedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalBrandsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalBrandsTable> {
  $$LocalBrandsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get logoUrl =>
      $composableBuilder(column: $table.logoUrl, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$LocalBrandsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalBrandsTable,
          LocalBrand,
          $$LocalBrandsTableFilterComposer,
          $$LocalBrandsTableOrderingComposer,
          $$LocalBrandsTableAnnotationComposer,
          $$LocalBrandsTableCreateCompanionBuilder,
          $$LocalBrandsTableUpdateCompanionBuilder,
          (
            LocalBrand,
            BaseReferences<_$AppDatabase, $LocalBrandsTable, LocalBrand>,
          ),
          LocalBrand,
          PrefetchHooks Function()
        > {
  $$LocalBrandsTableTableManager(_$AppDatabase db, $LocalBrandsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalBrandsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalBrandsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalBrandsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String?> logoUrl = const Value.absent(),
                Value<DateTime> cachedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalBrandsCompanion(
                id: id,
                name: name,
                logoUrl: logoUrl,
                cachedAt: cachedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String name,
                Value<String?> logoUrl = const Value.absent(),
                Value<DateTime> cachedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalBrandsCompanion.insert(
                id: id,
                name: name,
                logoUrl: logoUrl,
                cachedAt: cachedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalBrandsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalBrandsTable,
      LocalBrand,
      $$LocalBrandsTableFilterComposer,
      $$LocalBrandsTableOrderingComposer,
      $$LocalBrandsTableAnnotationComposer,
      $$LocalBrandsTableCreateCompanionBuilder,
      $$LocalBrandsTableUpdateCompanionBuilder,
      (
        LocalBrand,
        BaseReferences<_$AppDatabase, $LocalBrandsTable, LocalBrand>,
      ),
      LocalBrand,
      PrefetchHooks Function()
    >;
typedef $$LocalSeriesTableCreateCompanionBuilder =
    LocalSeriesCompanion Function({
      required String id,
      required String brandId,
      required String name,
      Value<String?> heroImageUrl,
      Value<DateTime> cachedAt,
      Value<int> rowid,
    });
typedef $$LocalSeriesTableUpdateCompanionBuilder =
    LocalSeriesCompanion Function({
      Value<String> id,
      Value<String> brandId,
      Value<String> name,
      Value<String?> heroImageUrl,
      Value<DateTime> cachedAt,
      Value<int> rowid,
    });

class $$LocalSeriesTableFilterComposer
    extends Composer<_$AppDatabase, $LocalSeriesTable> {
  $$LocalSeriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get brandId => $composableBuilder(
    column: $table.brandId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get heroImageUrl => $composableBuilder(
    column: $table.heroImageUrl,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
    column: $table.cachedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalSeriesTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalSeriesTable> {
  $$LocalSeriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get brandId => $composableBuilder(
    column: $table.brandId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get heroImageUrl => $composableBuilder(
    column: $table.heroImageUrl,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
    column: $table.cachedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalSeriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalSeriesTable> {
  $$LocalSeriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get brandId =>
      $composableBuilder(column: $table.brandId, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get heroImageUrl => $composableBuilder(
    column: $table.heroImageUrl,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$LocalSeriesTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalSeriesTable,
          LocalSery,
          $$LocalSeriesTableFilterComposer,
          $$LocalSeriesTableOrderingComposer,
          $$LocalSeriesTableAnnotationComposer,
          $$LocalSeriesTableCreateCompanionBuilder,
          $$LocalSeriesTableUpdateCompanionBuilder,
          (
            LocalSery,
            BaseReferences<_$AppDatabase, $LocalSeriesTable, LocalSery>,
          ),
          LocalSery,
          PrefetchHooks Function()
        > {
  $$LocalSeriesTableTableManager(_$AppDatabase db, $LocalSeriesTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalSeriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalSeriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalSeriesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> brandId = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<String?> heroImageUrl = const Value.absent(),
                Value<DateTime> cachedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalSeriesCompanion(
                id: id,
                brandId: brandId,
                name: name,
                heroImageUrl: heroImageUrl,
                cachedAt: cachedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String brandId,
                required String name,
                Value<String?> heroImageUrl = const Value.absent(),
                Value<DateTime> cachedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalSeriesCompanion.insert(
                id: id,
                brandId: brandId,
                name: name,
                heroImageUrl: heroImageUrl,
                cachedAt: cachedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalSeriesTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalSeriesTable,
      LocalSery,
      $$LocalSeriesTableFilterComposer,
      $$LocalSeriesTableOrderingComposer,
      $$LocalSeriesTableAnnotationComposer,
      $$LocalSeriesTableCreateCompanionBuilder,
      $$LocalSeriesTableUpdateCompanionBuilder,
      (LocalSery, BaseReferences<_$AppDatabase, $LocalSeriesTable, LocalSery>),
      LocalSery,
      PrefetchHooks Function()
    >;
typedef $$LocalVariantsTableCreateCompanionBuilder =
    LocalVariantsCompanion Function({
      required String id,
      required String seriesId,
      required String name,
      required double mrp,
      Value<int> stdPkgQty,
      Value<int> boxPkgQty,
      Value<String?> hsnCode,
      Value<double> currentDiscountRate,
      Value<DateTime> cachedAt,
      Value<int> rowid,
    });
typedef $$LocalVariantsTableUpdateCompanionBuilder =
    LocalVariantsCompanion Function({
      Value<String> id,
      Value<String> seriesId,
      Value<String> name,
      Value<double> mrp,
      Value<int> stdPkgQty,
      Value<int> boxPkgQty,
      Value<String?> hsnCode,
      Value<double> currentDiscountRate,
      Value<DateTime> cachedAt,
      Value<int> rowid,
    });

class $$LocalVariantsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalVariantsTable> {
  $$LocalVariantsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get seriesId => $composableBuilder(
    column: $table.seriesId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get mrp => $composableBuilder(
    column: $table.mrp,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get stdPkgQty => $composableBuilder(
    column: $table.stdPkgQty,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get boxPkgQty => $composableBuilder(
    column: $table.boxPkgQty,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get hsnCode => $composableBuilder(
    column: $table.hsnCode,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get currentDiscountRate => $composableBuilder(
    column: $table.currentDiscountRate,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
    column: $table.cachedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalVariantsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalVariantsTable> {
  $$LocalVariantsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get seriesId => $composableBuilder(
    column: $table.seriesId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get name => $composableBuilder(
    column: $table.name,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get mrp => $composableBuilder(
    column: $table.mrp,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get stdPkgQty => $composableBuilder(
    column: $table.stdPkgQty,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get boxPkgQty => $composableBuilder(
    column: $table.boxPkgQty,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get hsnCode => $composableBuilder(
    column: $table.hsnCode,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get currentDiscountRate => $composableBuilder(
    column: $table.currentDiscountRate,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
    column: $table.cachedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalVariantsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalVariantsTable> {
  $$LocalVariantsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get seriesId =>
      $composableBuilder(column: $table.seriesId, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<double> get mrp =>
      $composableBuilder(column: $table.mrp, builder: (column) => column);

  GeneratedColumn<int> get stdPkgQty =>
      $composableBuilder(column: $table.stdPkgQty, builder: (column) => column);

  GeneratedColumn<int> get boxPkgQty =>
      $composableBuilder(column: $table.boxPkgQty, builder: (column) => column);

  GeneratedColumn<String> get hsnCode =>
      $composableBuilder(column: $table.hsnCode, builder: (column) => column);

  GeneratedColumn<double> get currentDiscountRate => $composableBuilder(
    column: $table.currentDiscountRate,
    builder: (column) => column,
  );

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$LocalVariantsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalVariantsTable,
          LocalVariant,
          $$LocalVariantsTableFilterComposer,
          $$LocalVariantsTableOrderingComposer,
          $$LocalVariantsTableAnnotationComposer,
          $$LocalVariantsTableCreateCompanionBuilder,
          $$LocalVariantsTableUpdateCompanionBuilder,
          (
            LocalVariant,
            BaseReferences<_$AppDatabase, $LocalVariantsTable, LocalVariant>,
          ),
          LocalVariant,
          PrefetchHooks Function()
        > {
  $$LocalVariantsTableTableManager(_$AppDatabase db, $LocalVariantsTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalVariantsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalVariantsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalVariantsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> seriesId = const Value.absent(),
                Value<String> name = const Value.absent(),
                Value<double> mrp = const Value.absent(),
                Value<int> stdPkgQty = const Value.absent(),
                Value<int> boxPkgQty = const Value.absent(),
                Value<String?> hsnCode = const Value.absent(),
                Value<double> currentDiscountRate = const Value.absent(),
                Value<DateTime> cachedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalVariantsCompanion(
                id: id,
                seriesId: seriesId,
                name: name,
                mrp: mrp,
                stdPkgQty: stdPkgQty,
                boxPkgQty: boxPkgQty,
                hsnCode: hsnCode,
                currentDiscountRate: currentDiscountRate,
                cachedAt: cachedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String seriesId,
                required String name,
                required double mrp,
                Value<int> stdPkgQty = const Value.absent(),
                Value<int> boxPkgQty = const Value.absent(),
                Value<String?> hsnCode = const Value.absent(),
                Value<double> currentDiscountRate = const Value.absent(),
                Value<DateTime> cachedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalVariantsCompanion.insert(
                id: id,
                seriesId: seriesId,
                name: name,
                mrp: mrp,
                stdPkgQty: stdPkgQty,
                boxPkgQty: boxPkgQty,
                hsnCode: hsnCode,
                currentDiscountRate: currentDiscountRate,
                cachedAt: cachedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalVariantsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalVariantsTable,
      LocalVariant,
      $$LocalVariantsTableFilterComposer,
      $$LocalVariantsTableOrderingComposer,
      $$LocalVariantsTableAnnotationComposer,
      $$LocalVariantsTableCreateCompanionBuilder,
      $$LocalVariantsTableUpdateCompanionBuilder,
      (
        LocalVariant,
        BaseReferences<_$AppDatabase, $LocalVariantsTable, LocalVariant>,
      ),
      LocalVariant,
      PrefetchHooks Function()
    >;
typedef $$LocalOrdersTableCreateCompanionBuilder =
    LocalOrdersCompanion Function({
      required String id,
      required String customerId,
      required String customerName,
      Value<String> status,
      Value<bool> pendingSync,
      Value<String?> remoteId,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });
typedef $$LocalOrdersTableUpdateCompanionBuilder =
    LocalOrdersCompanion Function({
      Value<String> id,
      Value<String> customerId,
      Value<String> customerName,
      Value<String> status,
      Value<bool> pendingSync,
      Value<String?> remoteId,
      Value<DateTime> createdAt,
      Value<DateTime> updatedAt,
      Value<int> rowid,
    });

class $$LocalOrdersTableFilterComposer
    extends Composer<_$AppDatabase, $LocalOrdersTable> {
  $$LocalOrdersTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get customerId => $composableBuilder(
    column: $table.customerId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get customerName => $composableBuilder(
    column: $table.customerName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<bool> get pendingSync => $composableBuilder(
    column: $table.pendingSync,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get remoteId => $composableBuilder(
    column: $table.remoteId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalOrdersTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalOrdersTable> {
  $$LocalOrdersTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get customerId => $composableBuilder(
    column: $table.customerId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get customerName => $composableBuilder(
    column: $table.customerName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get status => $composableBuilder(
    column: $table.status,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<bool> get pendingSync => $composableBuilder(
    column: $table.pendingSync,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get remoteId => $composableBuilder(
    column: $table.remoteId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
    column: $table.createdAt,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
    column: $table.updatedAt,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalOrdersTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalOrdersTable> {
  $$LocalOrdersTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get customerId => $composableBuilder(
    column: $table.customerId,
    builder: (column) => column,
  );

  GeneratedColumn<String> get customerName => $composableBuilder(
    column: $table.customerName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<bool> get pendingSync => $composableBuilder(
    column: $table.pendingSync,
    builder: (column) => column,
  );

  GeneratedColumn<String> get remoteId =>
      $composableBuilder(column: $table.remoteId, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$LocalOrdersTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalOrdersTable,
          LocalOrder,
          $$LocalOrdersTableFilterComposer,
          $$LocalOrdersTableOrderingComposer,
          $$LocalOrdersTableAnnotationComposer,
          $$LocalOrdersTableCreateCompanionBuilder,
          $$LocalOrdersTableUpdateCompanionBuilder,
          (
            LocalOrder,
            BaseReferences<_$AppDatabase, $LocalOrdersTable, LocalOrder>,
          ),
          LocalOrder,
          PrefetchHooks Function()
        > {
  $$LocalOrdersTableTableManager(_$AppDatabase db, $LocalOrdersTable table)
    : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalOrdersTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalOrdersTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalOrdersTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> customerId = const Value.absent(),
                Value<String> customerName = const Value.absent(),
                Value<String> status = const Value.absent(),
                Value<bool> pendingSync = const Value.absent(),
                Value<String?> remoteId = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalOrdersCompanion(
                id: id,
                customerId: customerId,
                customerName: customerName,
                status: status,
                pendingSync: pendingSync,
                remoteId: remoteId,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String customerId,
                required String customerName,
                Value<String> status = const Value.absent(),
                Value<bool> pendingSync = const Value.absent(),
                Value<String?> remoteId = const Value.absent(),
                Value<DateTime> createdAt = const Value.absent(),
                Value<DateTime> updatedAt = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalOrdersCompanion.insert(
                id: id,
                customerId: customerId,
                customerName: customerName,
                status: status,
                pendingSync: pendingSync,
                remoteId: remoteId,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalOrdersTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalOrdersTable,
      LocalOrder,
      $$LocalOrdersTableFilterComposer,
      $$LocalOrdersTableOrderingComposer,
      $$LocalOrdersTableAnnotationComposer,
      $$LocalOrdersTableCreateCompanionBuilder,
      $$LocalOrdersTableUpdateCompanionBuilder,
      (
        LocalOrder,
        BaseReferences<_$AppDatabase, $LocalOrdersTable, LocalOrder>,
      ),
      LocalOrder,
      PrefetchHooks Function()
    >;
typedef $$LocalOrderLineItemsTableCreateCompanionBuilder =
    LocalOrderLineItemsCompanion Function({
      required String id,
      required String orderId,
      required String variantId,
      required String variantName,
      required String seriesName,
      required String brandName,
      required int qty,
      required double mrpSnapshot,
      Value<double> stdDiscountRateSnapshot,
      Value<int> rowid,
    });
typedef $$LocalOrderLineItemsTableUpdateCompanionBuilder =
    LocalOrderLineItemsCompanion Function({
      Value<String> id,
      Value<String> orderId,
      Value<String> variantId,
      Value<String> variantName,
      Value<String> seriesName,
      Value<String> brandName,
      Value<int> qty,
      Value<double> mrpSnapshot,
      Value<double> stdDiscountRateSnapshot,
      Value<int> rowid,
    });

class $$LocalOrderLineItemsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalOrderLineItemsTable> {
  $$LocalOrderLineItemsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get orderId => $composableBuilder(
    column: $table.orderId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get variantId => $composableBuilder(
    column: $table.variantId,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get variantName => $composableBuilder(
    column: $table.variantName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get seriesName => $composableBuilder(
    column: $table.seriesName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<String> get brandName => $composableBuilder(
    column: $table.brandName,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<int> get qty => $composableBuilder(
    column: $table.qty,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get mrpSnapshot => $composableBuilder(
    column: $table.mrpSnapshot,
    builder: (column) => ColumnFilters(column),
  );

  ColumnFilters<double> get stdDiscountRateSnapshot => $composableBuilder(
    column: $table.stdDiscountRateSnapshot,
    builder: (column) => ColumnFilters(column),
  );
}

class $$LocalOrderLineItemsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalOrderLineItemsTable> {
  $$LocalOrderLineItemsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
    column: $table.id,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get orderId => $composableBuilder(
    column: $table.orderId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get variantId => $composableBuilder(
    column: $table.variantId,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get variantName => $composableBuilder(
    column: $table.variantName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get seriesName => $composableBuilder(
    column: $table.seriesName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<String> get brandName => $composableBuilder(
    column: $table.brandName,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<int> get qty => $composableBuilder(
    column: $table.qty,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get mrpSnapshot => $composableBuilder(
    column: $table.mrpSnapshot,
    builder: (column) => ColumnOrderings(column),
  );

  ColumnOrderings<double> get stdDiscountRateSnapshot => $composableBuilder(
    column: $table.stdDiscountRateSnapshot,
    builder: (column) => ColumnOrderings(column),
  );
}

class $$LocalOrderLineItemsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalOrderLineItemsTable> {
  $$LocalOrderLineItemsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get orderId =>
      $composableBuilder(column: $table.orderId, builder: (column) => column);

  GeneratedColumn<String> get variantId =>
      $composableBuilder(column: $table.variantId, builder: (column) => column);

  GeneratedColumn<String> get variantName => $composableBuilder(
    column: $table.variantName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get seriesName => $composableBuilder(
    column: $table.seriesName,
    builder: (column) => column,
  );

  GeneratedColumn<String> get brandName =>
      $composableBuilder(column: $table.brandName, builder: (column) => column);

  GeneratedColumn<int> get qty =>
      $composableBuilder(column: $table.qty, builder: (column) => column);

  GeneratedColumn<double> get mrpSnapshot => $composableBuilder(
    column: $table.mrpSnapshot,
    builder: (column) => column,
  );

  GeneratedColumn<double> get stdDiscountRateSnapshot => $composableBuilder(
    column: $table.stdDiscountRateSnapshot,
    builder: (column) => column,
  );
}

class $$LocalOrderLineItemsTableTableManager
    extends
        RootTableManager<
          _$AppDatabase,
          $LocalOrderLineItemsTable,
          LocalOrderLineItem,
          $$LocalOrderLineItemsTableFilterComposer,
          $$LocalOrderLineItemsTableOrderingComposer,
          $$LocalOrderLineItemsTableAnnotationComposer,
          $$LocalOrderLineItemsTableCreateCompanionBuilder,
          $$LocalOrderLineItemsTableUpdateCompanionBuilder,
          (
            LocalOrderLineItem,
            BaseReferences<
              _$AppDatabase,
              $LocalOrderLineItemsTable,
              LocalOrderLineItem
            >,
          ),
          LocalOrderLineItem,
          PrefetchHooks Function()
        > {
  $$LocalOrderLineItemsTableTableManager(
    _$AppDatabase db,
    $LocalOrderLineItemsTable table,
  ) : super(
        TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalOrderLineItemsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalOrderLineItemsTableOrderingComposer(
                $db: db,
                $table: table,
              ),
          createComputedFieldComposer: () =>
              $$LocalOrderLineItemsTableAnnotationComposer(
                $db: db,
                $table: table,
              ),
          updateCompanionCallback:
              ({
                Value<String> id = const Value.absent(),
                Value<String> orderId = const Value.absent(),
                Value<String> variantId = const Value.absent(),
                Value<String> variantName = const Value.absent(),
                Value<String> seriesName = const Value.absent(),
                Value<String> brandName = const Value.absent(),
                Value<int> qty = const Value.absent(),
                Value<double> mrpSnapshot = const Value.absent(),
                Value<double> stdDiscountRateSnapshot = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalOrderLineItemsCompanion(
                id: id,
                orderId: orderId,
                variantId: variantId,
                variantName: variantName,
                seriesName: seriesName,
                brandName: brandName,
                qty: qty,
                mrpSnapshot: mrpSnapshot,
                stdDiscountRateSnapshot: stdDiscountRateSnapshot,
                rowid: rowid,
              ),
          createCompanionCallback:
              ({
                required String id,
                required String orderId,
                required String variantId,
                required String variantName,
                required String seriesName,
                required String brandName,
                required int qty,
                required double mrpSnapshot,
                Value<double> stdDiscountRateSnapshot = const Value.absent(),
                Value<int> rowid = const Value.absent(),
              }) => LocalOrderLineItemsCompanion.insert(
                id: id,
                orderId: orderId,
                variantId: variantId,
                variantName: variantName,
                seriesName: seriesName,
                brandName: brandName,
                qty: qty,
                mrpSnapshot: mrpSnapshot,
                stdDiscountRateSnapshot: stdDiscountRateSnapshot,
                rowid: rowid,
              ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ),
      );
}

typedef $$LocalOrderLineItemsTableProcessedTableManager =
    ProcessedTableManager<
      _$AppDatabase,
      $LocalOrderLineItemsTable,
      LocalOrderLineItem,
      $$LocalOrderLineItemsTableFilterComposer,
      $$LocalOrderLineItemsTableOrderingComposer,
      $$LocalOrderLineItemsTableAnnotationComposer,
      $$LocalOrderLineItemsTableCreateCompanionBuilder,
      $$LocalOrderLineItemsTableUpdateCompanionBuilder,
      (
        LocalOrderLineItem,
        BaseReferences<
          _$AppDatabase,
          $LocalOrderLineItemsTable,
          LocalOrderLineItem
        >,
      ),
      LocalOrderLineItem,
      PrefetchHooks Function()
    >;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$LocalBrandsTableTableManager get localBrands =>
      $$LocalBrandsTableTableManager(_db, _db.localBrands);
  $$LocalSeriesTableTableManager get localSeries =>
      $$LocalSeriesTableTableManager(_db, _db.localSeries);
  $$LocalVariantsTableTableManager get localVariants =>
      $$LocalVariantsTableTableManager(_db, _db.localVariants);
  $$LocalOrdersTableTableManager get localOrders =>
      $$LocalOrdersTableTableManager(_db, _db.localOrders);
  $$LocalOrderLineItemsTableTableManager get localOrderLineItems =>
      $$LocalOrderLineItemsTableTableManager(_db, _db.localOrderLineItems);
}
