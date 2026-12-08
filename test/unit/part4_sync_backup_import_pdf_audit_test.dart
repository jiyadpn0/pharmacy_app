// Some tests here are slow (UI fuzzing, sandbox flows against a local fake Supabase); allow 3 minutes
// so a busy machine does not fail them.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart' as ex;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fake_supabase_rest.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/models/erp_models.dart';
import 'package:pharmacy_app/models/product_ranking.dart';
import 'package:pharmacy_app/services/backup_service.dart';
import 'package:pharmacy_app/services/cloud_backup_service.dart';
import 'package:pharmacy_app/services/database_maintenance_service.dart';
import 'package:pharmacy_app/services/delta_sync_service.dart';
import 'package:pharmacy_app/services/esc_pos_printer_service.dart';
import 'package:pharmacy_app/services/excel_worker_service.dart';
import 'package:pharmacy_app/services/export_service.dart';
import 'package:pharmacy_app/services/gst_export_service.dart';
import 'package:pharmacy_app/services/gst_report_service.dart';
import 'package:pharmacy_app/services/lan_sync_service.dart';
import 'package:pharmacy_app/services/pdf_worker_service.dart';
import 'package:pharmacy_app/services/print_spooler_service.dart';
import 'package:pharmacy_app/services/product_import_service.dart';
import 'package:pharmacy_app/services/product_search_index.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/stock_outbox_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:pharmacy_app/services/update_checker_service.dart';

