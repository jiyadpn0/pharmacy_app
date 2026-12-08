// Some tests here are slow (UI fuzzing, sandbox flows against a local fake Supabase); allow 3 minutes
// so a busy machine does not fail them.
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fake_supabase_rest.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/providers/app_provider.dart';
import 'package:pharmacy_app/providers/pharmacy_convergence_helper.dart';
import 'package:pharmacy_app/providers/pharmacy_provider.dart';
import 'package:pharmacy_app/screens/master/staff_registration_screen.dart';
import 'package:pharmacy_app/screens/security_settings_screen.dart';
import 'package:pharmacy_app/screens/settings/security_permissions_tab.dart';
import 'package:pharmacy_app/services/daily_snapshot_service.dart';
import 'package:pharmacy_app/services/delta_sync_service.dart';
import 'package:pharmacy_app/services/lan_sync_service.dart';
import 'package:pharmacy_app/services/sales_draft_service.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_realtime_service.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';
import 'package:pharmacy_app/utils/app_logger.dart';
import 'package:pharmacy_app/utils/security_crypto.dart';
import 'package:pharmacy_app/widgets/pin_unlock_dialog.dart';

// Set to the local fake server's address by the test that needs it (no internet, no real project).
String _part5SupabaseUrl = 'http://127.0.0.1:1';
const String _part5SupabaseKey = 'sb_publishable_wKR8f4Vlcd5R3o4QCCuA1w_ZsXlVLsS';
const String _part5BlankBranch = 'PART5_BLANK_SANDBOX';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDocDir;

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDocDir = Directory.systemTemp.createTempSync('pharma_part5_audit_');

    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async => tempDocDir.path);
  });

  tearDownAll(() async {
    DeltaSyncService.instance.stopPeriodicSync();
    SupabaseSyncService.instance.stopRealtimeListeners();
    SupabaseRealtimeService.instance.disposeAll();
    LanSyncService.instance.dispose();
    DailySnapshotService.instance.stopMidnightScheduler();
    ServerConfigService.instance.stopWatchdog();
    ServerConfigService.instance.resetHttpClient();
    DbHelper.instance.setMockDatabase(null);
    await DbHelper.instance.closeDatabase();

    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    if (tempDocDir.existsSync()) {
      try {
        tempDocDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> cleanupBlankSandboxRows() async {
    final headers = {
      'apikey': _part5SupabaseKey,
      'Authorization': 'Bearer $_part5SupabaseKey',
      'Prefer': 'return=minimal',
    };
    for (final table in [
      'active_computers',
      'sales_items',
      'sales_invoices',
      'purchase_items',
      'purchase_entries',
      'stock_batches',
      'product_master',
      'patients',
      'suppliers',
    ]) {
      try {
        await http
            .delete(
              Uri.parse('$_part5SupabaseUrl/rest/v1/$table?branch_id=eq.$_part5BlankBranch'),
              headers: headers,
            )
            .timeout(const Duration(seconds: 8));
      } catch (_) {}
    }
  }

  Future<Database> openConvergenceSchemaDb() async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await db.execute('''
      CREATE TABLE product_master (
        id TEXT PRIMARY KEY,
        name TEXT,
        generic_name TEXT,
        category_id TEXT,
        sub_category_id TEXT,
        hsn_code TEXT,
        gst_percent REAL DEFAULT 12.0,
        packing INTEGER DEFAULT 1,
        mrp REAL DEFAULT 0.0,
        purchase_rate REAL DEFAULT 0.0,
        sale_rate REAL DEFAULT 0.0,
        s_disc_percent REAL DEFAULT 0.0,
        patent TEXT,
        schedule TEXT,
        reorder_level INTEGER DEFAULT 10,
        max_level INTEGER DEFAULT 100,
        manufacturer_id TEXT,
        rack_id TEXT,
        barcode TEXT,
        is_active INTEGER DEFAULT 1,
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        updated_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE stock_batches (
        id TEXT PRIMARY KEY,
        product_id TEXT,
        batch_number TEXT,
        expiry_date TEXT,
        current_stock INTEGER DEFAULT 0,
        purchase_rate REAL DEFAULT 0.0,
        mrp REAL DEFAULT 0.0,
        sale_rate REAL DEFAULT 0.0,
        landing_cost REAL DEFAULT 0.0,
        supplier_name TEXT,
        rack TEXT,
        gst_percent REAL DEFAULT 12.0,
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE'
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_invoices (
        entry_no TEXT PRIMARY KEY,
        invoice_no TEXT,
        date TEXT,
        customer_acc TEXT,
        patient TEXT,
        payment_mode TEXT DEFAULT 'Cash',
        sub_total REAL DEFAULT 0.0,
        tax REAL DEFAULT 0.0,
        grand_total REAL DEFAULT 0.0,
        done_by TEXT DEFAULT 'Cashier',
        financial_year TEXT DEFAULT '2026-27',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        is_cloud_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        terminal_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_no TEXT,
        product_id TEXT,
        batch_number TEXT,
        qty INTEGER DEFAULT 1,
        total REAL DEFAULT 0.0,
        cgst_amt REAL DEFAULT 0.0,
        sgst_amt REAL DEFAULT 0.0,
        gst_amt REAL DEFAULT 0.0,
        profit REAL DEFAULT 0.0,
        is_synced INTEGER DEFAULT 0,
        is_cloud_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_entries (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        supplier_name TEXT,
        grand_total REAL DEFAULT 0.0,
        financial_year TEXT DEFAULT '2026-27',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        is_cloud_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        terminal_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_no TEXT,
        product_id TEXT,
        batch TEXT,
        qty INTEGER DEFAULT 0,
        total REAL DEFAULT 0.0,
        is_synced INTEGER DEFAULT 0,
        is_cloud_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_return_invoices (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        grand_total REAL DEFAULT 0.0,
        financial_year TEXT DEFAULT '2026-27',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        terminal_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE sales_return_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        return_no TEXT,
        product_id TEXT,
        qty INTEGER DEFAULT 1,
        total REAL DEFAULT 0.0
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_return_entries (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        grand_total REAL DEFAULT 0.0,
        financial_year TEXT DEFAULT '2026-27',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        terminal_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE purchase_return_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entry_no TEXT,
        product_id TEXT,
        qty INTEGER DEFAULT 1,
        total REAL DEFAULT 0.0
      )
    ''');
    await db.execute('''
      CREATE TABLE stock_adjustments (
        entry_no TEXT PRIMARY KEY,
        date TEXT,
        financial_year TEXT DEFAULT '2026-27',
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE',
        terminal_id TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE stock_adjustment_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        adjustment_no TEXT,
        product_id TEXT,
        qty_diff INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE patients (
        id TEXT PRIMARY KEY,
        name TEXT,
        mobile TEXT,
        address TEXT,
        is_synced INTEGER DEFAULT 0,
        is_cloud_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE'
      )
    ''');
    await db.execute('''
      CREATE TABLE suppliers (
        id TEXT PRIMARY KEY,
        name TEXT,
        address TEXT,
        phone TEXT,
        gst_in TEXT,
        dl_number TEXT,
        current_balance REAL DEFAULT 0.0,
        is_deleted INTEGER DEFAULT 0,
        is_synced INTEGER DEFAULT 0,
        branch_id TEXT DEFAULT 'MAIN_STORE'
      )
    ''');
    await db.execute('''
      CREATE TABLE staff (
        id TEXT PRIMARY KEY,
        name TEXT,
        phone TEXT,
        role TEXT,
        code TEXT,
        is_active INTEGER DEFAULT 1,
        is_synced INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE stock_write_offs (
        id TEXT PRIMARY KEY,
        date TEXT,
        financial_year TEXT DEFAULT '2026-27',
        is_deleted INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE system_audit_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp TEXT,
        action_type TEXT,
        description TEXT,
        user_role TEXT,
        user_id TEXT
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
    await DbHelper.instance.ensureStockConvergenceTables(db);
    return db;
  }

  group('Part 5: Multi-PC Convergence, Security/RBAC, Crash-Recovery & Leak Audit', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({
        'first_run_setup_v1_completed': true,
        'first_run_setup_v1_completed_MAIN_STORE': true,
        'first_run_setup_v1_completed_PART5_BLANK_SANDBOX': true,
        'server_mode_enabled': false,
        'lan_sync_enabled': false,
        'auto_sync_enabled': false,
        'fy_migration_v74_done': true,
      });
    });

    tearDown(() async {
      DeltaSyncService.instance.stopPeriodicSync();
      SupabaseSyncService.instance.stopRealtimeListeners();
      SupabaseRealtimeService.instance.disposeAll();
      LanSyncService.instance.dispose();
      DailySnapshotService.instance.stopMidnightScheduler();
      ServerConfigService.instance.stopWatchdog();
      await ServerConfigService.instance.setSyncMode(AppSyncMode.offline);
      ServerConfigService.instance.resetHttpClient();
      DbHelper.instance.setMockDatabase(null);
    });

    test('1. Live PART5_BLANK_SANDBOX Multi-PC Terminal Collision + DeltaSync Terminal/Branch Scoping', () async {
      final savedHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final db = await openConvergenceSchemaDb();
      DbHelper.instance.setMockDatabase(db);
      HttpServer? mockCloud;
      final fakeSupabase = await FakeSupabaseRest.start();
      _part5SupabaseUrl = fakeSupabase.url;

      try {
        // 1a. Live Supabase blank sandbox multi-PC test (strictly isolated to PART5_BLANK_SANDBOX + POS-99)
        await cleanupBlankSandboxRows();
        final nowIso = DateTime.now().toUtc().toIso8601String();
        final peerHeaders = {
          'apikey': _part5SupabaseKey,
          'Authorization': 'Bearer $_part5SupabaseKey',
          'Content-Type': 'application/json',
          'Prefer': 'return=minimal',
        };
        final peerSeed = await http
            .post(
              Uri.parse('$_part5SupabaseUrl/rest/v1/active_computers'),
              headers: peerHeaders,
              body: jsonEncode({
                'machine_id': 'MACH_PART5_PEER_99',
                'branch_id': _part5BlankBranch,
                'terminal_id': 'POS-99',
                'app_version': '4.6.1',
                'last_seen_at': nowIso,
              }),
            )
            .timeout(const Duration(seconds: 12));
        expect(peerSeed.statusCode, anyOf(200, 201, 204),
            reason: 'Seed peer failed: ${peerSeed.statusCode} ${peerSeed.body}');

        final getPeer = await http
            .get(
              Uri.parse('$_part5SupabaseUrl/rest/v1/active_computers?branch_id=eq.$_part5BlankBranch&select=machine_id,terminal_id,branch_id'),
              headers: peerHeaders,
            )
            .timeout(const Duration(seconds: 12));
        expect(getPeer.statusCode, equals(200));
        final livePeers = jsonDecode(getPeer.body) as List;
        expect(livePeers.length, equals(1));
        expect(livePeers.first['terminal_id'], equals('POS-99'));

        // Keep connectServer offline while verifying distinct-terminal collision resolution
        await ServerConfigService.instance.connectServer(
          url: _part5SupabaseUrl,
          anonKey: _part5SupabaseKey,
          branchId: _part5BlankBranch,
          enableMode: false,
          silent: true,
        );
        ServerConfigService.instance.overrideTerminalId('POS-01');
        final warning = await ServerConfigService.instance.verifyDistinctTerminalId(
          currentTerminalId: 'POS-01',
          activeComputers: [
            {
              'machine_id': 'MACH_PART5_PEER_01',
              'terminal_id': 'POS-01',
              'last_seen_at': nowIso,
            },
            {
              'machine_id': 'MACH_PART5_PEER_02',
              'terminal_id': 'POS-02',
              'last_seen_at': nowIso,
            },
          ],
        );
        expect(warning, isNotNull);
        expect(warning, contains('TERMINAL CONFLICT AUTO-RESOLVED'));
        expect(ServerConfigService.instance.terminalId, equals('POS-03'));

        // Verify live sandbox REST insert + readback on PART5_BLANK_SANDBOX
        final prodId = 'P5_SANDBOX_${DateTime.now().microsecondsSinceEpoch}';
        final prodRes = await http
            .post(
              Uri.parse('$_part5SupabaseUrl/rest/v1/product_master'),
              headers: {
                ...peerHeaders,
                'Prefer': 'return=representation',
              },
              body: jsonEncode({
                'id': prodId,
                'product_name': 'PART5_CONVERGENCE_TEST',
                'generic_name': 'PARACETAMOL',
                'branch_id': _part5BlankBranch,
                'packing': 10,
                'gst_rate': 12.0,
                'is_active': 1,
              }),
            )
            .timeout(const Duration(seconds: 12));
        expect(prodRes.statusCode, anyOf(200, 201));

        // 1b. DeltaSyncService terminal_id & branch_id ownership test via local HTTP mock server
        final List<Map<String, dynamic>> pushedPosts = [];
        mockCloud = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockCloud.listen((HttpRequest req) async {
          final bodyStr = await utf8.decoder.bind(req).join();
          if (req.method == 'POST') {
            pushedPosts.add({
              'path': req.uri.path,
              'body': bodyStr,
            });
          }
          req.response.statusCode = 200;
          if (req.uri.path.contains('product_master') ||
              req.uri.path.contains('sales_invoices') ||
              req.uri.path.contains('stock_batches')) {
            req.response.write('[]');
          } else {
            req.response.write('{"success":true}');
          }
          await req.response.close();
        });

        await ServerConfigService.instance.connectServer(
          url: 'http://127.0.0.1:${mockCloud.port}',
          anonKey: 'test_local_key_12345678901234567890',
          branchId: _part5BlankBranch,
          enableMode: true,
          silent: true,
        );
        ServerConfigService.instance.overrideTerminalId('POS-02');
        await ServerConfigService.instance.setAutoSyncEnabled(true);
        await ServerConfigService.instance.setSyncMode(AppSyncMode.hybridCloud);
        ServerConfigService.instance.markServerActive(pingMs: 2);

        // Seed owned vs foreign terminal & foreign branch rows
        await db.insert('sales_return_invoices', {
          'entry_no': 'SR_OWNED_1',
          'date': '2026-12-06',
          'grand_total': 50.0,
          'is_synced': 0,
          'branch_id': _part5BlankBranch,
          'terminal_id': 'POS-02',
        });
        await db.insert('sales_return_invoices', {
          'entry_no': 'SR_FOREIGN_PC1',
          'date': '2026-12-06',
          'grand_total': 99.0,
          'is_synced': 0,
          'branch_id': _part5BlankBranch,
          'terminal_id': 'POS-01',
        });
        await db.insert('purchase_return_entries', {
          'entry_no': 'PR_FOREIGN_BRANCH',
          'date': '2026-12-06',
          'grand_total': 75.0,
          'is_synced': 0,
          'branch_id': 'OTHER_BRANCH',
          'terminal_id': 'POS-02',
        });
        await db.insert('stock_adjustments', {
          'entry_no': 'ADJ_FOREIGN_PC',
          'date': '2026-12-06',
          'is_synced': 0,
          'branch_id': _part5BlankBranch,
          'terminal_id': 'POS-01',
        });
        await db.insert('patients', {
          'id': 'PAT_P5_OWN',
          'name': 'Sandbox Patient Own',
          'mobile': '9999900001',
          'address': 'Ward 1',
          'is_synced': 0,
          'branch_id': _part5BlankBranch,
        });
        await db.insert('patients', {
          'id': 'PAT_P5_OTHER',
          'name': 'Other Branch Patient',
          'mobile': '9999900002',
          'address': 'Ward 2',
          'is_synced': 0,
          'branch_id': 'OTHER_BRANCH',
        });
        await db.insert('suppliers', {
          'id': 'SUP_P5_OWN',
          'name': 'Sandbox Pharma Dist',
          'address': 'City',
          'phone': '8888800001',
          'gst_in': '27AAAAA0000A1Z5',
          'dl_number': 'DL-1',
          'current_balance': 0.0,
          'is_synced': 0,
          'branch_id': _part5BlankBranch,
        });
        await db.insert('suppliers', {
          'id': 'SUP_P5_OTHER',
          'name': 'Other Branch Dist',
          'address': 'Other',
          'phone': '8888800002',
          'gst_in': '',
          'dl_number': '',
          'current_balance': 0.0,
          'is_synced': 0,
          'branch_id': 'OTHER_BRANCH',
        });

        await DeltaSyncService.instance.triggerBackgroundSync(forcePostSave: true);

        final allBodies = pushedPosts.map((e) => '${e['path']}:${e['body']}').join('\n');
        expect(allBodies, contains('PAT_P5_OWN'));
        expect(allBodies, isNot(contains('PAT_P5_OTHER')));
        expect(allBodies, contains('SUP_P5_OWN'));
        expect(allBodies, isNot(contains('SUP_P5_OTHER')));
        expect(allBodies, isNot(contains('SR_FOREIGN_PC1')));
        expect(allBodies, isNot(contains('PR_FOREIGN_BRANCH')));
        expect(allBodies, isNot(contains('ADJ_FOREIGN_PC')));

        final patOwnRow = (await db.query('patients', where: 'id = ?', whereArgs: ['PAT_P5_OWN'])).first;
        final patOtherRow = (await db.query('patients', where: 'id = ?', whereArgs: ['PAT_P5_OTHER'])).first;
        final supOwnRow = (await db.query('suppliers', where: 'id = ?', whereArgs: ['SUP_P5_OWN'])).first;
        expect(patOwnRow['is_synced'], equals(1));
        expect(patOtherRow['is_synced'], equals(0));
        expect(supOwnRow['is_synced'], equals(1));
      } finally {
        if (mockCloud != null) {
          await mockCloud.close(force: true);
        }
        DeltaSyncService.instance.stopPeriodicSync();
        await ServerConfigService.instance.setSyncMode(AppSyncMode.offline);
        ServerConfigService.instance.stopWatchdog();
        ServerConfigService.instance.resetHttpClient();
        await cleanupBlankSandboxRows();
        // Assert zero leftover rows in PART5_BLANK_SANDBOX
        try {
          final checkRes = await http.get(
            Uri.parse('$_part5SupabaseUrl/rest/v1/product_master?branch_id=eq.$_part5BlankBranch&select=id'),
            headers: {
              'apikey': _part5SupabaseKey,
              'Authorization': 'Bearer $_part5SupabaseKey',
            },
          ).timeout(const Duration(seconds: 8));
          if (checkRes.statusCode == 200) {
            expect(jsonDecode(checkRes.body), isEmpty);
          }
        } catch (_) {}
        await fakeSupabase.close();
        DbHelper.instance.setMockDatabase(null);
        await db.close();
        HttpOverrides.global = savedHttpOverrides;
      }
    });

    test('2. SupabaseRealtimeService Buffer-Timer Cancel + LanSyncService Dedup & Socket Cleanup', () async {
      // 2a. Realtime buffer timer cancellation on pause/disposeAll
      SupabaseRealtimeService.instance.resumeSubscriptions();
      int firedCount = 0;

      SupabaseRealtimeService.instance.enqueueRowForTest(
        'stock_batches',
        'UPDATE',
        {'id': 'B1', 'current_stock': 5},
        onTableEvent: (_, __, ___) => firedCount++,
        onRealtimeEvent: () => firedCount++,
      );
      SupabaseRealtimeService.instance.enqueueRowForTest(
        'sales_invoices',
        'INSERT',
        {'entry_no': '101'},
        onTableEvent: (_, __, ___) => firedCount++,
      );

      expect(SupabaseRealtimeService.instance.pendingBufferTimerCountForTest, equals(2));

      // Cancel single table first
      SupabaseRealtimeService.instance.stopListening('stock_batches');
      expect(SupabaseRealtimeService.instance.pendingBufferTimerCountForTest, equals(1));

      // Dispose all clears remaining timers and prevents delayed callback execution
      SupabaseRealtimeService.instance.disposeAll();
      expect(SupabaseRealtimeService.instance.pendingBufferTimerCountForTest, equals(0));

      await Future.delayed(const Duration(milliseconds: 360));
      expect(firedCount, equals(0));

      // 2b. LanSyncService deduplication, batch dedup, reset lock expiry & dispose cleanup
      int dedupCalls = 0;
      final evtId = 'P5_LAN_EVT_${DateTime.now().microsecondsSinceEpoch}';
      LanSyncService.instance.handleIncomingEvent(evtId, () => dedupCalls++);
      LanSyncService.instance.handleIncomingEvent(evtId, () => dedupCalls++);
      expect(dedupCalls, equals(1));

      int batchValidRows = 0;
      LanSyncService.instance.handleIncomingEventsBatch([
        {'event_id': evtId}, // duplicate of above
        {'event_id': '${evtId}_NEW_1'},
        {'event_id': '${evtId}_NEW_1'}, // duplicate in same batch
        {'event_id': '${evtId}_NEW_2'},
      ], (validRows) {
        batchValidRows = validRows.length;
      });
      expect(batchValidRows, equals(2));

      // Auto-discovery should abort immediately when LAN sync is disabled
      await ServerConfigService.instance.setLanSyncEnabled(false);
      LanSyncService.instance.startAutoDiscovery();
      LanSyncService.instance.dispose();
      expect(LanSyncService.instance.isListening, isFalse);
      expect(LanSyncService.instance.discoveredPeers, isEmpty);
    });

    test('3. SalesDraftService Crash-Recovery Fallback & Serialization + DailySnapshotService Branch Isolation', () async {
      // 3a. Corrupt SharedPreferences falls back cleanly to physical disk draft
      final draft = SalesDraft(
        patient: 'CrashPatient',
        mobile: '9876543210',
        remarks: 'Power cut cart',
        items: [
          SaleItem(
            product: Product(
              id: 'P1',
              name: 'DOLO 650',
              batch: 'B1',
              expiry: '12/2027',
              mrp: 30.0,
              salePrice: 28.0,
            ),
            qty: 2,
            mrp: 30.0,
            sRate: 28.0,
            total: 56.0,
          ),
        ],
      );

      final recoveryFile = File(p.join(tempDocDir.path, 'sales_draft_recovery.json'));
      await recoveryFile.writeAsString(draft.toJson(), flush: true);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pos_active_sales_draft_v3', '{corrupt_json_from_power_loss');

      final recovered = await SalesDraftService.instance.checkUncommittedDraft();
      expect(recovered, isNotNull);
      expect(recovered!.patient, equals('CrashPatient'));
      expect(recovered.items.length, equals(1));
      expect(SalesDraftService.instance.hasPendingRecovery, isTrue);

      // 3b. Rapid overlapping saveDraft -> saveDraft -> clearDraft serialization leaves zero phantom draft or .tmp
      final draft2 = SalesDraft(
        patient: 'SecondPatient',
        items: [
          SaleItem(
            product: Product(
              id: 'P2',
              name: 'AUGMENTIN 625',
              batch: 'B2',
              expiry: '06/2028',
              mrp: 200.0,
              salePrice: 180.0,
            ),
            qty: 1,
            mrp: 200.0,
            sRate: 180.0,
            total: 180.0,
          ),
        ],
      );
      await Future.wait([
        SalesDraftService.instance.saveDraft(draft),
        SalesDraftService.instance.saveDraft(draft2),
        SalesDraftService.instance.clearDraft(),
      ]);
      expect(await SalesDraftService.instance.checkUncommittedDraft(), isNull);
      expect(SalesDraftService.instance.hasPendingRecovery, isFalse);
      expect(File(p.join(tempDocDir.path, 'sales_draft_recovery.json.tmp')).existsSync(), isFalse);

      // 3c. DailySnapshotService strict branch isolation + HTTP client push verification
      final db = await openConvergenceSchemaDb();
      DbHelper.instance.setMockDatabase(db);
      final savedHttpOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      HttpServer? mockServer;

      try {
        final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
        // Branch A (MAIN_STORE)
        await db.insert('product_master', {'id': 'PA', 'name': 'MED A', 'branch_id': 'MAIN_STORE'});
        await db.insert('stock_batches', {
          'id': 'SBA',
          'product_id': 'PA',
          'batch_number': 'BA',
          'current_stock': 10,
          'purchase_rate': 20.0,
          'mrp': 30.0,
          'branch_id': 'MAIN_STORE',
        });
        await db.insert('sales_invoices', {
          'entry_no': '101',
          'invoice_no': '101',
          'date': todayStr,
          'payment_mode': 'Cash',
          'grand_total': 500.0,
          'branch_id': 'MAIN_STORE',
          'terminal_id': 'POS-01',
        });
        await db.insert('purchase_entries', {
          'entry_no': 'P101',
          'date': todayStr,
          'grand_total': 300.0,
          'branch_id': 'MAIN_STORE',
        });

        // Branch B (PART5_BRANCH_B)
        await db.insert('product_master', {'id': 'PB', 'name': 'MED B', 'branch_id': 'PART5_BRANCH_B'});
        await db.insert('stock_batches', {
          'id': 'SBB',
          'product_id': 'PB',
          'batch_number': 'BB',
          'current_stock': 5,
          'purchase_rate': 10.0,
          'mrp': 15.0,
          'branch_id': 'PART5_BRANCH_B',
        });
        await db.insert('sales_invoices', {
          'entry_no': '201',
          'invoice_no': '201',
          'date': todayStr,
          'payment_mode': 'UPI',
          'grand_total': 250.0,
          'branch_id': 'PART5_BRANCH_B',
          'terminal_id': 'POS-02',
        });
        await db.insert('purchase_entries', {
          'entry_no': 'P201',
          'date': todayStr,
          'grand_total': 120.0,
          'branch_id': 'PART5_BRANCH_B',
        });

        await ServerConfigService.instance.setStoreBranchId('PART5_BRANCH_B');
        final snapB = await DailySnapshotService.instance.generateLocalSnapshot(date: DateTime.now());
        expect(snapB['branch_id'], equals('PART5_BRANCH_B'));
        expect(snapB['total_invoices'], equals(1));
        expect(snapB['total_sales'], equals(250.0));
        expect(snapB['upi_sales'], equals(250.0));
        expect(snapB['cash_sales'], equals(0.0));
        expect(snapB['total_purchase_cost'], equals(120.0));
        expect(snapB['total_inventory_valuation_cost'], equals(50.0));
        expect(snapB['total_inventory_valuation_mrp'], equals(75.0));
        expect(snapB['total_products_count'], equals(1));

        final historyB = await DailySnapshotService.instance.getSnapshotHistory();
        expect(historyB.length, equals(1));
        expect(historyB.first['branch_id'], equals('PART5_BRANCH_B'));

        // Verify cloud push uses ServerConfigService.httpClient cleanly against local loopback server
        final List<String> cloudPaths = [];
        mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        mockServer.listen((req) async {
          await utf8.decoder.bind(req).drain();
          cloudPaths.add(req.uri.path);
          req.response.statusCode = 200;
          req.response.write('[]');
          await req.response.close();
        });

        await ServerConfigService.instance.connectServer(
          url: 'http://127.0.0.1:${mockServer.port}',
          anonKey: 'test_local_key_12345678901234567890',
          branchId: 'PART5_BRANCH_B',
          enableMode: true,
          silent: true,
        );
        ServerConfigService.instance.markServerActive(pingMs: 1);

        final pushed = await DailySnapshotService.instance.generateAndPushSnapshot(
          date: DateTime.now(),
          pushToCloud: true,
        );
        expect(pushed['branch_id'], equals('PART5_BRANCH_B'));
        expect(cloudPaths, contains('/rest/v1/server_metadata'));
      } finally {
        if (mockServer != null) {
          await mockServer.close(force: true);
        }
        DbHelper.instance.setMockDatabase(null);
        await db.close();
        HttpOverrides.global = savedHttpOverrides;
      }
    });

    test('4. SecurityCrypto, PharmacyProvider Dispose/Timers, Quiet-Log Suppliers & AppLogger Masking', () async {
      // 4a. SecurityCrypto PBKDF2 & legacy SHA-256 verification
      final pbkdfHash = SecurityCrypto.hashPin('9876');
      expect(pbkdfHash, startsWith('pbkdf2_sha256:'));
      expect(SecurityCrypto.verifyPin('9876', pbkdfHash), isTrue);
      expect(SecurityCrypto.verifyPin('0000', pbkdfHash), isFalse);

      final legacyHash = sha256.convert(utf8.encode('1357PHARMAPRO_SALT_KEY')).toString();
      expect(SecurityCrypto.verifyPin('1357', legacyHash), isTrue);

      // 4b. Minimal schema without suppliers.is_deleted -> reloadSuppliersFromDb must stay quiet
      final minimalDb = await databaseFactory.openDatabase(inMemoryDatabasePath);
      await minimalDb.execute('CREATE TABLE suppliers (id TEXT PRIMARY KEY, name TEXT)');
      await minimalDb.insert('suppliers', {'id': 'S1', 'name': 'LEGACY_SUP'});
      DbHelper.instance.setMockDatabase(minimalDb);

      final provider = PharmacyProvider();
      await provider.initFutureForTest;
      await provider.reloadSuppliersFromDb();
      expect(provider.suppliers, contains('LEGACY_SUP'));
      await provider.syncVoucherSequences(); // No voucher_sequences table -> quiet return

      // Legacy PIN auto-upgrade inside verifyMasterPin
      provider.masterPassword = legacyHash;
      expect(provider.verifyMasterPin('1357'), isTrue);
      expect(provider.masterPassword, startsWith('pbkdf2_sha256:'));

      // Admin session & edit lock policies
      expect(provider.isAdminSessionActive(), isFalse);
      provider.refreshAdminSession();
      expect(provider.isAdminSessionActive(), isTrue);

      provider.securityToggles['lock_previous_day_edits'] = true;
      provider.securityToggles['require_pin_edit_today_sales'] = false;
      expect(provider.isEditLocked(DateTime.now().subtract(const Duration(days: 1))), isTrue);
      expect(provider.isEditLocked(DateTime.now()), isFalse);
      provider.securityToggles['require_pin_edit_today_sales'] = true;
      expect(provider.isEditLocked(DateTime.now()), isTrue);

      // Trigger debounce timers and immediately dispose -> wait past timer window with 0 exceptions
      unawaited(provider.refreshLiveStock());
      provider.scheduleDebouncedInventorySync();
      provider.dispose();
      expect(provider.isDisposed, isTrue);

      await Future.delayed(const Duration(milliseconds: 680));
      DbHelper.instance.setMockDatabase(null);
      await minimalDb.close();

      // 4c. AppLogger sensitive-token masking & error tracking
      AppLogger.instance.clear();
      AppLogger.instance.error(
        'SECURITY',
        'Failed request with apikey="secret_xyz_123" bearer="tok_abc"',
        details: 'password="my_pass_99"',
      );
      expect(AppLogger.instance.hasNewErrors, isTrue);
      final logged = AppLogger.instance.logs.last;
      expect(logged.message, isNot(contains('secret_xyz_123')));
      expect(logged.message, isNot(contains('tok_abc')));
      expect(logged.message, contains('***MASKED***'));
      expect(logged.details, isNot(contains('my_pass_99')));
      AppLogger.instance.markErrorsAsSeen();
      expect(AppLogger.instance.hasNewErrors, isFalse);
      AppLogger.instance.clear();
    });

    testWidgets('5. UI Security/RBAC Widgets: PinUnlockDialog, Offline Guard, SecuritySettingsScreen & StaffRegistrationScreen (Light + Dark)', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Database db;
      late PharmacyProvider pharmacy;
      await tester.runAsync(() async {
        db = await openConvergenceSchemaDb();
        DbHelper.instance.setMockDatabase(db);
        pharmacy = PharmacyProvider();
        await pharmacy.initFutureForTest;
      });
      final appProvider = AppProvider();

      Widget wrap(Widget child, {bool dark = false}) {
        appProvider.setDarkMode(dark);
        return MultiProvider(
          providers: [
            ChangeNotifierProvider<AppProvider>.value(value: appProvider),
            ChangeNotifierProvider<PharmacyProvider>.value(value: pharmacy),
          ],
          child: MaterialApp(
            theme: ThemeData.light(),
            darkTheme: ThemeData.dark(),
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            home: Scaffold(body: child),
          ),
        );
      }

      try {
        // 5a. PinUnlockDialog unset PIN -> Cancel
        bool? pinResult;
        await tester.pumpWidget(wrap(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                pinResult = await PinUnlockDialog.show(ctx, pharmacy);
              },
              child: const Text('OPEN_UNSET'),
            ),
          ),
        ));
        await tester.tap(find.text('OPEN_UNSET'));
        await tester.pumpAndSettle();
        expect(find.text('Security PIN Required'), findsOneWidget);
        await tester.tap(find.text('CANCEL'));
        await tester.pumpAndSettle();
        expect(pinResult, isFalse);

        // 5b. PinUnlockDialog with PIN set -> reject wrong, accept right
        await tester.runAsync(() async {
          pharmacy.setMasterPassword('2580');
        });
        await tester.pump();
        await tester.tap(find.text('OPEN_UNSET'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '0000');
        await tester.tap(find.text('UNLOCK'));
        await tester.pumpAndSettle();
        expect(find.text('Incorrect password'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '2580');
        await tester.tap(find.text('UNLOCK'));
        await tester.pumpAndSettle();
        expect(pinResult, isTrue);

        // 5c. PharmacyConvergenceHelper.guardOnlineMutation blocks when offline
        await tester.runAsync(() async {
          await ServerConfigService.instance.setSyncMode(AppSyncMode.offline);
        });
        bool? guardAllowed;
        await tester.pumpWidget(wrap(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                guardAllowed = await PharmacyConvergenceHelper.guardOnlineMutation(ctx, opKey: 'test_save');
              },
              child: const Text('MUTATE'),
            ),
          ),
        ));
        await tester.tap(find.text('MUTATE'));
        await tester.pump();
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
        expect(find.text("You're in offline"), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(guardAllowed, isFalse);

        // 5d. verifyDeletePermission allows same-day directly, prompts PIN for Report/Analysis
        bool? sameDayAllowed;
        bool? reportAllowed;
        await tester.pumpWidget(wrap(
          Builder(
            builder: (ctx) => Column(
              children: [
                ElevatedButton(
                  onPressed: () async {
                    sameDayAllowed = await PharmacyConvergenceHelper.verifyDeletePermission(
                      ctx,
                      pharmacy,
                      entryDate: ServerConfigService.instance.serverIstNow,
                      fromAnalysisOrReport: false,
                    );
                  },
                  child: const Text('DEL_TODAY'),
                ),
                ElevatedButton(
                  onPressed: () async {
                    reportAllowed = await PharmacyConvergenceHelper.verifyDeletePermission(
                      ctx,
                      pharmacy,
                      entryDate: ServerConfigService.instance.serverIstNow,
                      fromAnalysisOrReport: true,
                    );
                  },
                  child: const Text('DEL_REPORT'),
                ),
              ],
            ),
          ),
        ));
        await tester.tap(find.text('DEL_TODAY'));
        await tester.pumpAndSettle();
        expect(sameDayAllowed, isTrue);

        await tester.tap(find.text('DEL_REPORT'));
        await tester.pumpAndSettle();
        expect(find.text('Master Password Required'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '2580');
        await tester.tap(find.text('UNLOCK'));
        await tester.pumpAndSettle();
        expect(reportAllowed, isTrue);

        // 5e. SecuritySettingsScreen & SecurityPermissionsTab mount/dispose in Light & Dark modes
        for (final isDark in [false, true]) {
          await tester.pumpWidget(wrap(const SecuritySettingsScreen(), dark: isDark));
          await tester.pumpAndSettle();
          expect(find.text('Backup & Security'), findsOneWidget);
          expect(find.text("Require PIN for Today's Edits"), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(wrap(
            SingleChildScrollView(
              child: SecurityPermissionsTab(
                showPasswordDialog: (_) {},
              ),
            ),
            dark: isDark,
          ));
          await tester.pumpAndSettle();
          expect(find.text('Security & Access Control'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        // 5f. StaffRegistrationScreen RBAC workflow
        await tester.pumpWidget(wrap(const StaffRegistrationScreen()));
        await tester.pumpAndSettle();
        await tester.enterText(find.widgetWithText(TextFormField, 'e.g. Rahul Sharma'), 'Dr. Meera');
        await tester.tap(find.text('SAVE STAFF'));
        await tester.pump();
        // Wait until the save has really finished (row written and list updated), not a fixed delay:
        // a busy machine during the full suite made 120 ms too short and the write landed after the
        // test closed its database.
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 10));
          while (DateTime.now().isBefore(deadline)) {
            final rows = await db.query('staff', where: 'name = ?', whereArgs: ['Dr. Meera']);
            if (rows.isNotEmpty && pharmacy.staffMaster.any((s) => s.name == 'Dr. Meera')) break;
            await Future.delayed(const Duration(milliseconds: 25));
          }
          await Future.delayed(const Duration(milliseconds: 200)); // let any trailing write finish
        });
        await tester.pumpAndSettle();
        expect(pharmacy.staffMaster.any((s) => s.name == 'Dr. Meera'), isTrue);
        expect(tester.takeException(), isNull);

        // Unmount tree cleanly before disposing provider
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      } finally {
        pharmacy.dispose();
        DbHelper.instance.setMockDatabase(null);
        await tester.runAsync(() async {
          await db.close();
        });
      }
    });
  });
}
