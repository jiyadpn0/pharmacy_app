import 'package:sqflite/sqflite.dart';
import '../database/db_helper.dart';
import '../models/erp_models.dart';
import '../services/server_config_service.dart';
import '../services/supabase_sync_service.dart';

/// Repository handling database operations for Master Data entities:
/// Suppliers, Patients, Doctors, Staff, Accounts, Racks, Generics, Categories, Manufacturers.
class MasterDataRepository {
  final DbHelper _dbHelper;

  MasterDataRepository({DbHelper? dbHelper})
      : _dbHelper = dbHelper ?? DbHelper.instance;

  Future<Database> get _db => _dbHelper.database;

  String get _activeBranch => ServerConfigService.instance.storeBranchId;

  Future<List<Map<String, dynamic>>> _queryScoped(
    Database db,
    String table, {
    String orderBy = 'name ASC',
  }) async {
    final List<dynamic> args = [];
    final suffix = await DbHelper.buildScopedFilterSuffix(
      db,
      table,
      args,
      branchId: _activeBranch,
    );
    return await db.query(
      table,
      where: '1 = 1$suffix',
      whereArgs: args,
      orderBy: orderBy,
    );
  }

  // =========================================================
  // SUPPLIERS
  // =========================================================

  Future<List<Supplier>> fetchSuppliers() async {
    final db = await _db;
    final maps = await _queryScoped(db, 'suppliers');
    return maps.map((m) => Supplier.fromMap(m)).toList();
  }

