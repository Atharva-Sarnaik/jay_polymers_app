// ─────────────────────────────────────────────────────────────
// local_database.dart — Drift SQLite database definition
// Tables mirror the Supabase schema but only store what's
// needed for offline drafts and local catalog cache.
// ─────────────────────────────────────────────────────────────
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'dart:io';
import '../config/app_config.dart';

part 'local_database.g.dart';

// ── Tables ───────────────────────────────────────────────────

class LocalBrands extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get logoUrl => text().nullable()();
  DateTimeColumn get cachedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};
}

class LocalSeries extends Table {
  TextColumn get id => text()();
  TextColumn get brandId => text()();
  TextColumn get name => text()();
  TextColumn get heroImageUrl => text().nullable()();
  DateTimeColumn get cachedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};
}

class LocalVariants extends Table {
  TextColumn get id => text()();
  TextColumn get seriesId => text()();
  TextColumn get name => text()();
  RealColumn get mrp => real()();
  IntColumn get stdPkgQty => integer().withDefault(const Constant(1))();
  IntColumn get boxPkgQty => integer().withDefault(const Constant(1))();
  TextColumn get hsnCode => text().nullable()();
  RealColumn get currentDiscountRate => real().withDefault(const Constant(0))();
  DateTimeColumn get cachedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};
}

class LocalOrders extends Table {
  TextColumn get id => text()(); // local UUID
  TextColumn get customerId => text()();
  TextColumn get customerName => text()();
  TextColumn get status => text().withDefault(const Constant('DRAFT'))();
  BoolColumn get pendingSync => boolean().withDefault(const Constant(false))();
  TextColumn get remoteId => text().nullable()(); // set after sync
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};
}

class LocalOrderLineItems extends Table {
  TextColumn get id => text()();
  TextColumn get orderId => text()();
  TextColumn get variantId => text()();
  TextColumn get variantName => text()();
  TextColumn get seriesName => text()();
  TextColumn get brandName => text()();
  IntColumn get qty => integer()();
  RealColumn get mrpSnapshot => real()();
  RealColumn get stdDiscountRateSnapshot => real().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

// ── Database ─────────────────────────────────────────────────

@DriftDatabase(tables: [
  LocalBrands,
  LocalSeries,
  LocalVariants,
  LocalOrders,
  LocalOrderLineItems,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 1;
}

// ── Singleton accessor ────────────────────────────────────────

class LocalDatabase {
  LocalDatabase._();
  static final LocalDatabase instance = LocalDatabase._();

  late AppDatabase db;

  Future<void> init() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, AppConfig.target.databaseName));
    db = AppDatabase(NativeDatabase(file));
  }
}