// Set to the local fake server's address by the test that needs it (no internet, no real project).
String _part4SupabaseUrl = 'http://127.0.0.1:1';
const String _part4SupabaseKey = 'sb_publishable_wKR8f4Vlcd5R3o4QCCuA1w_ZsXlVLsS';
const String _part4BlankBranch = 'PART4_BLANK_SANDBOX';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  Future<void> deleteBlankSandboxRows(String prodId, String invNo) async {
    final headers = {
      'apikey': _part4SupabaseKey,
      'Authorization': 'Bearer $_part4SupabaseKey',
      'Prefer': 'return=minimal',
    };
    try {
      await http.delete(
        Uri.parse(
            '$_part4SupabaseUrl/rest/v1/sales_items?invoice_no=eq.${Uri.encodeComponent(invNo)}&branch_id=eq.$_part4BlankBranch'),
        headers: headers,
      );
    } catch (_) {}
    try {
      await http.delete(
        Uri.parse(
            '$_part4SupabaseUrl/rest/v1/sales_invoices?entry_no=eq.${Uri.encodeComponent(invNo)}&branch_id=eq.$_part4BlankBranch'),
        headers: headers,
      );
    } catch (_) {}
    try {
      await http.delete(
        Uri.parse(
            '$_part4SupabaseUrl/rest/v1/product_master?id=eq.${Uri.encodeComponent(prodId)}&branch_id=eq.$_part4BlankBranch'),
        headers: headers,
      );
    } catch (_) {}
  }

  Future<Database> createFullSchemaInMemoryDb() async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await db.execute('''
      CREATE TABLE product_master (
        id TEXT PRIMARY KEY,
        name TEXT,
        generic_name TEXT,
        category_id TEXT,
        hsn_code TEXT,
        gst_percent REAL,
        packing INTEGER,
        barcode TEXT,
        reorder_level INTEGER,
        is_active INTEGER DEFAULT 1,
        updated_at TEXT,
        is_imported INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE'
      )
    ''');
    await db.execute('''
      CREATE TABLE products (
        id TEXT PRIMARY KEY,
        name TEXT,
        generic_name TEXT,
        hsn_code TEXT,
        gst_percent REAL,
        pack_size INTEGER,
        category TEXT,
        manufacturer TEXT,
        patent TEXT,
        mrp REAL,
        purchase_rate REAL,
        is_active INTEGER DEFAULT 1,
        updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_invoices (
        entry_no TEXT PRIMARY KEY,
        invoice_no TEXT,
        date TEXT,
        customer_acc TEXT,
        patient TEXT,
        grand_total REAL,
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        terminal_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_no TEXT,
        product_id TEXT,
        extra TEXT,
        qty INTEGER DEFAULT 1,
        total REAL DEFAULT 0.0,
        gst_amt REAL DEFAULT 0.0,
        cgst_amt REAL DEFAULT 0.0,
        sgst_amt REAL DEFAULT 0.0,
        igst_amt REAL DEFAULT 0.0,
        is_synced INTEGER DEFAULT 0,
        is_cloud_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_return_invoices (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        grand_total REAL DEFAULT 0.0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_return_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        return_no TEXT,
        product_id TEXT,
        qty INTEGER DEFAULT 0,
        gst_percent REAL DEFAULT 12.0,
        total REAL DEFAULT 0.0
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_entries (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        grand_total REAL DEFAULT 0.0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_no TEXT,
        product_id TEXT,
        net REAL DEFAULT 0.0,
        gst_amt REAL DEFAULT 0.0,
        total REAL DEFAULT 0.0
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_return_entries (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        grand_total REAL DEFAULT 0.0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_return_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_no TEXT,
        total REAL DEFAULT 0.0,
        gst_percent REAL DEFAULT 12.0
      )
    ''');
    await db.execute('''
      CREATE TABLE stock_outbox (
        id TEXT PRIMARY KEY,
        idempotency_key TEXT,
        operation_type TEXT,
        reference_no TEXT,
        branch_id TEXT,
        terminal_id TEXT,
        user_id TEXT,
        payload TEXT,
        status TEXT,
        error_message TEXT,
        created_at TEXT,
        updated_at TEXT,
        retry_count INTEGER DEFAULT 0,
        last_attempt_at TEXT
      )
    ''');
    return db;
  }

  group('Part 4 - Sync/Outbox, Backup/Restore, Import/Export & Print/Perf Audit', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'server_mode_enabled': false,
        'lan_sync_enabled': false,
        'auto_sync_enabled': false,
      });
    });

    tearDown(() async {
      DeltaSyncService.instance.stopPeriodicSync();
      SupabaseSyncService.instance.stopRealtimeListeners();
      LanSyncService.instance.stopLanListener();
      await ServerConfigService.instance.setSyncMode(AppSyncMode.offline);
      DbHelper.instance.setMockDatabase(null);
      ProductSearchIndex.instance.invalidate();
    });

    test('1. Live Supabase Blank Sandbox Sync + StockOutbox Idempotency & Self-Heal', () async {
      final savedHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final db = await createFullSchemaInMemoryDb();
      DbHelper.instance.setMockDatabase(db);
      final fakeSupabase = await FakeSupabaseRest.start();
      _part4SupabaseUrl = fakeSupabase.url;

      final prodId = 'P4_PRD_${DateTime.now().microsecondsSinceEpoch}';
      const invNo = '99401';

      try {
        await ServerConfigService.instance.connectServer(
          url: _part4SupabaseUrl,
          anonKey: _part4SupabaseKey,
          branchId: _part4BlankBranch,
          enableMode: false,
          silent: true,
        );
        await ServerConfigService.instance.setTerminalId('POS-03');
        await ServerConfigService.instance.setSyncMode(AppSyncMode.offline);

        // Seed product & invoice locally
        await db.insert('product_master', {
          'id': prodId,
          'name': 'PART4 SANDBOX MED 1.0',
          'generic_name': 'PARACETAMOL',
          'packing': 10,
          'gst_percent': 12.0,
          'is_active': 1,
          'branch_id': _part4BlankBranch,
          'is_synced': 0,
        });
        await db.insert('sales_invoices', {
          'entry_no': invNo,
          'invoice_no': invNo,
          'date': '2026-12-06T12:00:00.000',
          'customer_acc': 'Cash',
          'patient': 'Sandbox Patient',
          'grand_total': 112.0,
          'is_deleted': 0,
          'is_synced': 0,
          'branch_id': _part4BlankBranch,
          'terminal_id': 'POS-03',
        });

        // 1a. Idempotency: identical payload deduplicates, pending edit updates in-place, in_flight creates _REV_
        final e1 = await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: invNo,
          payload: {'header': {'entry_no': invNo, 'grand_total': 100.0}, 'items': []},
        );
        final e2 = await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: invNo,
          payload: {'header': {'entry_no': invNo, 'grand_total': 100.0}, 'items': []},
        );
        expect(e2.id, equals(e1.id));

        final e3 = await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: invNo,
          payload: {'header': {'entry_no': invNo, 'grand_total': 112.0}, 'items': []},
        );
        expect(e3.id, equals(e1.id));
        expect((e3.payload['header'] as Map)['grand_total'], equals(112.0));

        // Transition e1 to in_flight and push an edit -> must spawn _REV_
        await db.update('stock_outbox', {'status': 'in_flight'}, where: 'id = ?', whereArgs: [e1.id]);
        final e4 = await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: invNo,
          payload: {'header': {'entry_no': invNo, 'grand_total': 125.0}, 'items': []},
        );
        expect(e4.idempotencyKey, contains('_REV_'));

        // 1b. Self-heal rejected entries in refreshCounts when sales_invoices.is_synced == 1
        await db.update('stock_outbox', {'status': 'rejected'}, where: 'id = ?', whereArgs: [e4.id]);
        await db.update('sales_invoices', {'is_synced': 1}, where: 'entry_no = ?', whereArgs: [invNo]);
        await StockOutboxService.instance.refreshCounts();
        expect(await StockOutboxService.instance.getStatusForEntry('SALE', invNo), equals('accepted'));

        // 1c. Live REST roundtrip on blank sandbox PART4_BLANK_SANDBOX (never touching MAIN_STORE)
        final headers = {
          'apikey': _part4SupabaseKey,
          'Authorization': 'Bearer $_part4SupabaseKey',
          'Content-Type': 'application/json',
          'Prefer': 'return=representation',
        };
        final postRes = await http
            .post(
              Uri.parse('$_part4SupabaseUrl/rest/v1/product_master'),
              headers: headers,
              body: jsonEncode({
                'id': prodId,
                'product_name': 'PART4_SANDBOX_ONLY',
                'generic_name': 'TEST_SALT',
                'branch_id': _part4BlankBranch,
                'packing': 10,
                'gst_rate': 12.0,
                'is_active': 1,
              }),
            )
            .timeout(const Duration(seconds: 12));
        expect(postRes.statusCode, anyOf(200, 201), reason: 'POST product_master failed: ${postRes.statusCode} ${postRes.body}');

        final getRes = await http
            .get(
              Uri.parse(
                  '$_part4SupabaseUrl/rest/v1/product_master?id=eq.${Uri.encodeComponent(prodId)}&branch_id=eq.$_part4BlankBranch&select=id,product_name,branch_id'),
              headers: headers,
            )
            .timeout(const Duration(seconds: 12));
        expect(getRes.statusCode, equals(200), reason: 'GET product_master failed: ${getRes.statusCode} ${getRes.body}');
        final rows = jsonDecode(getRes.body) as List;
        expect(rows.length, equals(1));
        expect(rows.first['branch_id'], equals(_part4BlankBranch));
        expect(rows.first['product_name'], equals('PART4_SANDBOX_ONLY'));
      } finally {
        await deleteBlankSandboxRows(prodId, invNo);
        ServerConfigService.instance.resetHttpClient();
        DbHelper.instance.setMockDatabase(null);
        try {
          await db.close();
        } catch (_) {}
        await fakeSupabase.close();
        HttpOverrides.global = savedHttpOverrides;
      }
    });

    test('2. Backup/WAL-Safe Restore, Corruption Rejection & DatabaseMaintenance Auto-Heal', () async {
      final origDbDir = await getDatabasesPath();
      final tempRoot = await Directory.systemTemp.createTemp('p4_backup_');
      await databaseFactory.setDatabasesPath(tempRoot.path);
      Database? diskDb;

      try {
        final livePath = p.join(tempRoot.path, 'pharmacy.db');
        diskDb = await databaseFactory.openDatabase(
          livePath,
          options: OpenDatabaseOptions(
            version: 1,
            onCreate: (d, v) async {
              await d.execute('PRAGMA journal_mode = WAL;');
              await d.execute('CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT);');
              await d.execute('''
                CREATE TABLE stock_batches (
                  product_id TEXT, batch_number TEXT, current_stock INTEGER DEFAULT 0,
                  purchase_rate REAL DEFAULT 0.0, mrp REAL DEFAULT 0.0, expiry_date TEXT
                )
              ''');
              await d.execute('''
                CREATE TABLE stock_ledger (
                  product_id TEXT, batch_number TEXT, qty_in INTEGER DEFAULT 0, qty_out INTEGER DEFAULT 0
                )
              ''');
              await d.execute('''
                CREATE TABLE stock_outbox (
                  id TEXT PRIMARY KEY, status TEXT, retry_count INTEGER DEFAULT 0,
                  error_message TEXT, updated_at TEXT
                )
              ''');
            },
          ),
        );
        DbHelper.instance.setMockDatabase(diskDb);

        await diskDb.insert('items', {'id': 1, 'label': 'BEFORE_BACKUP'});

        // 2a. WAL-consistent CloudBackupService snapshot + BackupService backup
        final cloudSnap = await CloudBackupService.instance.createLocalSnapshot(
          destinationDirPath: p.join(tempRoot.path, 'cloud_snaps'),
        );
        expect(cloudSnap, isNotNull);
        expect(await BackupService.verifyDatabaseIntegrity(cloudSnap!), isTrue);

        final backupPath = await BackupService.createDatabaseBackup(
          customPath: p.join(tempRoot.path, 'primary_bak'),
          mirrorToSecondary: false,
        );
        expect(backupPath, isNotNull);
        final backupFile = File(backupPath!);
        expect(await BackupService.verifyDatabaseIntegrity(backupFile), isTrue);

        // 2b. Reject corrupt & truncated files cleanly
        final corruptText = File(p.join(tempRoot.path, 'corrupt.db'))..writeAsStringSync('NOT A SQLITE FILE');
        final zeroFile = File(p.join(tempRoot.path, 'zero.db'))..writeAsBytesSync(const []);
        expect(await BackupService.verifyDatabaseIntegrity(corruptText), isFalse);
        expect(await BackupService.verifyDatabaseIntegrity(zeroFile), isFalse);
        expect(await BackupService.restoreDatabaseBackup(corruptText), isFalse);

        // 2c. Mutate DB post-backup + plant stale WAL/SHM sidecars + restore atomically
        await diskDb.insert('items', {'id': 2, 'label': 'SHOULD_VANISH_AFTER_RESTORE'});
        await diskDb.close();
        DbHelper.instance.setMockDatabase(null);

        final walSidecar = File('$livePath-wal')..writeAsBytesSync(Uint8List.fromList(List.filled(64, 0xAA)));
        final shmSidecar = File('$livePath-shm')..writeAsBytesSync(Uint8List.fromList(List.filled(64, 0xBB)));
        expect(walSidecar.existsSync(), isTrue);
        expect(shmSidecar.existsSync(), isTrue);

        final restoredOk = await BackupService.restoreDatabaseBackup(backupFile);
        expect(restoredOk, isTrue);
        expect(walSidecar.existsSync(), isFalse);
        expect(shmSidecar.existsSync(), isFalse);

        // Reopen restored DB and confirm snapshot integrity & rollback
        diskDb = await databaseFactory.openDatabase(livePath);
        DbHelper.instance.setMockDatabase(diskDb);
        final rows = await diskDb.query('items', orderBy: 'id ASC');
        expect(rows.length, equals(1));
        expect(rows.first['label'], equals('BEFORE_BACKUP'));

        // 2d. PreFlightAudit & performAutoHealing must detect/unclog rejected outbox rows + discrepant stock
        await diskDb.insert('stock_batches', {
          'product_id': 'P1',
          'batch_number': 'B1',
          'current_stock': 50,
          'purchase_rate': 10.0,
          'mrp': 20.0,
          'expiry_date': '2027-12-31',
        });
        await diskDb.insert('stock_ledger', {
          'product_id': 'P1',
          'batch_number': 'B1',
          'qty_in': 35,
          'qty_out': 0,
        });
        await diskDb.insert('stock_outbox', {
          'id': 'OB_REJ_1',
          'status': 'rejected',
          'retry_count': 1,
          'error_message': 'Simulated error',
          'updated_at': DateTime.now().toIso8601String(),
        });
        await diskDb.insert('stock_outbox', {
          'id': 'OB_RET_1',
          'status': 'retryable',
          'retry_count': 1,
          'error_message': null,
          'updated_at': DateTime.now().toIso8601String(),
        });

        final preAudit = await DatabaseMaintenanceService.instance.runPreFlightAudit(targetDb: diskDb);
        expect(preAudit.sqliteIntegrityOk, isTrue);
        expect(preAudit.discrepantBatchesCount, equals(1));
        expect(preAudit.failedOutboxCount, equals(1));
        expect(preAudit.pendingOutboxCount, equals(1));

        final heal = await DatabaseMaintenanceService.instance.performAutoHealing(
          targetDb: diskDb,
          vacuumAndReindex: false,
        );
        expect(heal.batchesReconciled, equals(1));
        expect(heal.uncloggedOutboxEvents, equals(1));

        final postBatch = await diskDb.query('stock_batches');
        expect(postBatch.first['current_stock'], equals(35));
        final postOutbox = await diskDb.query('stock_outbox', where: 'id = ?', whereArgs: ['OB_REJ_1']);
        expect(postOutbox.first['status'], equals('pending'));
      } finally {
        DbHelper.instance.setMockDatabase(null);
        try {
          await diskDb?.close();
        } catch (_) {}
        await databaseFactory.setDatabasesPath(origDbDir);
        try {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('3. Excel/CSV/HTML/XML Import Fuzzing, ProductRanking Export & Branch-Scoped GST/GSTR-1/3B', () async {
      final tempDir = await Directory.systemTemp.createTemp('p4_imp_');
      final db = await createFullSchemaInMemoryDb();
      DbHelper.instance.setMockDatabase(db);

      try {
        // 3a. Quoted CSV + UTF-8 BOM + decimal text preservation ("PROBIOTIC 1.0" vs numeric "1024.0")
        final csvFile = File(p.join(tempDir.path, 'dirty.csv'));
        csvFile.writeAsStringSync(
          '\uFEFF"Product Name","Pack","Qty","Rate"\r\n'
          '"PROBIOTIC 1.0, CAPSULES","10.0","5","125.50"\r\n'
          '"DOLO 650 TAB","15.0","1024.0","30.00"\r\n',
        );
        final parsedRows = await ExcelWorkerService.parseExcelRawRowsInBackground(csvFile.path);
        expect(parsedRows.length, equals(3));
        expect(parsedRows[1][0], equals('PROBIOTIC 1.0, CAPSULES')); // .0 inside non-numeric text preserved!
        expect(parsedRows[1][1], equals('10')); // pure numeric 10.0 normalized to 10
        expect(parsedRows[2][2], equals('1024'));

        final preview = await ExcelWorkerService.analyzeExcelPreviewInBackground(csvFile.path);
        expect(preview['success'], isTrue);
        expect((preview['headers'] as List), containsAll(['Product Name', 'Pack', 'Qty', 'Rate']));

        // 3b. Disguised HTML <table> and SpreadsheetML <Workbook> + malformed empty file
        final htmlFile = File(p.join(tempDir.path, 'fake.xls'));
        htmlFile.writeAsStringSync(
            '<!doctype html><html lang="en"><body><table><tr><th>Product</th><th>Qty</th></tr><tr><td>AZITHRAL 500</td><td>20</td></tr></table></body></html>');
        final htmlRows = await ExcelWorkerService.parseExcelRawRowsInBackground(htmlFile.path);
        expect(htmlRows.length, equals(2));
        expect(htmlRows[1][0], equals('AZITHRAL 500'));

        final xmlFile = File(p.join(tempDir.path, 'sheet.xml'));
        xmlFile.writeAsStringSync(
            '<Workbook><Worksheet><Table><Row><Cell><Data>Item</Data></Cell><Cell><Data>MRP</Data></Cell></Row><Row><Cell><Data>PAN D</Data></Cell><Cell><Data>199.0</Data></Cell></Row></Table></Worksheet></Workbook>');
        final xmlRows = await ExcelWorkerService.parseExcelRawRowsInBackground(xmlFile.path);
        expect(xmlRows.length, equals(2));
        expect(xmlRows[1][1], equals('199'));

        final emptyFile = File(p.join(tempDir.path, 'empty.csv'))..writeAsStringSync('');
        final emptyPrev = await ExcelWorkerService.analyzeExcelPreviewInBackground(emptyFile.path);
        expect(emptyPrev['success'], isFalse);

        // 3c. ProductImportService bulk CSV import
        final catalogCsv = File(p.join(tempDir.path, 'catalog.csv'));
        catalogCsv.writeAsStringSync(
          'id,name,generic,brand,mfg,category,hsn,gst,f8,f9,pack,barcode,reorder,mrp,prate\n'
          'P4_CAT_1,"AMOXICILLIN 500, CAP","AMOXICILLIN","CIPLA","CIPLA","ANTIBIOTIC","3004","12.0","","","10","890123","5","120.0","85.0"\n'
          'P4_CAT_2,"INSULIN 40IU","INSULIN","NOVO","NOVO","DIABETES","3004","5.0","","","1","890124","2","450.0","360.0"\n',
        );
        final impRes = await ProductImportService.instance.import57kCatalog(filePath: catalogCsv.path);
        expect(impRes['success'], isTrue);
        expect(impRes['count'], equals(2));

        // 3d. ExportService with NaN/Infinity + showMonths + customMetricColumns -> roundtrip valid XLSX
        final ranking = ProductRanking(
          id: 'P4_CAT_1',
          name: 'AMOXICILLIN 500',
          pack: 10,
          isActive: true,
          patent: 'CIPLA',
          category: 'ANTIBIOTIC',
          rack: 'A1',
          mrp: double.nan,
          pRate: double.infinity,
          genericName: 'AMOXICILLIN',
          preferredWholesale: 'SUP_1',
          monthlyStats: [
            MonthlyStat(startDate: DateTime(2026, 11, 1), endDate: DateTime(2026, 11, 30))..monthSale = 42.0,
          ],
          weightedScore: 88.5,
          currentStock: 25.0,
        )..customCriteria['D'] = 7.5;

        final xlsxBytes = ExportService.instance.exportProductRankingToExcel(
          [ranking],
          [
            {'title': 'Margin Index'}
          ],
          showMonths: true,
          showRanking: true,
        );
        expect(xlsxBytes, isNotNull);
        expect(xlsxBytes!.sublist(0, 2), equals([0x50, 0x4B])); // PK zip signature
        final decodedExcel = ex.Excel.decodeBytes(xlsxBytes);
        final sheet = decodedExcel['Product Ranking'];
        expect(sheet.rows.first.map((c) => c?.value?.toString()).toList(),
            containsAll(['M1 Month Sale', 'Margin Index', 'Rank Score']));

        // 3e. GstExportService sequential B2B line numbers + RegRev=='N' + nested folder creation
        final testProd = Product(id: 'P1', name: 'TAB ALPHA', hsnCode: '3004', mrp: 112, salePrice: 112);
        final b2bInvoice = SaleInvoice(
          entryNo: 'B2B-101',
          date: DateTime(2026, 12, 6),
          customerAcc: 'CREDIT',
          patient: 'PHARMA CLIENT',
          mobile: '9876543210',
          doctor: 'D1',
          grandTotal: 224.0,
          items: [
            SaleItem(
                product: testProd,
                qty: 1,
                sRate: 112.0,
                gstPercent: 12.0,
                gstAmt: 12.0,
                cgstAmt: 6.0,
                sgstAmt: 6.0,
                total: 112.0),
            SaleItem(
                product: testProd,
                qty: 1,
                sRate: 112.0,
                gstPercent: 12.0,
                gstAmt: 12.0,
                cgstAmt: 6.0,
                sgstAmt: 6.0,
                total: 112.0),
          ],
        );
        final eInv = GstExportService.generateEInvoicePayload(
          b2bInvoice,
          company: CompanyProfile(name: 'TEST PHARMACY', address: 'MG ROAD, KOCHI', gstIn: '32AAAAA0000A1Z5'),
        );
        expect((eInv['TranDtls'] as Map)['RegRev'], equals('N'));
        expect((eInv['ItemList'] as List).length, equals(2));

        // Direct GSTR-1 nested JSON write
        final nestedGstrPath = p.join(tempDir.path, 'nested', 'sub', 'gstr1.json');
        final gstrFile = await GstExportService.exportGstr1JsonFile(
          DateTime(2026, 12, 1),
          DateTime(2026, 12, 31),
          nestedGstrPath,
        );
        expect(gstrFile.existsSync(), isTrue);

        // 3f. GstReportService branch isolation + sales return deduction
        await ServerConfigService.instance.connectServer(
          url: '',
          anonKey: '',
          branchId: 'PART4_B1',
          enableMode: false,
          silent: true,
        );
        await db.insert('sales_invoices', {
          'entry_no': 'B1-INV-1',
          'date': '2026-12-06',
          'grand_total': 1120.0,
          'branch_id': 'PART4_B1',
          'is_deleted': 0,
        });
        await db.insert('sales_items', {
          'invoice_no': 'B1-INV-1',
          'product_id': 'P4_CAT_1',
          'extra': '3004',
          'qty': 10,
          'total': 1120.0,
          'gst_amt': 120.0,
          'cgst_amt': 60.0,
          'sgst_amt': 60.0,
          'igst_amt': 0.0,
        });
        // Branch 2 invoice that must NOT pollute PART4_B1
        await db.insert('sales_invoices', {
          'entry_no': 'B2-INV-1',
          'date': '2026-12-06',
          'grand_total': 5600.0,
          'branch_id': 'PART4_B2',
          'is_deleted': 0,
        });
        await db.insert('sales_items', {
          'invoice_no': 'B2-INV-1',
          'product_id': 'P4_CAT_1',
          'extra': '3004',
          'qty': 50,
          'total': 5600.0,
          'gst_amt': 600.0,
          'cgst_amt': 300.0,
          'sgst_amt': 300.0,
          'igst_amt': 0.0,
        });
        // Sales return on PART4_B1 reducing outward supply by 112 (100 taxable + 12 GST)
        await db.insert('sales_return_invoices', {
          'entry_no': 'B1-SR-1',
          'date': '2026-12-06',
          'grand_total': 112.0,
          'branch_id': 'PART4_B1',
          'is_deleted': 0,
        });
        await db.insert('sales_return_items', {
          'return_no': 'B1-SR-1',
          'product_id': 'P4_CAT_1',
          'qty': 1,
          'gst_percent': 12.0,
          'total': 112.0,
        });

        final hsnB1 = await GstReportService.instance.fetchHsnSummary(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
        expect(hsnB1.length, equals(1));
        expect(hsnB1.first.totalQty, equals(10.0)); // B2 excluded!

        final gstr3bB1 =
            await GstReportService.instance.computeGstr3bSummary(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
        expect(gstr3bB1.outwardTaxable, closeTo(900.0, 0.01)); // 1000 - 100 return, B2 excluded!
        expect(gstr3bB1.outwardCgst, closeTo(54.0, 0.01));
      } finally {
        DbHelper.instance.setMockDatabase(null);
        try {
          await db.close();
        } catch (_) {}
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('4. MultiPage 120-Item PDF, 58mm/80mm ESC/POS, PrintSpooler, UpdateChecker & 10k Search Fuzz', () async {
      // 4a. Multi-page 120-item PDF in background isolate with Unicode/₹/NaN fuzz
      final company =
          CompanyProfile(name: 'SAHAKAR ₹ CARE', address: 'MAIN ROAD — SUITE “A”', gstIn: '32AAAAA0000A1Z5', dlNumber: '');
      final largeItems = List<SaleItem>.generate(
        120,
        (i) => SaleItem(
          product: Product(id: 'ID_$i', name: 'MEDICINE ₹ #$i “ULTRA”', batch: 'B$i'),
          qty: 2,
          sRate: i == 0 ? double.nan : 45.5,
          total: i == 0 ? double.infinity : 91.0,
        ),
      );
      final invoice = SaleInvoice(
        entryNo: 'INV-P4-120',
        date: DateTime(2026, 12, 6),
        customerAcc: 'Cash',
        patient: 'Long Stress Patient Name',
        doctor: 'D1',
        grandTotal: 10829.0,
        items: largeItems,
      );
      final pdfBytes = await PdfWorkerService.generateInvoicePdfInBackground(invoice: invoice, company: company);
      expect(pdfBytes.length, greaterThan(1500));
      expect(utf8.decode(pdfBytes.sublist(0, 5)), equals('%PDF-'));

      // 4b. ESC/POS 80mm (48 char) and 58mm (32 char) thermal streams
      final receiptItems = [
        {'name': 'PARACETAMOL ₹ 650MG', 'batch': 'B99887766', 'qty': 10, 'rate': 1234.56, 'amount': 12345.60},
        {'name': 'OFLOX 200', 'batch': 'B1', 'qty': 1, 'rate': double.nan, 'amount': double.infinity},
      ];
      for (final w in [48, 32]) {
        final escBytes = EscPosPrinterService.instance.generateReceiptBytes(
          company: company,
          invoiceNo: 'T1-900',
          dateStr: '06-12-2026',
          patientName: 'Test Patient',
          doctorName: 'Dr. Rao',
          items: receiptItems,
          totalAmount: 12345.60,
          totalDiscount: 50.0,
          gstTotal: 1322.74,
          paymentMode: 'UPI',
          widthChars: w,
        );
        expect(escBytes.sublist(0, 2), equals(EscPosPrinterService.cmdInit));
        final textOut = ascii.decode(escBytes.where((b) => b >= 0x0A && b <= 0x7E).toList());
        expect(textOut, contains('Rs.'));
        expect(textOut, isNot(contains('DL: \n')));
      }

      // 4c. PrintSpooler retry & recovery
      PrintSpoolerService.instance.clearFailedJobs();
      int attempts = 0;
      PrintSpoolerService.enqueuePrintTask(
        () async {
          attempts++;
          if (attempts < 2) throw Exception('Simulated paper jam');
        },
        title: 'Part4 Spool Test',
        maxAttempts: 3,
      );
      await Future.delayed(const Duration(milliseconds: 900));
      expect(attempts, equals(2));
      expect(PrintSpoolerService.instance.hasFailedJobs, isFalse);

      // 4d. UpdateCheckerService semver edge cases
      expect(UpdateCheckerService.isVersionNewer('v4.6.2', '4.6.1'), isTrue);
      expect(UpdateCheckerService.isVersionNewer('4.6.1', '4.6.1'), isFalse);
      expect(UpdateCheckerService.isVersionNewer('4.6.10', '4.6.2'), isTrue);
      expect(UpdateCheckerService.compareSemver('4.6.1+build9', 'v4.6.1'), equals(0));

      // 4e. ProductSearchIndex 10,000-product build + 200 fuzz queries benchmark
      final products = List<Product>.generate(
        10000,
        (i) => Product(
          id: 'P_$i',
          name: i == 7777 ? 'CILACAR 10 TAB' : 'PHARMA ITEM $i MG',
          genericName: i == 7777 ? 'CILNIDIPINE' : 'SALT_${i % 200}',
          alias: i == 7777 ? 'CIL10' : '',
        ),
      );
      final sw = Stopwatch()..start();
      ProductSearchIndex.instance.buildIndex(products);
      final fuzzQueries = [
        '',
        '   ',
        'cil',
        'cilacar 10',
        'cil10',
        '[().*+?^\\\$',
        "' OR 1=1 --",
        'NON_EXISTENT_XYZ_999',
        'pharma item 99',
        '%',
      ];
      for (int i = 0; i < 200; i++) {
        final q = fuzzQueries[i % fuzzQueries.length];
        final res = ProductSearchIndex.instance.search(q, limit: 25);
        expect(res.length, lessThanOrEqualTo(25));
      }
      sw.stop();
      expect(ProductSearchIndex.instance.search('cilacar 10').any((p) => p.id == 'P_7777'), isTrue);
      expect(sw.elapsedMilliseconds, lessThan(4000));
    });
  });
}