  Future<void> insertSupplier(Supplier supplier) async {
    final db = await _db;
    final map = await DbHelper.stampSyncMetadata(
      db,
      'suppliers',
      supplier.toMap(),
      branchId: _activeBranch,
    );
    await db.insert('suppliers', map, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> updateSupplier(Supplier supplier) async {
    await _dbHelper.markDirtyAndUpdate(
      'suppliers',
      supplier.toMap(),
      'id = ?',
      [supplier.id],
    );
  }

  Future<void> deleteSupplier(String id) async {
    await _dbHelper.markDirtyAndUpdate('suppliers', {'is_deleted': 1}, 'id = ?', [id]);
    await _dbHelper.queueDeletion('suppliers', id);
  }

  // =========================================================
  // PATIENTS
  // =========================================================

  Future<List<Patient>> fetchPatients() async {
    final db = await _db;
    final maps = await _queryScoped(db, 'patients');
    return maps.map((m) => Patient.fromMap(m)).toList();
  }

  Future<void> insertPatient(Patient patient) async {
    final db = await _db;
    final map = await DbHelper.stampSyncMetadata(
      db,
      'patients',
      patient.toMap(),
      branchId: _activeBranch,
    );
    await db.insert('patients', map, conflictAlgorithm: ConflictAlgorithm.abort);
    try {
      SupabaseSyncService.instance.pushCustomer(map);
    } catch (_) {}
  }

  Future<void> updatePatient(Patient patient) async {
    await _dbHelper.markDirtyAndUpdate(
      'patients',
      patient.toMap(),
      'id = ?',
      [patient.id],
    );
    try {
      SupabaseSyncService.instance.pushCustomer(patient.toMap());
    } catch (_) {}
  }

  Future<void> deletePatient(String id) async {
    await _dbHelper.markDirtyAndUpdate('patients', {'is_deleted': 1}, 'id = ?', [id]);
    await _dbHelper.queueDeletion('patients', id);
  }

  // =========================================================
  // DOCTORS
  // =========================================================

  Future<List<Doctor>> fetchDoctors() async {
    final db = await _db;
    final maps = await _queryScoped(db, 'doctors');
    return maps.map((m) => Doctor.fromMap(m)).toList();
  }

  Future<void> insertDoctor(Doctor doctor) async {
    final db = await _db;
    final map = await DbHelper.stampSyncMetadata(
      db,
      'doctors',
      doctor.toMap(),
      branchId: _activeBranch,
    );
    await db.insert('doctors', map, conflictAlgorithm: ConflictAlgorithm.abort);
  }

  Future<void> updateDoctor(Doctor doctor) async {
    await _dbHelper.markDirtyAndUpdate(
      'doctors',
      doctor.toMap(),
      'id = ?',
      [doctor.id],
    );
  }

  Future<void> deleteDoctor(String id) async {
    await _dbHelper.markDirtyAndUpdate('doctors', {'is_deleted': 1}, 'id = ?', [id]);
    await _dbHelper.queueDeletion('doctors', id);
  }

  // =========================================================
  // STAFF
  // =========================================================

  Future<List<Staff>> fetchStaff() async {
    final db = await _db;
    final maps = await _queryScoped(db, 'staff');
    return maps.map((m) => Staff.fromMap(m)).toList();
  }

  Future<void> insertStaff(Staff staff) async {
    final db = await _db;
    final map = await DbHelper.stampSyncMetadata(
      db,
      'staff',
      staff.toMap(),
      branchId: _activeBranch,
    );
    await db.insert('staff', map, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> updateStaff(Staff staff) async {
    await _dbHelper.markDirtyAndUpdate(
      'staff',
      staff.toMap(),
      'id = ?',
      [staff.id],
    );
  }

  Future<void> deleteStaff(String id) async {
    await _dbHelper.markDirtyAndUpdate('staff', {'is_deleted': 1}, 'id = ?', [id]);
    await _dbHelper.queueDeletion('staff', id);
  }

  // =========================================================
  // ACCOUNTS / LEDGERS
  // =========================================================

  Future<List<Map<String, dynamic>>> fetchAccounts() async {
    final db = await _db;
    try {
      return await _queryScoped(db, 'accounts');
    } catch (_) {
      return await _queryScoped(db, 'account_master');
    }
  }

  Future<void> insertAccount(Map<String, dynamic> accountData) async {
    final db = await _db;
    try {
      final map = await DbHelper.stampSyncMetadata(
        db,
        'accounts',
        accountData,
        branchId: _activeBranch,
      );
      await db.insert('accounts', map, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {
      final map = await DbHelper.stampSyncMetadata(
        db,
        'account_master',
        accountData,
        branchId: _activeBranch,
      );
      await db.insert('account_master', map, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> updateAccount(String id, Map<String, dynamic> accountData) async {
    try {
      await _dbHelper.markDirtyAndUpdate('accounts', accountData, 'id = ?', [id]);
    } catch (_) {
      await _dbHelper.markDirtyAndUpdate('account_master', accountData, 'id = ?', [id]);
    }
  }

  Future<void> deleteAccount(String id) async {
    try {
      await _dbHelper.markDirtyAndUpdate('accounts', {'is_deleted': 1}, 'id = ?', [id]);
      await _dbHelper.queueDeletion('accounts', id);
    } catch (_) {
      await _dbHelper.markDirtyAndUpdate('account_master', {'is_deleted': 1}, 'id = ?', [id]);
      await _dbHelper.queueDeletion('account_master', id);
    }
  }

  // =========================================================
  // RACKS
  // =========================================================

  Future<List<Map<String, dynamic>>> fetchRacks() async {
    final db = await _db;
    return await _queryScoped(db, 'racks');
  }

  Future<void> insertRack(String name, {bool isActive = true}) async {
    final db = await _db;
    final payload = await DbHelper.stampSyncMetadata(
      db,
      'racks',
      {
        'id': name,
        'name': name,
        'is_active': isActive ? 1 : 0,
      },
      branchId: _activeBranch,
    );
    await db.insert(
      'racks',
      payload,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> deleteRack(String name) async {
    await _dbHelper.markDirtyAndUpdate(
      'racks',
      {'is_deleted': 1},
      'name = ? OR id = ?',
      [name, name],
    );
    await _dbHelper.queueDeletion('racks', name);
  }

  // =========================================================
  // GENERICS
  // =========================================================

  Future<List<Map<String, dynamic>>> fetchGenerics() async {
    final db = await _db;
    return await _queryScoped(db, 'generics');
  }

  Future<void> insertGeneric(String name, {String use = '', bool isActive = true}) async {
    final db = await _db;
    final payload = await DbHelper.stampSyncMetadata(
      db,
      'generics',
      {
        'id': name,
        'name': name,
        'use': use,
        'is_active': isActive ? 1 : 0,
      },
      branchId: _activeBranch,
    );
    await db.insert(
      'generics',
      payload,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteGeneric(String name) async {
    await _dbHelper.markDirtyAndUpdate(
      'generics',
      {'is_deleted': 1},
      'name = ? OR id = ?',
      [name, name],
    );
    await _dbHelper.queueDeletion('generics', name);
  }

  // =========================================================
  // CATEGORIES & MANUFACTURERS
  // =========================================================

  Future<List<Map<String, dynamic>>> fetchCategories() async {
    final db = await _db;
    return await _queryScoped(db, 'categories');
  }

  Future<void> insertCategory(String name) async {
    final db = await _db;
    final payload = await DbHelper.stampSyncMetadata(
      db,
      'categories',
      {
        'id': name,
        'name': name,
      },
      branchId: _activeBranch,
    );
    await db.insert(
      'categories',
      payload,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<List<Map<String, dynamic>>> fetchManufacturers() async {
    final db = await _db;
    return await _queryScoped(db, 'manufacturers');
  }

  Future<void> insertManufacturer(String name) async {
    final db = await _db;
    final payload = await DbHelper.stampSyncMetadata(
      db,
      'manufacturers',
      {
        'id': name,
        'name': name,
      },
      branchId: _activeBranch,
    );
    await db.insert(
      'manufacturers',
      payload,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> deleteManufacturer(String name) async {
    await _dbHelper.markDirtyAndUpdate(
      'manufacturers',
      {'is_deleted': 1},
      'name = ? OR id = ?',
      [name, name],
    );
    await _dbHelper.queueDeletion('manufacturers', name);
  }
}
