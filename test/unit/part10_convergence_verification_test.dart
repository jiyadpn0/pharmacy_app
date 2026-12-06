import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/services/blocking_dependency_service.dart';
import 'package:pharmacy_app/services/lan_sync_service.dart';
import 'package:pharmacy_app/services/report_cache_service.dart';
import 'package:pharmacy_app/services/sync_event_bus.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Part 10: Multi-Terminal Convergence & Guard Verification', () {
    test('All mutation & admin screens enforce guardOnlineMutation', () {
      final guardedFiles = <String, String>{
        'lib/screens/sales_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/purchase_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/sales_return_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/purchase_return_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/damage_entry_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/damage_expiry_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/stock_adjustment_batch_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/quick_adjust_dialog.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/reports/supplier_expiry_return_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/product_merge_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/current_stock_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/lists/stock_list_report_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/master/product_registration_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/master/product_import_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/opening_stock_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/stock_checking_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/customer_ledger_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/payment_entry_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/reports/day_closing_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/settings_screen.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/settings/excel_reports_tab.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
        'lib/screens/settings/database_backup_tab.dart': 'PharmacyConvergenceHelper.guardOnlineMutation',
      };

      for (final entry in guardedFiles.entries) {
        final file = File(entry.key);
        expect(file.existsSync(), isTrue, reason: '${entry.key} must exist');
        final content = file.readAsStringSync();
        expect(
          content.contains(entry.value),
          isTrue,
          reason: '${entry.key} must enforce ${entry.value}',
        );
      }
    });

    test('MainShell wires Part 4-9 LAN convergence events & live stock views subscribe to SyncEventBus', () {
      final mainShell = File('lib/screens/main_shell.dart').readAsStringSync();
      for (final action in [
        'DOC_VOIDED',
        'PRODUCT_MERGED',
        'BATCH_DELETED',
        'PRODUCT_DELETED',
        'STOCK_RECONCILED',
        'BATCHES_CONSOLIDATED',
        'CLEANUP_INVALID_PRODUCTS',
        'BULK_DELETE',
        'BULK_IMPORT',
        'DB_REFRESHED',
      ]) {
        expect(
          mainShell.contains("case '$action':"),
          isTrue,
          reason: 'main_shell.dart must handle LAN event $action',
        );
      }

      final realtimeStock = File('lib/screens/realtime_stock_screen.dart').readAsStringSync();
      expect(realtimeStock.contains('SyncEventBus.instance.stream.listen'), isTrue);

      final stockList = File('lib/screens/stock_list_screen.dart').readAsStringSync();
      expect(stockList.contains('SyncEventBus.instance.stream.listen'), isTrue);
      expect(stockList.contains('_summaryStat("LOW STOCK", "12"'), isFalse);
    });

    test('ReportCacheService stores and invalidates cached report rows', () {
      final cache = ReportCacheService.instance;
      cache.invalidate();
      expect(cache.get('sales_summary_today'), isNull);

      cache.put('sales_summary_today', [
        {'entry_no': '101', 'grand_total': 250.0},
      ]);
      final hit = cache.get('sales_summary_today');
      expect(hit, isNotNull);
      expect(hit!.length, equals(1));
      expect(hit.first['entry_no'], equals('101'));

      cache.invalidate();
      expect(cache.get('sales_summary_today'), isNull);
    });

    test('SyncEventBus delivers TableChangedEvent notifications to active listeners', () async {
      final List<String> tables = [];
      final completer = Completer<void>();
      late final StreamSubscription sub;
      sub = SyncEventBus.instance.stream.listen((event) {
        if (event is TableChangedEvent) {
          tables.add(event.tableName);
          if (tables.length >= 2 && !completer.isCompleted) {
            completer.complete();
          }
        }
      });

      SyncEventBus.instance.notifyTableChanged('product_master');
      SyncEventBus.instance.notifyTableChanged('stock_batches');
      await completer.future.timeout(const Duration(seconds: 2));
      await sub.cancel();

      expect(tables, containsAll(['product_master', 'stock_batches']));
    });

    test('BlockingEntriesException formats 1-by-1 consumed batch dependencies clearly', () {
      const ex = BlockingEntriesException(
        message: "Batch 'B100' of 'DOLO 650' is already consumed.",
        productName: 'DOLO 650',
        batchNumber: 'B100',
        entries: [
          BlockingEntryItem(
            entryType: 'Sales',
            entryNo: '1042',
            date: '2026-12-05T10:00:00',
            partyName: 'Patient: Ramesh',
            batchNumber: 'B100',
            qtyConsumed: 5,
            terminalId: 'POS-02',
          ),
          BlockingEntryItem(
            entryType: 'Purchase Return',
            entryNo: '18',
            date: '2026-12-06T08:30:00',
            partyName: 'Supplier: MedPlus Dist',
            batchNumber: 'B100',
            qtyConsumed: 2,
            terminalId: 'POS-01',
          ),
        ],
      );

      final formatted = ex.formattedList();
      expect(formatted, contains('1. Sales #1042 | 05/12/2026 | -5 units | Patient: Ramesh | PC: POS-02'));
      expect(formatted, contains('2. Purchase Return #18 | 06/12/2026 | -2 units | Supplier: MedPlus Dist | PC: POS-01'));
      expect(ex.toString(), contains('Dependent Entries (2):'));
    });

    test('LanSyncService deduplicates repeated event IDs within single session', () {
      int executionCount = 0;
      final uniqueId = 'PART10_EVT_${DateTime.now().microsecondsSinceEpoch}';

      LanSyncService.instance.handleIncomingEvent(uniqueId, () {
        executionCount++;
      });
      LanSyncService.instance.handleIncomingEvent(uniqueId, () {
        executionCount++;
      });

      expect(executionCount, equals(1));
    });
  });

  group('Part 10: SQLite Stock, Soft-Void & Consolidation Invariants', () {
    late Database db;

    setUp(() async {
      db = await openDatabase(
        inMemoryDatabasePath,
        version: 1,
        onCreate: (d, v) async {
          await DbHelper.instance.ensureStockConvergenceTables(d);
          await d.execute('''
            CREATE TABLE stock_batches (
              id TEXT,
              product_id TEXT,
              batch_number TEXT,
              current_stock INTEGER DEFAULT 0,
              is_active INTEGER DEFAULT 1,
              is_deleted INTEGER DEFAULT 0
            )
          ''');
          await d.execute('''
            CREATE TABLE sales_invoices (
              entry_no TEXT PRIMARY KEY,
              grand_total REAL DEFAULT 0.0,
              is_deleted INTEGER DEFAULT 0,
              terminal_id TEXT
            )
          ''');
          await d.execute('''
            CREATE TABLE sales_items (
              invoice_no TEXT,
              product_id TEXT,
              batch_number TEXT,
              qty INTEGER DEFAULT 0
            )
          ''');
        },
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('Soft-void preserves header/items while excluding totals from active sales report', () async {
      await db.insert('sales_invoices', {
        'entry_no': '101',
        'grand_total': 500.0,
        'is_deleted': 0,
        'terminal_id': 'POS-01',
      });
      await db.insert('sales_invoices', {
        'entry_no': '102',
        'grand_total': 300.0,
        'is_deleted': 1, // Soft-voided
        'terminal_id': 'POS-02',
      });
      await db.insert('sales_items', {
        'invoice_no': '102',
        'product_id': 'P1',
        'batch_number': 'B1',
        'qty': 3,
      });

      final allHeaders = await db.query('sales_invoices');
      final activeTotals = await db.rawQuery(
        'SELECT COALESCE(SUM(grand_total), 0.0) AS total FROM sales_invoices WHERE IFNULL(is_deleted, 0) = 0',
      );
      final voidedItems = await db.query('sales_items', where: 'invoice_no = ?', whereArgs: ['102']);

      expect(allHeaders.length, equals(2));
      expect((activeTotals.first['total'] as num).toDouble(), equals(500.0));
      expect(voidedItems.length, equals(1)); // Line items preserved for restore/audit
    });

    test('Net-delta edit & batch consolidation preserve exact ledger sum', () async {
      await db.insert('stock_batches', {
        'id': 'B_ROW_1',
        'product_id': 'P_CONSOL',
        'batch_number': 'BX1',
        'current_stock': 40,
      });
      await db.insert('stock_batches', {
        'id': 'B_ROW_2',
        'product_id': 'P_CONSOL',
        'batch_number': 'BX1',
        'current_stock': 25,
      });

      await db.transaction((txn) async {
        // Initial purchase (+65 across two split rows) + Sale edit net-delta (-10 -> -15 = delta -5)
        await DbHelper.instance.recordStockLedgerEntryInTxn(
          txn,
          entryType: 'PURCHASE',
          referenceNo: 'PUR-501',
          productId: 'P_CONSOL',
          batchNumber: 'BX1',
          quantityDelta: 65,
          branchId: 'MAIN_STORE',
          terminalId: 'POS-01',
          idempotencyKey: 'IDEMP_CONSOL_PUR_501',
        );
        await DbHelper.instance.recordStockLedgerEntryInTxn(
          txn,
          entryType: 'SALE_EDIT_DELTA',
          referenceNo: 'INV-501',
          productId: 'P_CONSOL',
          batchNumber: 'BX1',
          quantityDelta: -5,
          branchId: 'MAIN_STORE',
          terminalId: 'POS-02',
          idempotencyKey: 'IDEMP_CONSOL_EDIT_501',
        );

        // Consolidate duplicate rows into rowid ASC survivor and apply net-delta
        final dupRows = await txn.query(
          'stock_batches',
          columns: ['rowid', 'current_stock'],
          where: 'product_id = ? AND batch_number = ?',
          whereArgs: ['P_CONSOL', 'BX1'],
          orderBy: 'rowid ASC',
        );
        final keepRowId = dupRows.first['rowid'] as int;
        final totalSum = dupRows.fold<int>(0, (sum, r) => sum + ((r['current_stock'] as num).toInt()));
        await txn.rawUpdate(
          'UPDATE stock_batches SET current_stock = ? WHERE rowid = ?',
          [totalSum - 5, keepRowId],
        );
        await txn.rawDelete(
          'DELETE FROM stock_batches WHERE product_id = ? AND batch_number = ? AND rowid != ?',
          ['P_CONSOL', 'BX1', keepRowId],
        );
      });

      final remainingBatches = await db.query(
        'stock_batches',
        where: 'product_id = ? AND batch_number = ?',
        whereArgs: ['P_CONSOL', 'BX1'],
      );
      final ledgerSumRow = await db.rawQuery(
        'SELECT SUM(quantity_delta) AS net_qty FROM stock_ledger WHERE product_id = ? AND batch_number = ?',
        ['P_CONSOL', 'BX1'],
      );

      expect(remainingBatches.length, equals(1));
      expect(remainingBatches.first['current_stock'], equals(60));
      expect((ledgerSumRow.first['net_qty'] as num).toInt(), equals(60));
    });
  });
}
