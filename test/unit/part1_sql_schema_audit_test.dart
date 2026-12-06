import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/providers/pharmacy_provider.dart';
import 'package:pharmacy_app/providers/pharmacy_report_queries.dart';
import 'package:pharmacy_app/services/blocking_dependency_service.dart';
import 'package:pharmacy_app/services/buy_planning_service.dart';
import 'package:pharmacy_app/services/catalog_search_service.dart';
import 'package:pharmacy_app/services/chronic_refill_service.dart';
import 'package:pharmacy_app/services/customer_ledger_service.dart';
import 'package:pharmacy_app/services/daily_snapshot_service.dart';
import 'package:pharmacy_app/services/database_maintenance_service.dart';
import 'package:pharmacy_app/services/day_closing_service.dart';
import 'package:pharmacy_app/services/draft_service.dart';
import 'package:pharmacy_app/services/expiry_alert_service.dart';
import 'package:pharmacy_app/services/gst_report_service.dart';
import 'package:pharmacy_app/services/gstr2b_reconciliation_service.dart';
import 'package:pharmacy_app/services/schedule_h1_register_service.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supplier_ledger_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalDbPath;
  late Directory tempRootDir;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    originalDbPath = await databaseFactory.getDatabasesPath();
  });

  tearDownAll(() async {
    await databaseFactory.setDatabasesPath(originalDbPath);
  });

  setUp(() async {
    tempRootDir = await Directory.systemTemp.createTemp('pharmapro_part1_sql_');
    await databaseFactory.setDatabasesPath(tempRootDir.path);
    SharedPreferences.setMockInitialValues({
      'is_server_mode': false,
      'is_offline_mode_selected': true,
      'store_branch_id': 'MAIN_STORE',
      'terminal_id': 'POS-01',
    });
    await ServerConfigService.instance.init();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => tempRootDir.path,
    );

    await DbHelper.instance.closeDatabase();
    DbHelper.instance.setMockDatabase(null);
  });

  tearDown(() async {
    await DbHelper.instance.closeDatabase();
    DbHelper.instance.setMockDatabase(null);
    try {
      if (await tempRootDir.exists()) {
        await tempRootDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  bool containsSqlError(String line) {
    final lower = line.toLowerCase();
    return lower.contains('databaseexception') ||
        lower.contains('sqliteexception') ||
        lower.contains('no such column') ||
        lower.contains('no such table') ||
        lower.contains('foreign key constraint failed') ||
        lower.contains('syntax error') ||
        lower.contains('sanitizelegacyentrynumbers error') ||
        lower.contains('_ensureperformanceindexes note') ||
        lower.contains('cleanupduplicateitems note') ||
        lower.contains('loadrecentdocumentsfromdb error') ||
        lower.contains('db load error') ||
        lower.contains('fts5 initialization note');
  }

  group('Part 1: SQL, Schema & Legacy Migration Audit', () {
    test('Fresh v80 DbHelper boot creates all tables, indexes & FTS5 triggers cleanly with zero SQL errors', () async {
      final List<String> logs = [];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };

      late Database db;
      try {
        db = await DbHelper.instance.database;
        // Let any unawaited startup cleanup complete before closing tempDir
        await Future.delayed(const Duration(milliseconds: 150));
      } finally {
        debugPrint = originalDebugPrint;
      }

      final sqlErrors = logs.where(containsSqlError).toList();
      expect(sqlErrors, isEmpty, reason: 'Unexpected SQL errors on fresh boot: $sqlErrors');

      final tablesRes = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      final tableNames = tablesRes.map((r) => r['name'].toString()).toSet();

      expect(tableNames, containsAll([
        'categories',
        'racks',
        'manufacturers',
        'generics',
        'accounts',
        'staff',
        'product_master',
        'stock_batches',
        'batch_master',
        'stock_ledger',
        'sales_invoices',
        'sales_items',
        'purchase_entries',
        'purchase_items',
        'suppliers',
        'patients',
        'doctors',
        'sales_return_invoices',
        'sales_return_items',
        'purchase_return_entries',
        'purchase_return_items',
        'prescriptions',
        'prescription_items',
        'supplier_payments',
        'patient_payments',
        'supplier_credit_notes',
        'stock_adjustments',
        'stock_adjustment_items',
        'stock_write_offs',
        'ProductMappings',
        'system_security',
        'system_audit_logs',
        'edit_history_logs',
        'voucher_sequences',
        'monthly_closing_balances',
        'rack_history',
        'stock_enquiries',
        'pending_deletions',
        'sync_deletions_queue',
        'draft_bills',
        'parked_sales',
        'order_confirmations',
        'order_confirmation_items',
        'stock_outbox',
        'processed_sync_events',
        'product_search_fts',
      ]));

      final idxRes = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='index'",
      );
      final indexNames = idxRes.map((r) => r['name'].toString()).toSet();

      // Specifically assert all indexes that previously failed or were skipped silently!
      expect(indexNames, containsAll([
        'idx_accounts_name',
        'idx_batches_prod_lookup',
        'idx_pm_schedule',
        'idx_sales_inv_date_clean',
        'idx_pur_entries_date_clean',
        'idx_sales_ret_date_clean',
        'idx_pur_ret_date_clean',
        'idx_pur_items_hist_fast',
        'idx_pur_items_pid_fast',
        'idx_sales_items_hist_fast',
        'idx_sales_items_pid_fast',
        'idx_pur_entries_rowid_date',
        'idx_sales_inv_rowid_date',
        'idx_sb_prod_stock',
        'idx_sb_batch_nocase',
        'idx_sales_items_inv_prod',
        'idx_pur_items_entry_prod',
        'idx_stock_batches_branch_product',
        'idx_sales_branch_date',
        'idx_ledger_branch_batch',
        'idx_outbox_status_retries',
      ]));

      // Verify FTS5 INSERT / UPDATE / DELETE triggers work including sku
      await db.insert('product_master', {
        'id': 'PROD_FTS_1',
        'name': 'Dolo 650mg Tablet',
        'generic_name': 'Paracetamol',
        'barcode': '890123456',
        'sku': 'SKU-DOLO',
        'hsn_code': '3004',
        'rack_id': 'A1',
      });
      var ftsHits = await db.rawQuery(
        "SELECT id, sku FROM product_search_fts WHERE product_search_fts MATCH 'Dolo'",
      );
      expect(ftsHits.length, 1);
      expect(ftsHits.first['sku'], 'SKU-DOLO');

      await db.update(
        'product_master',
        {'name': 'Dolo 650 Extra'},
        where: 'id = ?',
        whereArgs: ['PROD_FTS_1'],
      );
      ftsHits = await db.rawQuery(
        "SELECT id FROM product_search_fts WHERE product_search_fts MATCH 'Extra'",
      );
      expect(ftsHits.length, 1);

      await db.delete('product_master', where: 'id = ?', whereArgs: ['PROD_FTS_1']);
      ftsHits = await db.rawQuery(
        "SELECT id FROM product_search_fts WHERE id = 'PROD_FTS_1'",
      );
      expect(ftsHits, isEmpty);
    });

    test('Legacy v38 database upgrades to v80, sanitizes dirty entry_no & dates cleanly without FK failure', () async {
      final legacyPath = p.join(tempRootDir.path, 'pharmacy.db');

      // Build an old v38 schema database with legacy dirty records
      final oldDb = await databaseFactory.openDatabase(
        legacyPath,
        options: OpenDatabaseOptions(
          version: 38,
          onCreate: (db, version) async {
            await db.execute('CREATE TABLE categories (id TEXT PRIMARY KEY, name TEXT NOT NULL, is_active INTEGER DEFAULT 1)');
            await db.execute('CREATE TABLE racks (id TEXT PRIMARY KEY, name TEXT NOT NULL)');
            await db.execute('CREATE TABLE manufacturers (id TEXT PRIMARY KEY, name TEXT NOT NULL, is_active INTEGER DEFAULT 1)');
            await db.execute('CREATE TABLE generics (id TEXT PRIMARY KEY, name TEXT NOT NULL, is_active INTEGER DEFAULT 1)');
            await db.execute('''
              CREATE TABLE product_master (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                generic_name TEXT,
                manufacturer_id TEXT,
                category_id TEXT,
                sub_category_id TEXT,
                rack_id TEXT,
                hsn_code TEXT,
                gst_percent REAL DEFAULT 12.0,
                s_disc_percent REAL DEFAULT 0.0,
                schedule TEXT DEFAULT 'H',
                reorder_level INTEGER DEFAULT 10,
                max_level INTEGER DEFAULT 100,
                unit TEXT DEFAULT 'Strip',
                packing INTEGER DEFAULT 10,
                mrp REAL DEFAULT 0.0,
                purchase_rate REAL DEFAULT 0.0,
                sale_rate REAL DEFAULT 0.0,
                patent TEXT,
                barcode TEXT,
                is_controlled INTEGER DEFAULT 0,
                is_banned INTEGER DEFAULT 0,
                is_nrx INTEGER DEFAULT 0,
                is_active INTEGER DEFAULT 1
              )
            ''');
            await db.execute('''
              CREATE TABLE stock_batches (
                product_id TEXT,
                batch_number TEXT,
                expiry_date TEXT,
                current_stock INTEGER DEFAULT 0,
                purchase_rate REAL DEFAULT 0.0,
                mrp REAL DEFAULT 0.0,
                sale_rate REAL DEFAULT 0.0,
                packing INTEGER DEFAULT 1,
                PRIMARY KEY (product_id, batch_number)
              )
            ''');
            await db.execute('''
              CREATE TABLE sales_invoices (
                entry_no TEXT PRIMARY KEY,
                invoice_no TEXT,
                date TEXT NOT NULL,
                customer_acc TEXT,
                patient TEXT,
                mobile TEXT,
                doctor TEXT,
                sub_total REAL DEFAULT 0.0,
                grand_total REAL DEFAULT 0.0,
                payment_mode TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE sales_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                invoice_no TEXT,
                product_id TEXT,
                product_name TEXT,
                batch_number TEXT,
                expiry_date TEXT,
                qty INTEGER,
                quantity INTEGER,
                packin INTEGER,
                mrp REAL,
                s_rate REAL,
                sale_rate REAL,
                gst_percent REAL,
                gst_amt REAL,
                total REAL,
                FOREIGN KEY (invoice_no) REFERENCES sales_invoices (entry_no)
              )
            ''');
            await db.execute('''
              CREATE TABLE purchase_entries (
                entry_no TEXT PRIMARY KEY,
                date TEXT NOT NULL,
                supplier_name TEXT,
                sup_inv_no TEXT,
                grand_total REAL DEFAULT 0.0
              )
            ''');
            await db.execute('''
              CREATE TABLE purchase_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                entry_no TEXT,
                product_id TEXT,
                product_name TEXT,
                batch TEXT,
                expiry TEXT,
                packin INTEGER,
                qty INTEGER,
                f_qty INTEGER,
                mrp REAL,
                p_rate REAL,
                net REAL,
                gst_percent REAL,
                gst_amt REAL,
                total REAL,
                FOREIGN KEY (entry_no) REFERENCES purchase_entries (entry_no)
              )
            ''');
            await db.execute('CREATE TABLE sales_return_invoices (entry_no TEXT PRIMARY KEY, date TEXT NOT NULL, patient TEXT, grand_total REAL DEFAULT 0.0)');
            await db.execute('CREATE TABLE sales_return_items (id INTEGER PRIMARY KEY AUTOINCREMENT, return_no TEXT, product_id TEXT, product_name TEXT, batch_number TEXT, quantity INTEGER, total REAL)');
            await db.execute('CREATE TABLE purchase_return_entries (entry_no TEXT PRIMARY KEY, date TEXT NOT NULL, supplier_name TEXT, grand_total REAL DEFAULT 0.0)');
            await db.execute('CREATE TABLE purchase_return_items (id INTEGER PRIMARY KEY AUTOINCREMENT, entry_no TEXT, product_name TEXT, batch TEXT, qty INTEGER, total REAL)');
            await db.execute('CREATE TABLE prescriptions (id TEXT PRIMARY KEY, date TEXT)');
            await db.execute('CREATE TABLE stock_adjustments (entry_no TEXT PRIMARY KEY, date TEXT NOT NULL, reason TEXT)');
            await db.execute('CREATE TABLE stock_adjustment_items (id INTEGER PRIMARY KEY AUTOINCREMENT, adjustment_no TEXT, product_id TEXT, batch_number TEXT, qty INTEGER, total REAL)');
            await db.execute('CREATE TABLE stock_write_offs (id TEXT PRIMARY KEY, date TEXT NOT NULL, product_id TEXT, batch_number TEXT, quantity INTEGER)');
            await db.execute('CREATE TABLE ProductMappings (id INTEGER PRIMARY KEY AUTOINCREMENT, wholesaler_name TEXT, external_name TEXT, internal_name TEXT, product_id TEXT)');
            await db.execute('CREATE TABLE supplier_payments (id TEXT PRIMARY KEY, supplier_name TEXT, date TEXT, amount REAL)');
            await db.execute('CREATE TABLE supplier_credit_notes (id TEXT PRIMARY KEY, supplier_name TEXT, date TEXT, amount REAL)');

            await db.insert('product_master', {
              'id': 'P1',
              'name': 'Legacy Med',
              'packing': 10,
              'mrp': 100.0,
            });
            await db.insert('stock_batches', {
              'product_id': 'P1',
              'batch_number': 'B1',
              'expiry_date': '2027-12-31',
              'current_stock': 20,
              'mrp': 100.0,
            });
            await db.insert('sales_invoices', {
              'entry_no': 'T1-5',
              'invoice_no': 'T1-5',
              'date': '15/05/2026',
              'customer_acc': 'Cash',
              'patient': 'Legacy Patient',
              'grand_total': 100.0,
            });
            await db.insert('sales_items', {
              'invoice_no': 'T1-5',
              'product_id': 'P1',
              'product_name': 'Legacy Med',
              'batch_number': 'B1',
              'qty': 2,
              'quantity': 2,
              'total': 100.0,
            });
            await db.insert('purchase_entries', {
              'entry_no': 'PUR-3',
              'date': '2026-05-10',
              'supplier_name': 'Legacy Wholesaler',
              'sup_inv_no': 'INV003',
              'grand_total': 500.0,
            });
            await db.insert('purchase_items', {
              'entry_no': 'PUR-3',
              'product_id': 'P1',
              'product_name': 'Legacy Med',
              'batch': 'B1',
              'qty': 10,
              'total': 500.0,
            });
          },
        ),
      );
      await oldDb.close();

      final List<String> logs = [];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };

      late Database upgradedDb;
      try {
        upgradedDb = await DbHelper.instance.database;
        await Future.delayed(const Duration(milliseconds: 150));
      } finally {
        debugPrint = originalDebugPrint;
      }

      final sqlErrors = logs.where(containsSqlError).toList();
      expect(sqlErrors, isEmpty, reason: 'Unexpected SQL errors during v38->v80 upgrade: $sqlErrors');

      // Verify dirty entry numbers sanitized across parent & child tables
      final salesRows = await upgradedDb.query('sales_invoices');
      expect(salesRows.length, 1);
      expect(salesRows.first['entry_no'], '5');
      expect(salesRows.first['invoice_no'], '5');
      expect(salesRows.first['date'], '2026-05-15T00:00:00.000');
      expect(salesRows.first['financial_year'], '2026-27');

      final salesItemRows = await upgradedDb.query('sales_items');
      expect(salesItemRows.first['invoice_no'], '5');

      final purRows = await upgradedDb.query('purchase_entries');
      expect(purRows.first['entry_no'], '3');

      final purItemRows = await upgradedDb.query('purchase_items');
      expect(purItemRows.first['entry_no'], '3');

      // Verify newly created accounts seeded
      final accRows = await upgradedDb.query('accounts');
      expect(accRows.map((a) => a['name']).toList(), containsAll(['CASH', 'UPI']));
    });

    test('All services, reports & provider SQL queries execute with ZERO SQLite errors on populated + edge data', () async {
      final db = await DbHelper.instance.database;
      await Future.delayed(const Duration(milliseconds: 150));

      final now = DateTime.now();
      final todayStr = DateFormat('yyyy-MM-dd').format(now);
      final chronicDateStr = DateFormat('yyyy-MM-dd').format(now.subtract(const Duration(days: 25)));
      final expSoonStr = DateFormat('yyyy-MM-dd').format(now.add(const Duration(days: 20)));
      final fy = now.month >= 4
          ? '${now.year}-${(now.year + 1).toString().substring(2)}'
          : '${now.year - 1}-${now.year.toString().substring(2)}';

      await db.insert('suppliers', {
        'id': 'SUP1',
        'name': 'Apex Pharma Distributors',
        'current_balance': 850.0,
        'is_active': 1,
      });
      await db.insert('patients', {
        'id': 'PAT1',
        'name': 'Rohan Verma',
        'mobile': '9876543210',
        'current_balance': 200.0,
        'is_active': 1,
      });
      await db.insert('product_master', {
        'id': 'P100',
        'name': 'Augmentin 625 Duo',
        'generic_name': 'Amoxycillin + Clavulanic Acid',
        'category_id': 'Antibiotics',
        'hsn_code': '3004',
        'gst_percent': 12.0,
        'packing': 10,
        'mrp': 220.0,
        'purchase_rate': 150.0,
        'sale_rate': 200.0,
        'schedule': 'H1',
        'is_controlled': 1,
        'is_active': 1,
        'preferred_wholesale': 'Apex Pharma Distributors',
      });
      await db.insert('stock_batches', {
        'product_id': 'P100',
        'batch_number': 'AUG001',
        'expiry_date': expSoonStr,
        'current_stock': 5,
        'purchase_rate': 150.0,
        'landing_cost': 150.0,
        'mrp': 220.0,
        'sale_rate': 200.0,
        'gst_percent': 12.0,
        'supplier_name': 'Apex Pharma Distributors',
        'packing': 10,
        'is_active': 1,
        'financial_year': fy,
      });
      await db.insert('ProductMappings', {
        'wholesaler_name': 'Apex Pharma Distributors',
        'external_code': 'EXT100',
        'external_name': 'AUGMENTIN 625 TAB 10S',
        'internal_name': 'Augmentin 625 Duo',
        'product_id': 'P100',
      });

      // Purchase Entry + Items
      await db.insert('purchase_entries', {
        'entry_no': '10',
        'date': '${todayStr}T10:00:00.000',
        'supplier_name': 'Apex Pharma Distributors',
        'sup_inv_no': 'SUP-INV-99',
        'sub_total': 1000.0,
        'grand_total': 1120.0,
        'inv_total': 1120.0,
        'payment_status': 0,
        'payment_mode': 'CREDIT',
        'is_deleted': 0,
        'financial_year': fy,
      });
      await db.insert('purchase_items', {
        'entry_no': '10',
        'product_id': 'P100',
        'product_name': 'Augmentin 625 Duo',
        'batch': 'AUG001',
        'expiry': expSoonStr,
        'packin': 10,
        'qty': 10,
        'f_qty': 0,
        'mrp': 220.0,
        'p_rate': 100.0,
        'net': 1000.0,
        'gst_percent': 12.0,
        'gst_amt': 120.0,
        'total': 1120.0,
      });

      // Active Today Sale + 25-day Chronic Sale + Deleted Sale
      await db.insert('sales_invoices', {
        'entry_no': '101',
        'invoice_no': '101',
        'date': '${todayStr}T11:30:00.000',
        'customer_acc': 'Cash',
        'customer_name': 'Rohan Verma',
        'patient': 'Rohan Verma',
        'mobile': '9876543210',
        'doctor': 'Dr. Mehta',
        'sub_total': 200.0,
        'tax': 24.0,
        'grand_total': 224.0,
        'rcvd_amt': 224.0,
        'payment_mode': 'CASH',
        'is_paid': 1,
        'is_deleted': 0,
        'financial_year': fy,
      });
      await db.insert('sales_items', {
        'invoice_no': '101',
        'product_id': 'P100',
        'product_name': 'Augmentin 625 Duo',
        'batch_number': 'AUG001',
        'expiry_date': expSoonStr,
        'qty': 1,
        'quantity': 1,
        'packin': 10,
        'mrp': 220.0,
        's_rate': 200.0,
        'sale_rate': 200.0,
        'gst_percent': 12.0,
        'gst_amt': 24.0,
        'cgst_amt': 12.0,
        'sgst_amt': 12.0,
        'igst_amt': 0.0,
        'total': 224.0,
      });

      await db.insert('sales_invoices', {
        'entry_no': '99',
        'invoice_no': '99',
        'date': '${chronicDateStr}T09:00:00.000',
        'customer_acc': 'Credit',
        'patient': 'Rohan Verma',
        'mobile': '9876543210',
        'grand_total': 200.0,
        'is_paid': 0,
        'is_deleted': 0,
        'financial_year': fy,
      });
      await db.insert('sales_items', {
        'invoice_no': '99',
        'product_id': 'P100',
        'product_name': 'Augmentin 625 Duo',
        'batch_number': 'AUG001',
        'qty': 2,
        'quantity': 2,
        'packin': 10,
        's_rate': 100.0,
        'total': 200.0,
      });

      await db.insert('sales_invoices', {
        'entry_no': '102',
        'invoice_no': '102',
        'date': '${chronicDateStr}T10:00:00.000',
        'customer_acc': 'Cash',
        'patient': 'Deleted Patient',
        'mobile': '9999999999',
        'grand_total': 100.0,
        'is_deleted': 1,
        'financial_year': fy,
      });
      await db.insert('sales_items', {
        'invoice_no': '102',
        'product_id': 'P100',
        'product_name': 'Augmentin 625 Duo',
        'batch_number': 'AUG001',
        'qty': 1,
        'quantity': 1,
        's_rate': 100.0,
        'total': 100.0,
      });

      // Returns, Payments, Credit Notes, Adjustments, Write-offs
      await db.insert('sales_return_invoices', {
        'entry_no': 'SR1',
        'date': '${todayStr}T12:00:00.000',
        'customer_acc': 'Cash',
        'patient': 'Rohan Verma',
        'original_invoice_no': '101',
        'grand_total': 50.0,
        'is_deleted': 0,
        'financial_year': fy,
      });
      await db.insert('sales_return_items', {
        'return_no': 'SR1',
        'product_id': 'P100',
        'product_name': 'Augmentin 625 Duo',
        'batch_number': 'AUG001',
        'quantity': 1,
        'total': 50.0,
      });
      await db.insert('purchase_return_entries', {
        'entry_no': 'PR1',
        'date': '${todayStr}T13:00:00.000',
        'supplier_name': 'Apex Pharma Distributors',
        'original_purchase_no': 'SUP-INV-99',
        'grand_total': 112.0,
        'is_deleted': 0,
        'financial_year': fy,
      });
      await db.insert('purchase_return_items', {
        'entry_no': 'PR1',
        'product_name': 'Augmentin 625 Duo',
        'batch': 'AUG001',
        'qty': 1,
        'gst_percent': 12.0,
        'total': 112.0,
      });
      await db.insert('patient_payments', {
        'id': 'PP1',
        'patient_name': 'Rohan Verma',
        'date': '${todayStr}T14:00:00.000',
        'amount': 50.0,
        'payment_method': 'CASH',
      });
      await db.insert('supplier_payments', {
        'id': 'SP1',
        'supplier_name': 'Apex Pharma Distributors',
        'date': '${todayStr}T15:00:00.000',
        'amount': 150.0,
        'payment_method': 'CASH',
      });
      await db.insert('supplier_credit_notes', {
        'id': 'SCN1',
        'supplier_name': 'Apex Pharma Distributors',
        'date': '${todayStr}T16:00:00.000',
        'amount': 20.0,
      });
      await db.insert('stock_adjustments', {
        'entry_no': 'ADJ1',
        'date': '${todayStr}T17:00:00.000',
        'reason': 'Audit correction',
        'grand_total': -50.0,
        'is_deleted': 0,
        'financial_year': fy,
      });
      await db.insert('stock_adjustment_items', {
        'adjustment_no': 'ADJ1',
        'product_id': 'P100',
        'batch_number': 'AUG001',
        'qty': -1,
        'purchase_rate': 50.0,
        'total': -50.0,
      });

      final List<String> logs = [];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };

      try {
        // 1. BuyPlanningService (both base and advanced)
        final basePlan = await BuyPlanningService.instance.getBasePlanItems();
        expect(basePlan, isNotEmpty);
        final advPlan = await BuyPlanningService.instance.getAdvancedPlanItems();
        expect(advPlan, isNotEmpty);
        expect(advPlan.first.mappedName, contains('AUGMENTIN 625 TAB 10S'));
        expect(advPlan.first.firstPurchaseDate, isNotEmpty);

        // 2. ChronicRefillService (fixes patient_name / patient_mobile)
        final refills = await ChronicRefillService.instance.getPendingRefills();
        expect(refills.length, 1);
        expect(refills.first.patientName, 'Rohan Verma');
        expect(refills.first.patientMobile, '9876543210');

        // 3. ExpiryAlertService
        final expiring = await ExpiryAlertService.instance.getExpiringBatches(daysThreshold: 60);
        expect(expiring.length, 1);

        // 4. Customer & Supplier Ledgers
        final patLedger = await CustomerLedgerService.instance.fetchPatientLedger('Rohan Verma');
        expect(patLedger, isNotEmpty);
        expect(await CustomerLedgerService.instance.fetchAllPatientBalances(), containsPair('Rohan Verma', 200.0));
        expect(await CustomerLedgerService.instance.fetchPatientBalance('Rohan Verma'), 200.0);

        final supLedger = await SupplierLedgerService.instance.fetchSupplierLedger('Apex Pharma Distributors');
        expect(supLedger, isNotEmpty);
        final prEntry = supLedger.firstWhere((e) => e['type'] == 'PURCHASE RETURN');
        expect(prEntry['sup_inv_no'], 'SUP-INV-99');
        expect(await SupplierLedgerService.instance.fetchAllSupplierBalances(), containsPair('Apex Pharma Distributors', 850.0));

        // 5. DayClosingService
        final closing = await DayClosingService.instance.getDaySummary(now);
        expect(closing.cashSales, 224.0);
        expect(closing.cashReturns, 50.0);

        // 6. GST Report & GSTR-2B Reconciliation
        final hsnRows = await GstReportService.instance.fetchHsnSummary(
          now.subtract(const Duration(days: 30)),
          now.add(const Duration(days: 1)),
        );
        expect(hsnRows, isNotEmpty);
        final gstr3b = await GstReportService.instance.computeGstr3bSummary(
          now.subtract(const Duration(days: 30)),
          now.add(const Duration(days: 1)),
        );
        expect(gstr3b.outwardTotalTax, greaterThan(0));

        final gstr2bJson = jsonEncode({
          'b2b': [
            {
              'ctin': '32ABCDE1234F1Z5',
              'trdName': 'Apex Pharma Distributors',
              'inv': [
                {
                  'inum': 'SUP-INV-99',
                  'idt': todayStr,
                  'itms': [
                    {
                      'itm_det': {'txval': 1000.0, 'camt': 60.0, 'samt': 60.0}
                    }
                  ],
                }
              ],
            }
          ]
        });
        final reconItems = await Gstr2bReconciliationService.instance.reconcileGstr2bJson(gstr2bJson);
        expect(reconItems.length, 1);
        expect(reconItems.first.status, Gstr2bMatchStatus.matched);
        expect(reconItems.first.booksTaxAmt, 120.0);

        // 7. ScheduleH1RegisterService
        await ScheduleH1RegisterService.instance.logTransaction(ScheduleH1Record(
          date: todayStr,
          invoiceNo: '101',
          productName: 'Augmentin 625 Duo',
          batchNumber: 'AUG001',
          qty: 1,
          patientName: 'Rohan Verma',
          patientContact: '9876543210',
          doctorName: 'Dr. Mehta',
          doctorRegNo: 'REG123',
        ));
        final h1Rows = await ScheduleH1RegisterService.instance.getRecords();
        expect(h1Rows.length, 1);

        // 8. CatalogSearchService & BlockingDependencyService & DraftService
        final catHits = await CatalogSearchService.instance.searchMasterCatalog('Augmentin');
        expect(catHits, isNotEmpty);

        final blockers = await BlockingDependencyService.instance.findBlockingEntriesForBatch(
          productId: 'P100',
          productName: 'Augmentin 625 Duo',
          batchNumber: 'AUG001',
        );
        expect(blockers.length, greaterThanOrEqualTo(2));

        await DraftService.instance.saveDraft(
          draftKey: 'audit_draft',
          formType: 'SALES',
          data: {'customer': 'Rohan Verma', 'total': 224.0},
        );
        expect(await DraftService.instance.hasDraft('audit_draft'), isTrue);
        final draft = await DraftService.instance.getDraft('audit_draft');
        expect(draft?['customer'], 'Rohan Verma');
        await DraftService.instance.clearDraft('audit_draft');
        expect(await DraftService.instance.hasDraft('audit_draft'), isFalse);

        // 9. DailySnapshotService & DatabaseMaintenanceService
        final snap = await DailySnapshotService.instance.generateLocalSnapshot(date: now);
        expect(snap['total_invoices'], 1);

        final auditReport = await DatabaseMaintenanceService.instance.runPreFlightAudit(targetDb: db);
        expect(auditReport.sqliteIntegrityOk, isTrue);

        // 10. PharmacyProvider.getInvoiceItems & PharmacyReportQueries
        final provider = PharmacyProvider();
        provider.setSelectedFinancialYear(fy);
        await provider.loadFromDatabase();
        // Let background _initData() / syncVoucherSequences() finish cleanly before DB teardown
        await Future.delayed(const Duration(milliseconds: 500));

        final saleItems = await provider.getInvoiceItems('101');
        expect(saleItems.length, 1);
        expect(saleItems.first['s_rate'], 200.0);

        final purItems = await provider.getInvoiceItems('10', isPurchase: true);
        expect(purItems.length, 1);

        final srItems = await provider.getInvoiceItems('SR1', isSaleReturn: true);
        expect(srItems.length, 1);

        final prItems = await provider.getInvoiceItems('PR1', isPurchaseReturn: true);
        expect(prItems.length, 1);

        final fromDt = now.subtract(const Duration(days: 30));
        final toDt = now.add(const Duration(days: 1));
        final purchases = await PharmacyReportQueries.fetchPurchasesInDateRange(provider, fromDt, toDt);
        expect(purchases.length, 1);
        final saleReturns = await PharmacyReportQueries.fetchSaleReturnsInDateRange(provider, fromDt, toDt);
        expect(saleReturns.length, 1);
        final purchaseReturns = await PharmacyReportQueries.fetchPurchaseReturnsInDateRange(provider, fromDt, toDt);
        expect(purchaseReturns.length, 1);
        final adjustments = await PharmacyReportQueries.fetchStockAdjustmentsInDateRange(provider, fromDt, toDt);
        expect(adjustments.length, 1);
      } finally {
        debugPrint = originalDebugPrint;
      }

      final sqlErrors = logs.where(containsSqlError).toList();
      expect(sqlErrors, isEmpty, reason: 'Unexpected SQL errors across services/reports: $sqlErrors');
    });
  });
}
