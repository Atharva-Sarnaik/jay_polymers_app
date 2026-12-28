// ─────────────────────────────────────────────────────────────
// local_database.dart — Drift SQLite database definition (v2)
// Preserves the untouched v1 generated `local_database.g.dart`
// (locked drift_dev 2.23.1 / analyzer 3.9 cannot parse Dart 3.14
// dot-shorthand syntax) and applies schema v2 additive tables,
// columns, indexes, and ownerless-draft quarantine through Drift's
// official MigrationStrategy + customStatement API.
// ─────────────────────────────────────────────────────────────
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../config/app_config.dart';

part 'local_database.g.dart';

// ── V1 Drift-generated tables (untouched to match local_database.g.dart) ──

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
  TextColumn get remoteId => text().nullable()(); // set only after verified receipt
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
  int get schemaVersion => 2;

  Future<void> _ensureV2Column(String table, String column, String definition) async {
    final rows = await customSelect('PRAGMA table_info($table)').get();
    final exists = rows.any((r) => r.read<String>('name') == column);
    if (!exists) {
      await customStatement('ALTER TABLE $table ADD COLUMN $column $definition');
    }
  }

  Future<void> _applyV2Schema() async {
    await _ensureV2Column('local_variants', 'gst_rate_pct', 'REAL NOT NULL DEFAULT 18.0');
    await _ensureV2Column('local_variants', 'tally_unit', "TEXT NOT NULL DEFAULT 'Nos'");
    await _ensureV2Column('local_variants', 'is_active', 'INTEGER NOT NULL DEFAULT 1');
    await _ensureV2Column('local_variants', 'policy_version', 'INTEGER');

    await _ensureV2Column('local_orders', 'environment', "TEXT NOT NULL DEFAULT 'local'");
    await _ensureV2Column('local_orders', 'owner_user_id', 'TEXT');
    await _ensureV2Column('local_orders', 'sync_state', "TEXT NOT NULL DEFAULT 'QUEUED'");
    await _ensureV2Column('local_orders', 'notes', 'TEXT');
    await _ensureV2Column('local_orders', 'payload_hash', 'TEXT');
    await _ensureV2Column('local_orders', 'attempt_count', 'INTEGER NOT NULL DEFAULT 0');
    await _ensureV2Column('local_orders', 'next_retry_at', 'INTEGER');
    await _ensureV2Column('local_orders', 'lease_owner', 'TEXT');
    await _ensureV2Column('local_orders', 'lease_expires_at', 'INTEGER');
    await _ensureV2Column('local_orders', 'claim_generation', 'INTEGER NOT NULL DEFAULT 0');
    await _ensureV2Column('local_orders', 'last_error', 'TEXT');
    await _ensureV2Column('local_orders', 'client_created_at', 'INTEGER');
    await _ensureV2Column('local_orders', 'expected_payable_paise', 'INTEGER');

    await _ensureV2Column('local_order_line_items', 'gst_rate_pct_snapshot', 'REAL NOT NULL DEFAULT 18.0');
    await _ensureV2Column('local_order_line_items', 'unit_snapshot', "TEXT NOT NULL DEFAULT 'Nos'");

    await customStatement('''
      CREATE TABLE IF NOT EXISTS local_customers (
        id TEXT NOT NULL,
        environment TEXT NOT NULL DEFAULT 'local',
        owner_user_id TEXT NOT NULL,
        name TEXT NOT NULL,
        phone TEXT,
        gstin TEXT,
        state_code TEXT,
        gst_registration_type TEXT NOT NULL DEFAULT 'UNKNOWN',
        credit_limit REAL NOT NULL DEFAULT 0,
        is_unlimited_credit INTEGER NOT NULL DEFAULT 1,
        is_active INTEGER NOT NULL DEFAULT 1,
        cached_at INTEGER NOT NULL,
        PRIMARY KEY (id, environment, owner_user_id)
      )
    ''');

    await customStatement('''
      CREATE TABLE IF NOT EXISTS local_cache_metadata (
        scope_key TEXT PRIMARY KEY,
        environment TEXT NOT NULL,
        owner_user_id TEXT NOT NULL,
        resource TEXT NOT NULL,
        refreshed_at INTEGER NOT NULL,
        policy_version INTEGER NOT NULL DEFAULT 1
      )
    ''');

    await customStatement('''
      CREATE TABLE IF NOT EXISTS local_scoped_carts (
        scope_key TEXT PRIMARY KEY,
        environment TEXT NOT NULL,
        owner_user_id TEXT NOT NULL,
        scope_id TEXT NOT NULL,
        revision TEXT NOT NULL,
        pending_draft_id TEXT,
        items_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await _ensureV2Column('local_scoped_carts', 'is_deleted', 'INTEGER NOT NULL DEFAULT 0');
    await _ensureV2Column('local_scoped_carts', 'pending_draft_fp', 'TEXT');
    await _ensureV2Column('local_scoped_carts', 'last_op_id', 'TEXT');
    await _ensureV2Column('local_scoped_carts', 'reconciled_at', 'INTEGER');
    await _ensureV2Column('local_scoped_carts', 'migrated_from_prefs', 'INTEGER NOT NULL DEFAULT 0');

    await customStatement('''
      CREATE TABLE IF NOT EXISTS local_cart_reconciliations (
        scope_key TEXT NOT NULL,
        op_id TEXT NOT NULL,
        revision TEXT NOT NULL,
        outcome TEXT NOT NULL,
        reconciled_at INTEGER NOT NULL,
        PRIMARY KEY (scope_key, op_id)
      )
    ''');

    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_orders_scope_pending '
      'ON local_orders (environment, owner_user_id, pending_sync, sync_state, next_retry_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_order_lines_order '
      'ON local_order_line_items (order_id)',
    );
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _applyV2Schema();
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await _applyV2Schema();
            // Quarantine pre-existing ownerless pending v1 drafts for supervised recovery
            // (never assign them to the next login).
            await customStatement(
              "UPDATE local_orders "
              "SET sync_state = 'NEEDS_REVIEW', "
              "    last_error = 'Legacy ownerless draft quarantined during v2 upgrade' "
              "WHERE pending_sync = 1 AND (owner_user_id IS NULL OR owner_user_id = '')",
            );
            await customStatement(
              "UPDATE local_orders "
              "SET sync_state = 'CONFIRMED' "
              "WHERE pending_sync = 0 AND remote_id IS NOT NULL",
            );
          }
        },
        beforeOpen: (details) async {
          await _applyV2Schema();
        },
      );
}

// ── Singleton accessor ────────────────────────────────────────

class LocalDatabase {
  LocalDatabase._();
  static final LocalDatabase instance = LocalDatabase._();

  AppDatabase? _db;
  bool get isInitialized => _db != null;
  AppDatabase get db {
    final current = _db;
    if (current == null) {
      throw StateError('LocalDatabase has not been initialized.');
    }
    return current;
  }

  set db(AppDatabase value) => _db = value;

  Future<void> closeAndReset() async {
    final current = _db;
    _db = null;
    if (current != null) {
      await current.close();
    }
  }

  static String _sqlStringLiteral(String value) => "'${value.replaceAll("'", "''")}'";

  static Future<bool> _verifySnapshotIntegrity(File snapshotFile) async {
    if (!await snapshotFile.exists() || await snapshotFile.length() == 0) return false;
    final check = _RawSqliteRunner(NativeDatabase(snapshotFile));
    try {
      await check.ensureOpen();
      final res = await check.customSelect('PRAGMA integrity_check').getSingle();
      final msg = res.data.values.first?.toString().toLowerCase() ?? '';
      return msg == 'ok';
    } catch (_) {
      return false;
    } finally {
      await check.close();
    }
  }

  static Future<Map<String, int>> _readUserTableCounts(_RawSqliteRunner runner) async {
    final tables = await runner
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
        )
        .get();
    final counts = <String, int>{};
    for (final row in tables) {
      final name = row.read<String>('name');
      final quoted = '"${name.replaceAll('"', '""')}"';
      final c = await runner.customSelect('SELECT COUNT(*) AS n FROM $quoted').getSingle();
      counts[name] = c.read<int>('n');
    }
    return counts;
  }

  /// Creates a consistent, WAL-inclusive pre-upgrade backup using SQLite's `VACUUM INTO`,
  /// verifies `PRAGMA integrity_check` and table row counts, and atomically publishes
  /// `<file>.v1.bak`. Rejects any corrupt pre-existing backup and never overwrites a valid copy.
  static Future<File?> createPreUpgradeBackup(File file) async {
    if (!await file.exists()) return null;
    final backup = File('${file.path}.v1.bak');
    if (await backup.exists()) {
      final existingValid = await _verifySnapshotIntegrity(backup);
      if (existingValid) return backup;
      throw StateError(
        'Existing pre-upgrade backup at ${backup.path} failed SQLite integrity verification; '
        'aborting upgrade rather than overwriting the only copy.',
      );
    }

    final tmp = File('${file.path}.v1.bak.tmp');
    if (await tmp.exists()) {
      await tmp.delete();
    }

    final source = _RawSqliteRunner(NativeDatabase(file));
    try {
      await source.ensureOpen();
      final sourceCounts = await _readUserTableCounts(source);
      await source.customStatement('VACUUM INTO ${_sqlStringLiteral(tmp.path)}');

      final snap = _RawSqliteRunner(NativeDatabase(tmp));
      try {
        await snap.ensureOpen();
        final integrity = await snap.customSelect('PRAGMA integrity_check').getSingle();
        final integrityText = integrity.data.values.first?.toString().toLowerCase() ?? '';
        if (integrityText != 'ok') {
          throw StateError('Snapshot integrity_check failed: $integrityText');
        }
        final snapCounts = await _readUserTableCounts(snap);
        for (final entry in sourceCounts.entries) {
          if (snapCounts[entry.key] != entry.value) {
            throw StateError(
              'Snapshot row-count mismatch on table ${entry.key}: '
              'source=${entry.value}, snapshot=${snapCounts[entry.key]}',
            );
          }
        }
      } finally {
        await snap.close();
      }
    } catch (e) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      await source.close();
    }

    // Atomically publish verified snapshot
    return tmp.rename(backup.path);
  }

  Future<void> init() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, AppConfig.target.databaseName));
    await createPreUpgradeBackup(file);
    db = AppDatabase(NativeDatabase(file));
  }
}

/// Lightweight raw Drift executor used exclusively for WAL-safe snapshots and integrity checks
/// without triggering AppDatabase schema migrations on the source or backup files.
class _RawSqliteRunner extends GeneratedDatabase {
  _RawSqliteRunner(super.e);

  @override
  int get schemaVersion => 1;

  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (_) async {},
        onUpgrade: (_, _, _) async {},
      );

  Future<void> ensureOpen() async {
    await customSelect('SELECT 1').get();
  }
}
