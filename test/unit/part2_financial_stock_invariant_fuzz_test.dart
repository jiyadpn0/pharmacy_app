import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/providers/pharmacy_convergence_helper.dart';
import 'package:pharmacy_app/providers/pharmacy_provider.dart';
import 'package:pharmacy_app/services/customer_ledger_service.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/stock_outbox_service.dart';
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
    tempRootDir = await Directory.systemTemp.createTemp('pharmapro_part2_fuzz_');
    await databaseFactory.setDatabasesPath(tempRootDir.path);
    SharedPreferences.setMockInitialValues({
      'app_sync_mode': 0, // offline: payments must stay local in tests, never call the real cloud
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
        lower.contains('syntax error');
  }

  Future<PharmacyProvider> bootProvider() async {
    await DbHelper.instance.database;
    final provider = PharmacyProvider();
    await provider.initFutureForTest;
    await provider.loadRecentDocumentsFromDb();
    await provider.syncInventoryFromDb();
    return provider;
  }

  Future<void> seedProductMaster(
    Database db, {
    required String id,
    required String name,
    int packing = 10,
    double mrp = 100.0,
    double pRate = 60.0,
    double sRate = 90.0,
  }) async {
    await db.insert('product_master', {
      'id': id,
      'name': name,
      'packing': packing,
      'hsn_code': '3004',
      'mrp': mrp,
      'purchase_rate': pRate,
      'sale_rate': sRate,
      'gst_percent': 12.0,
      'is_active': 1,
      'is_synced': 1,
    });
  }

  Future<void> seedSupplier(Database db, String id, String name, {double balance = 0.0}) async {
    await db.insert('suppliers', {
      'id': id,
      'name': name,
      'phone': '9999999999',
      'address': 'Test City',
      'gst_in': '27ABCDE1234F1Z5',
      'dl_number': 'DL-100',
      'current_balance': balance,
    });
  }

  Future<void> seedPatient(Database db, String id, String name, {double balance = 0.0}) async {
    await db.insert('patients', {
      'id': id,
      'name': name,
      'mobile': '8888888888',
      'address': 'Test Lane',
      'current_balance': balance,
      'is_active': 1,
    });
  }

  /// Verifies across the entire SQLite database that:
  /// 1) SUM(stock_batches.current_stock) == SUM(stock_ledger.quantity_delta) per (product_id, batch)
  /// 2) No negative stock_batches rows exist
  Future<void> assertStockBatchLedgerInvariant(Database db) async {
    final batches = await db.rawQuery('''
      SELECT product_id, LOWER(TRIM(batch_number)) AS bkey, SUM(current_stock) AS batch_sum, MIN(current_stock) AS min_stock
      FROM stock_batches
      GROUP BY product_id, LOWER(TRIM(batch_number))
    ''');
    final ledger = await db.rawQuery('''
      SELECT product_id, LOWER(TRIM(batch_number)) AS bkey, SUM(quantity_delta) AS ledger_sum
      FROM stock_ledger
      GROUP BY product_id, LOWER(TRIM(batch_number))
    ''');

    final Map<String, int> batchMap = {};
    for (final r in batches) {
      final key = '${r['product_id']}|${r['bkey']}';
      final minS = (r['min_stock'] as num?)?.toInt() ?? 0;
      expect(minS, greaterThanOrEqualTo(0), reason: 'Negative stock_batches row found for $key');
      batchMap[key] = (r['batch_sum'] as num?)?.toInt() ?? 0;
    }

    final Map<String, int> ledgerMap = {};
    for (final r in ledger) {
      final key = '${r['product_id']}|${r['bkey']}';
      ledgerMap[key] = (r['ledger_sum'] as num?)?.toInt() ?? 0;
    }

    final allKeys = {...batchMap.keys, ...ledgerMap.keys};
    for (final key in allKeys) {
      final bSum = batchMap[key] ?? 0;
      final lSum = ledgerMap[key] ?? 0;
      expect(
        bSum,
        equals(lSum),
        reason: 'Stock/Ledger mismatch for $key: stock_batches=$bSum vs stock_ledger=$lSum',
      );
    }
  }

  Future<double> getSupplierBalance(Database db, String name) async {
    final rows = await db.query('suppliers', columns: ['current_balance'], where: 'name = ? COLLATE NOCASE', whereArgs: [name]);
    return rows.isEmpty ? 0.0 : (rows.first['current_balance'] as num?)?.toDouble() ?? 0.0;
  }

  Future<double> getPatientBalance(Database db, String name) async {
    final rows = await db.query('patients', columns: ['current_balance'], where: 'name = ? COLLATE NOCASE', whereArgs: [name]);
    return rows.isEmpty ? 0.0 : (rows.first['current_balance'] as num?)?.toDouble() ?? 0.0;
  }

  Future<int> getBatchStock(Database db, String productId, String batch) async {
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(current_stock), 0) AS s FROM stock_batches WHERE product_id = ? AND batch_number = ? COLLATE NOCASE',
      [productId, batch],
    );
    return (rows.first['s'] as num?)?.toInt() ?? 0;
  }

  PurchaseEntry makePurchase({
    required String entryNo,
    required String supplier,
    required DateTime date,
    required List<PurchaseItem> items,
    required double grandTotal,
    int paymentStatus = 0,
    double paidAmount = 0.0,
    String? paymentMode,
  }) {
    return PurchaseEntry(
      entryNo: entryNo,
      date: date,
      supplierName: supplier,
      supInvNo: 'SINV-$entryNo',
      supInvDate: date,
      doneBy: 'Admin',
      invTotal: grandTotal,
      subTotal: grandTotal,
      grandTotal: grandTotal,
      paymentStatus: paymentStatus,
      paidAmount: paidAmount,
      paymentMode: paymentMode,
      financialYear: '2026-27',
      items: items,
    );
  }

  SaleInvoice makeSale({
    required String entryNo,
    required DateTime date,
    required String customerAcc,
    required String patient,
    required List<SaleItem> items,
    required double grandTotal,
    double rcvdAmt = 0.0,
    bool isPaid = false,
  }) {
    return SaleInvoice(
      entryNo: entryNo,
      date: date,
      customerAcc: customerAcc,
      patient: patient,
      doctor: 'Dr. Test',
      items: items,
      subTotal: grandTotal,
      rcvdAmt: rcvdAmt,
      grandTotal: grandTotal,
      isPaid: isPaid,
      financialYear: '2026-27',
    );
  }

  group('Part 2: Edit, Partial Return & Soft-Delete Invariants', () {
    test('Purchases: paid/partial/credit, fQty, edit up from 0 stock, blocked edit/delete & multi-batch delete', () async {
      final List<String> logs = [];
      final origPrint = debugPrint;
      debugPrint = (String? msg, {int? wrapWidth}) {
        if (msg != null) logs.add(msg);
      };

      try {
        final db = await DbHelper.instance.database;
        await seedProductMaster(db, id: 'P1', name: 'Dolo 650', packing: 10);
        await seedProductMaster(db, id: 'P2', name: 'Augmentin', packing: 6);
        await seedSupplier(db, 'SUP1', 'Alpha Pharma');
        await seedPatient(db, 'PAT1', 'Ravi Kumar');
        final provider = await bootProvider();

        // 1. Multi-batch purchase P1 (with fQty & packin) -> Credit 1000
        await provider.savePurchase(makePurchase(
          entryNo: '1',
          supplier: 'Alpha Pharma',
          date: DateTime(2026, 12, 1),
          grandTotal: 1000.0,
          paymentStatus: 0,
          paidAmount: 0.0,
          items: [
            PurchaseItem(id: 'P1', productName: 'Dolo 650', batch: 'B1', expiry: '12/28', packin: 10, qty: 4, fQty: 1, mrp: 100, pRate: 60, sRate: 90, total: 600),
            PurchaseItem(id: 'P2', productName: 'Augmentin', batch: 'B2', expiry: '12/28', packin: 6, qty: 5, fQty: 0, mrp: 120, pRate: 80, sRate: 110, total: 400),
          ],
        ));
        expect(await getBatchStock(db, 'P1', 'B1'), 50); // (4+1)*10
        expect(await getBatchStock(db, 'P2', 'B2'), 30); // 5*6
        expect(await getSupplierBalance(db, 'Alpha Pharma'), closeTo(1000.0, 0.01));
        await assertStockBatchLedgerInvariant(db);

        // 2. Partial-paid Purchase 2 (grandTotal 800, paidAmount 300, paymentStatus 0) -> paid_amount persisted, supplier += 500
        await provider.savePurchase(makePurchase(
          entryNo: '2',
          supplier: 'Alpha Pharma',
          date: DateTime(2026, 12, 2),
          grandTotal: 800.0,
          paymentStatus: 0,
          paidAmount: 300.0,
          items: [
            PurchaseItem(id: 'P1', productName: 'Dolo 650', batch: 'B1P2', expiry: '12/28', packin: 10, qty: 8, fQty: 0, mrp: 100, pRate: 100, sRate: 120, total: 800),
          ],
        ));
        final p2Row = await db.query('purchase_entries', where: 'entry_no = ?', whereArgs: ['2']);
        expect((p2Row.first['paid_amount'] as num).toDouble(), closeTo(300.0, 0.01));
        expect(await getSupplierBalance(db, 'Alpha Pharma'), closeTo(1500.0, 0.01));

        // Delete multi-batch Partial Purchase 2 -> reverses ONLY unpaid 500, removes 80 units!
        await provider.deletePurchase('2');
        expect(await getBatchStock(db, 'P1', 'B1P2'), 0);
        expect(await getSupplierBalance(db, 'Alpha Pharma'), closeTo(1000.0, 0.01));
        await assertStockBatchLedgerInvariant(db);

        // 3. Sell ALL 50 units of P1|B1, then test:
        //    a) edit Purchase 1 down to 40 -> MUST BLOCK
        //    b) delete Purchase 1 -> MUST BLOCK
        //    c) edit Purchase 1 UP from 50 to 60 when stock=0 -> MUST succeed & result in 10 on shelf!
        final prodB1 = Product(id: 'P1', name: 'Dolo 650', batch: 'B1', expiry: '12/28', packSize: 10, stock: 50, purchaseRate: 60, salePrice: 90, mrp: 100);
        await provider.saveSale(makeSale(
          entryNo: 'S1',
          date: DateTime(2026, 12, 2),
          customerAcc: 'CASH',
          patient: 'Ravi Kumar',
          grandTotal: 450.0,
          rcvdAmt: 450.0,
          isPaid: true,
          items: [SaleItem(product: prodB1, qty: 50, packin: 10, mrp: 100, sRate: 90, total: 450)],
        ));
        expect(await getBatchStock(db, 'P1', 'B1'), 0);

        await expectLater(
          () => provider.savePurchase(
            makePurchase(
              entryNo: '1',
              supplier: 'Alpha Pharma',
              date: DateTime(2026, 12, 1),
              grandTotal: 900.0,
              items: [
                PurchaseItem(id: 'P1', productName: 'Dolo 650', batch: 'B1', expiry: '12/28', packin: 10, qty: 4, fQty: 0, mrp: 100, pRate: 60, sRate: 90, total: 500),
                PurchaseItem(id: 'P2', productName: 'Augmentin', batch: 'B2', expiry: '12/28', packin: 6, qty: 5, fQty: 0, mrp: 120, pRate: 80, sRate: 110, total: 400),
              ],
            ),
            isEditMode: true,
          ),
          throwsA(anything),
        );
        await assertStockBatchLedgerInvariant(db);
        expect(await getSupplierBalance(db, 'Alpha Pharma'), closeTo(1000.0, 0.01));

        await expectLater(() => provider.deletePurchase('1'), throwsA(anything));

        // Edit Purchase 1 UP from 50 -> 60 (5 paid + 1 free) while current_stock == 0
        await provider.savePurchase(
          makePurchase(
            entryNo: '1',
            supplier: 'Alpha Pharma',
            date: DateTime(2026, 12, 1),
            grandTotal: 1150.0,
            items: [
              PurchaseItem(id: 'P1', productName: 'Dolo 650', batch: 'B1', expiry: '12/28', packin: 10, qty: 5, fQty: 1, mrp: 100, pRate: 60, sRate: 90, total: 750),
              PurchaseItem(id: 'P2', productName: 'Augmentin', batch: 'B2', expiry: '12/28', packin: 6, qty: 5, fQty: 0, mrp: 120, pRate: 80, sRate: 110, total: 400),
            ],
          ),
          isEditMode: true,
        );
        expect(await getBatchStock(db, 'P1', 'B1'), 10);
        expect(await getSupplierBalance(db, 'Alpha Pharma'), closeTo(1150.0, 0.01));
        await assertStockBatchLedgerInvariant(db);

        // Delete S1, then delete multi-batch Purchase 1 -> tests itemMap fix!
        await provider.deleteSale('S1');
        await provider.deletePurchase('1');
        expect(await getBatchStock(db, 'P1', 'B1'), 0);
        expect(await getBatchStock(db, 'P2', 'B2'), 0);
        expect(await getSupplierBalance(db, 'Alpha Pharma'), closeTo(0.0, 0.01));
        await assertStockBatchLedgerInvariant(db);

        expect(logs.where(containsSqlError), isEmpty);
      } finally {
        debugPrint = origPrint;
      }
    });

    test('Sales, UPI/CARD/CASH case-insensitivity, remote void & CustomerLedgerService', () async {
      final List<String> logs = [];
      final origPrint = debugPrint;
      debugPrint = (String? msg, {int? wrapWidth}) {
        if (msg != null) logs.add(msg);
      };

      try {
        final db = await DbHelper.instance.database;
        await seedProductMaster(db, id: 'P1', name: 'Crocin', packing: 10);
        await seedSupplier(db, 'SUP1', 'Beta Med');
        await seedPatient(db, 'PAT1', 'Meena');
        final provider = await bootProvider();

        await provider.savePurchase(makePurchase(
          entryNo: '10',
          supplier: 'Beta Med',
          date: DateTime.now(),
          grandTotal: 500.0,
          paymentStatus: 1,
          paidAmount: 500.0,
          items: [PurchaseItem(id: 'P1', productName: 'Crocin', batch: 'C1', expiry: '12/28', packin: 10, qty: 10, mrp: 10, pRate: 5, sRate: 10, total: 500)],
        ));

        final pObj = Product(id: 'P1', name: 'Crocin', batch: 'C1', expiry: '12/28', packSize: 10, stock: 100, purchaseRate: 5, salePrice: 10, mrp: 10);

        // 1. UPI lowercase/mixed-case sale -> must NOT affect patient balance
        await provider.saveSale(makeSale(
          entryNo: '101',
          date: DateTime.now(),
          customerAcc: 'upi',
          patient: 'Meena',
          grandTotal: 100.0,
          rcvdAmt: 0.0,
          isPaid: false,
          items: [SaleItem(product: pObj, qty: 10, packin: 10, mrp: 10, sRate: 10, total: 100)],
        ));
        expect(await getPatientBalance(db, 'Meena'), closeTo(0.0, 0.01));

        // 2. Credit partial sale (grandTotal 300, rcvd 100 -> +200 balance)
        await provider.saveSale(makeSale(
          entryNo: '102',
          date: DateTime.now(),
          customerAcc: 'Credit',
          patient: 'Meena',
          grandTotal: 300.0,
          rcvdAmt: 100.0,
          isPaid: false,
          items: [SaleItem(product: pObj, qty: 30, packin: 10, mrp: 10, sRate: 10, total: 300)],
        ));
        expect(await getPatientBalance(db, 'Meena'), closeTo(200.0, 0.01));
        expect(provider.todayRevenue, closeTo(400.0, 0.01));
        expect(provider.todaySalesCount, 2);

        // Edit sale 102: reduce qty 30->20, grandTotal 200, rcvd 50 -> unpaid 150, move date to yesterday -> checks invoice_no & todayRevenue!
        await provider.saveSale(
          makeSale(
            entryNo: '102',
            date: DateTime.now().subtract(const Duration(days: 1)),
            customerAcc: 'Credit',
            patient: 'Meena',
            grandTotal: 200.0,
            rcvdAmt: 50.0,
            isPaid: false,
            items: [SaleItem(product: pObj, qty: 20, packin: 10, mrp: 10, sRate: 10, total: 200)],
          ),
          isEditMode: true,
        );
        expect(await getPatientBalance(db, 'Meena'), closeTo(150.0, 0.01));
        expect(await getBatchStock(db, 'P1', 'C1'), 70);
        expect(provider.todayRevenue, closeTo(100.0, 0.01));
        expect(provider.todaySalesCount, 1);

        final inv102 = await db.query('sales_invoices', where: 'entry_no = ?', whereArgs: ['102']);
        expect(inv102.first['invoice_no'], '102');

        // CustomerLedgerService check: 'upi' sale 101 must count as Paid, only 102 adds 150 net due
        final ledger = await CustomerLedgerService.instance.fetchPatientLedger('Meena');
        final totalDebit = ledger.fold<double>(0.0, (s, e) => s + ((e['debit'] as num?)?.toDouble() ?? 0.0));
        final totalCredit = ledger.fold<double>(0.0, (s, e) => s + ((e['credit'] as num?)?.toDouble() ?? 0.0));
        expect(totalDebit, closeTo(300.0, 0.01)); // 100 + 200
        expect(totalCredit, closeTo(150.0, 0.01)); // 100 (upi paid) + 50 (rcvd on 102)
        expect(totalDebit - totalCredit, closeTo(150.0, 0.01));

        // Remote void on 'upi' sale 101 -> must NOT drive Meena negative!
        await db.transaction((txn) async {
          await PharmacyConvergenceHelper.applyLocalVoidInTxnForTest(
            txn,
            table: 'sales_invoices',
            entryNo: '101',
            branchId: 'MAIN_STORE',
            terminalId: 'POS-02',
          );
        });
        expect(await getPatientBalance(db, 'Meena'), closeTo(150.0, 0.01));
        expect(await getBatchStock(db, 'P1', 'C1'), 80);

        // Remote void on credit sale 102 -> reverses 150 balance -> 0.0
        await db.transaction((txn) async {
          await PharmacyConvergenceHelper.applyLocalVoidInTxnForTest(
            txn,
            table: 'sales_invoices',
            entryNo: '102',
            branchId: 'MAIN_STORE',
            terminalId: 'POS-02',
          );
        });
        expect(await getPatientBalance(db, 'Meena'), closeTo(0.0, 0.01));
        expect(await getBatchStock(db, 'P1', 'C1'), 100);
        await assertStockBatchLedgerInvariant(db);

        expect(logs.where(containsSqlError), isEmpty);
      } finally {
        debugPrint = origPrint;
      }
    });

    test('Partial & repeated Sales Returns + Purchase Returns (fQty, phantom-stock guard, PRET- normalization)', () async {
      final List<String> logs = [];
      final origPrint = debugPrint;
      debugPrint = (String? msg, {int? wrapWidth}) {
        if (msg != null) logs.add(msg);
      };

      try {
        final db = await DbHelper.instance.database;
        await seedProductMaster(db, id: 'P1', name: 'Pan D', packing: 10);
        await seedSupplier(db, 'SUP1', 'Gamma Dist');
        await seedPatient(db, 'PAT1', 'Arjun');
        final provider = await bootProvider();

        await provider.savePurchase(makePurchase(
          entryNo: '20',
          supplier: 'Gamma Dist',
          date: DateTime(2026, 12, 1),
          grandTotal: 1000.0,
          items: [
            PurchaseItem(id: 'P1', productName: 'Pan D', batch: 'PD1', expiry: '12/28', packin: 10, qty: 8, fQty: 2, mrp: 100, pRate: 100, sRate: 100, total: 1000),
          ],
        ));
        // Total 100 units purchased (80 paid + 20 free)
        expect(await getBatchStock(db, 'P1', 'PD1'), 100);

        // Purchase Return 1: qty=2, fQty=1, looseQty=3, packin=10 => 33 units
        await provider.savePurchaseReturn(PurchaseReturnEntry(
          entryNo: '1',
          date: DateTime(2026, 12, 2),
          supplierName: 'Gamma Dist',
          originalPurchaseNo: '20',
          grandTotal: 200.0,
          financialYear: '2026-27',
          items: [
            PurchaseItem(id: 'P1', productName: 'Pan D', batch: 'PD1', packin: 10, qty: 2, fQty: 1, looseQty: 3, mrp: 100, pRate: 100, total: 200),
          ],
        ));
        expect(await getBatchStock(db, 'P1', 'PD1'), 67);
        expect(await getSupplierBalance(db, 'Gamma Dist'), closeTo(800.0, 0.01));

        // Attempt Purchase Return 2 exceeding remaining 67 (33 already returned including fQty!) -> MUST BLOCK
        await expectLater(
          () => provider.savePurchaseReturn(PurchaseReturnEntry(
            entryNo: '2',
            date: DateTime(2026, 12, 2),
            supplierName: 'Gamma Dist',
            originalPurchaseNo: '20',
            grandTotal: 700.0,
            financialYear: '2026-27',
            items: [
              PurchaseItem(id: 'P1', productName: 'Pan D', batch: 'PD1', packin: 10, qty: 7, fQty: 0, looseQty: 0, mrp: 100, pRate: 100, total: 700),
            ],
          )),
          throwsA(anything),
        );

        // Deleting Purchase '20' while active Purchase Return 'PRET-1' exists -> MUST BLOCK
        await expectLater(() => provider.deletePurchase('20'), throwsA(anything));

        // Edit Purchase Return 1 without 'PRET-' prefix -> normalizes to 'PRET-1' cleanly!
        await provider.savePurchaseReturn(
          PurchaseReturnEntry(
            entryNo: '1',
            date: DateTime(2026, 12, 2),
            supplierName: 'Gamma Dist',
            originalPurchaseNo: '20',
            grandTotal: 150.0,
            financialYear: '2026-27',
            items: [
              PurchaseItem(id: 'P1', productName: 'Pan D', batch: 'PD1', packin: 10, qty: 1, fQty: 1, looseQty: 0, mrp: 100, pRate: 100, total: 150),
            ],
          ),
          isEdit: true,
        );
        expect(await getBatchStock(db, 'P1', 'PD1'), 80); // 100 - 20
        expect(await getSupplierBalance(db, 'Gamma Dist'), closeTo(850.0, 0.01));

        // Now sell 60 units in Sale 'S20' (stock goes 80 -> 20)
        final pObj = Product(id: 'P1', name: 'Pan D', batch: 'PD1', expiry: '12/28', packSize: 10, stock: 80, purchaseRate: 100, salePrice: 10, mrp: 10);
        await provider.saveSale(makeSale(
          entryNo: 'S20',
          date: DateTime(2026, 12, 3),
          customerAcc: 'Credit',
          patient: 'Arjun',
          grandTotal: 600.0,
          rcvdAmt: 0.0,
          isPaid: false,
          items: [SaleItem(product: pObj, qty: 60, packin: 10, mrp: 10, sRate: 10, total: 600)],
        ));
        expect(await getBatchStock(db, 'P1', 'PD1'), 20);

        // Partial Sales Return 1: return 25 units (20 + 5 fQty) => stock 20 -> 45
        await provider.saveSaleReturn(SaleReturnInvoice(
          entryNo: '1',
          date: DateTime(2026, 12, 4),
          customerAcc: 'Credit',
          patient: 'Arjun',
          doctor: 'Dr. Test',
          originalInvoiceNo: 'S20',
          grandTotal: 250.0,
          financialYear: '2026-27',
          items: [SaleItem(product: pObj, qty: 20, fQty: 5, packin: 10, mrp: 10, sRate: 10, total: 250)],
        ));
        expect(await getBatchStock(db, 'P1', 'PD1'), 45);
        expect(await getPatientBalance(db, 'Arjun'), closeTo(350.0, 0.01));

        // Duplicate-line over-return attempt on Return 2 (20 + 20 = 40 > remaining 35!) -> MUST BLOCK
        await expectLater(
          () => provider.saveSaleReturn(SaleReturnInvoice(
            entryNo: '2',
            date: DateTime(2026, 12, 4),
            customerAcc: 'Credit',
            patient: 'Arjun',
            doctor: 'Dr. Test',
            originalInvoiceNo: 'S20',
            grandTotal: 400.0,
            financialYear: '2026-27',
            items: [
              SaleItem(product: pObj, qty: 20, packin: 10, mrp: 10, sRate: 10, total: 200),
              SaleItem(product: pObj, qty: 20, packin: 10, mrp: 10, sRate: 10, total: 200),
            ],
          )),
          throwsA(anything),
        );

        // Sell 30 units in S21 (stock 45 -> 15). Now editing Return 1 down from 25 -> 5 requires -20, only 15 on shelf! MUST BLOCK (no phantom stock!)
        await provider.saveSale(makeSale(
          entryNo: 'S21',
          date: DateTime(2026, 12, 5),
          customerAcc: 'CASH',
          patient: 'Arjun',
          grandTotal: 300.0,
          rcvdAmt: 300.0,
          isPaid: true,
          items: [SaleItem(product: pObj, qty: 30, packin: 10, mrp: 10, sRate: 10, total: 300)],
        ));
        expect(await getBatchStock(db, 'P1', 'PD1'), 15);

        await expectLater(
          () => provider.saveSaleReturn(
            SaleReturnInvoice(
              entryNo: '1',
              date: DateTime(2026, 12, 4),
              customerAcc: 'Credit',
              patient: 'Arjun',
              doctor: 'Dr. Test',
              originalInvoiceNo: 'S20',
              grandTotal: 50.0,
              financialYear: '2026-27',
              items: [SaleItem(product: pObj, qty: 5, packin: 10, mrp: 10, sRate: 10, total: 50)],
            ),
            isEdit: true,
          ),
          throwsA(anything),
        );
        expect(await getBatchStock(db, 'P1', 'PD1'), 15);
        await assertStockBatchLedgerInvariant(db);

        // Delete S20 blocked while Return 1 active -> delete S21 -> delete SRET-1 -> delete S20 -> delete PRET-1 -> delete Purchase 20
        await expectLater(() => provider.deleteSale('S20'), throwsA(anything));
        await provider.deleteSale('S21');
        await provider.deleteSaleReturn('SRET-1');
        await provider.deleteSale('S20');
        await provider.deletePurchaseReturn('PRET-1');
        await provider.deletePurchase('20');
        expect(await getBatchStock(db, 'P1', 'PD1'), 0);
        expect(await getSupplierBalance(db, 'Gamma Dist'), closeTo(0.0, 0.01));
        expect(await getPatientBalance(db, 'Arjun'), closeTo(0.0, 0.01));
        await assertStockBatchLedgerInvariant(db);

        expect(logs.where(containsSqlError), isEmpty);
      } finally {
        debugPrint = origPrint;
      }
    });

    test('Adjustments, WriteOffs, >100-row Payments/CreditNotes & Outbox pending/in_flight updates', () async {
      final List<String> logs = [];
      final origPrint = debugPrint;
      debugPrint = (String? msg, {int? wrapWidth}) {
        if (msg != null) logs.add(msg);
      };

      try {
        final db = await DbHelper.instance.database;
        await seedProductMaster(db, id: 'P1', name: 'Metformin', packing: 10);
        await seedSupplier(db, 'SUP1', 'Delta Sup', balance: 5000.0);
        await seedSupplier(db, 'SUP2', 'Epsilon Sup', balance: 1000.0);
        await seedPatient(db, 'PAT1', 'Sita', balance: 2000.0);
        await seedPatient(db, 'PAT2', 'Gita', balance: 500.0);
        final provider = await bootProvider();

        // Purchase 30 units
        await provider.savePurchase(makePurchase(
          entryNo: '30',
          supplier: 'Delta Sup',
          date: DateTime(2026, 12, 1),
          grandTotal: 300.0,
          paymentStatus: 1,
          paidAmount: 300.0,
          items: [PurchaseItem(id: 'P1', productName: 'Metformin', batch: 'M1', expiry: '12/28', packin: 10, qty: 3, mrp: 20, pRate: 10, sRate: 15, total: 300)],
        ));
        final pObj = provider.products.firstWhere((p) => p.id == 'P1' && p.batch == 'M1');

        // Failed negative adjustment (-50 when only 30 on shelf) must NOT corrupt RAM!
        await expectLater(
          () => provider.saveStockAdjustment(StockAdjustment(
            entryNo: 'ADJ-FAIL',
            date: DateTime(2026, 12, 2),
            items: [StockAdjustmentItem(product: pObj, qty: -50, purchaseRate: 10, total: -500)],
          )),
          throwsA(anything),
        );
        expect(provider.products.firstWhere((p) => p.id == 'P1' && p.batch == 'M1').stock, 30);

        // Positive adjustment (+12 -> 42), edit (+20 -> 50), delete (-20 -> 30)
        await provider.saveStockAdjustment(StockAdjustment(
          entryNo: 'ADJ-1',
          date: DateTime(2026, 12, 2),
          items: [StockAdjustmentItem(product: pObj, qty: 12, purchaseRate: 10, total: 120)],
        ));
        expect(await getBatchStock(db, 'P1', 'M1'), 42);
        await provider.saveStockAdjustment(
          StockAdjustment(
            entryNo: 'ADJ-1',
            date: DateTime(2026, 12, 2),
            items: [StockAdjustmentItem(product: pObj, qty: 20, purchaseRate: 10, total: 200)],
          ),
          isEdit: true,
        );
        expect(await getBatchStock(db, 'P1', 'M1'), 50);
        await provider.deleteStockAdjustment('ADJ-1');
        expect(await getBatchStock(db, 'P1', 'M1'), 30);

        // Write-off 10 -> 20, delete write-off -> 30
        await provider.saveWriteOff(StockWriteOff(
          id: 'WO-1',
          date: DateTime(2026, 12, 2),
          product: pObj,
          quantity: 10,
          reason: 'Damaged',
          lossValue: 100.0,
        ));
        expect(await getBatchStock(db, 'P1', 'M1'), 20);
        await provider.deleteWriteOff('WO-1');
        expect(await getBatchStock(db, 'P1', 'M1'), 30);
        await assertStockBatchLedgerInvariant(db);

        // Seed 105 supplier_payments, patient_payments, supplier_credit_notes directly in DB (beyond 100-item RAM cache)
        for (int i = 0; i < 105; i++) {
          await db.insert('supplier_payments', {
            'id': 'SP_$i',
            'supplier_name': 'Delta Sup',
            'date': DateTime(2026, 11, 1).add(Duration(minutes: i)).toIso8601String(),
            'amount': 10.0,
            'payment_method': 'CASH',
          });
          await db.insert('patient_payments', {
            'id': 'PP_$i',
            'patient_name': 'Sita',
            'date': DateTime(2026, 11, 1).add(Duration(minutes: i)).toIso8601String(),
            'amount': 5.0,
            'payment_method': 'CASH',
          });
          await db.insert('supplier_credit_notes', {
            'id': 'SCN_$i',
            'supplier_name': 'Delta Sup',
            'date': DateTime(2026, 11, 1).add(Duration(minutes: i)).toIso8601String(),
            'amount': 10.0,
          });
        }
        // Reload provider (RAM caches hold only top 100!)
        await provider.loadRecentDocumentsFromDb();

        // Update & delete oldest record SP_0, PP_0, SCN_0 (NOT in RAM!) and even switch supplier/patient name on edit!
        await provider.updateSupplierPayment(SupplierPayment(
          id: 'SP_0',
          supplierName: 'Epsilon Sup',
          date: DateTime(2026, 11, 1),
          amount: 100.0,
        ));
        expect(await getSupplierBalance(db, 'Delta Sup'), closeTo(5010.0, 0.01));
        expect(await getSupplierBalance(db, 'Epsilon Sup'), closeTo(900.0, 0.01));
        await provider.deleteSupplierPayment('SP_0');
        expect(await getSupplierBalance(db, 'Epsilon Sup'), closeTo(1000.0, 0.01));

        await provider.updatePatientPayment(SupplierPayment(
          id: 'PP_0',
          supplierName: 'Gita',
          date: DateTime(2026, 11, 1),
          amount: 50.0,
        ));
        expect(await getPatientBalance(db, 'Sita'), closeTo(2005.0, 0.01));
        expect(await getPatientBalance(db, 'Gita'), closeTo(450.0, 0.01));
        await provider.deletePatientPayment('PP_0');
        expect(await getPatientBalance(db, 'Gita'), closeTo(500.0, 0.01));

        await provider.updateSupplierCreditNote(SupplierCreditNote(
          id: 'SCN_0',
          supplierName: 'Epsilon Sup',
          date: DateTime(2026, 11, 1),
          amount: 75.0,
        ));
        expect(await getSupplierBalance(db, 'Delta Sup'), closeTo(5020.0, 0.01));
        expect(await getSupplierBalance(db, 'Epsilon Sup'), closeTo(925.0, 0.01));
        await provider.deleteSupplierCreditNote('SCN_0');
        expect(await getSupplierBalance(db, 'Epsilon Sup'), closeTo(1000.0, 0.01));

        // Offline StockOutboxService edit while pending & while in_flight
        final idemp = StockOutboxService.generateIdempotencyKey(
          branchId: 'MAIN_STORE',
          terminalId: 'POS-01',
          operationType: 'SALE',
          referenceNo: 'OUT-1',
        );
        await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: 'OUT-1',
          payload: {'grand_total': 100},
          idempotencyKey: idemp,
        );
        await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: 'OUT-1',
          payload: {'grand_total': 250},
          idempotencyKey: idemp,
        );
        var outRows = await db.query('stock_outbox', where: 'reference_no = ?', whereArgs: ['OUT-1']);
        expect(outRows.length, 1);
        expect(jsonDecode(outRows.first['payload'].toString())['grand_total'], 250);

        await db.update('stock_outbox', {'status': 'in_flight'}, where: 'id = ?', whereArgs: [outRows.first['id']]);
        await StockOutboxService.instance.queueOperation(
          operationType: 'SALE',
          referenceNo: 'OUT-1',
          payload: {'grand_total': 350},
          idempotencyKey: idemp,
        );
        outRows = await db.query('stock_outbox', where: 'reference_no = ?', whereArgs: ['OUT-1'], orderBy: 'created_at ASC');
        expect(outRows.length, 2);
        expect(jsonDecode(outRows.last['payload'].toString())['grand_total'], 350);

        expect(logs.where(containsSqlError), isEmpty);
      } finally {
        debugPrint = origPrint;
      }
    });

    test('Deterministic seeded fuzzing across 45 randomized mutations preserves all SQLite invariants', () async {
      final List<String> logs = [];
      final origPrint = debugPrint;
      debugPrint = (String? msg, {int? wrapWidth}) {
        if (msg != null) logs.add(msg);
      };

      try {
        final db = await DbHelper.instance.database;
        const products = ['FP1', 'FP2', 'FP3'];
        const batches = ['FB1', 'FB2'];
        const suppliers = ['FuzSupA', 'FuzSupB'];
        const patients = ['FuzPatA', 'FuzPatB'];

        for (final pid in products) {
          await seedProductMaster(db, id: pid, name: 'FuzzMed_$pid', packing: 10);
        }
        for (int i = 0; i < suppliers.length; i++) {
          await seedSupplier(db, 'FS_$i', suppliers[i]);
        }
        for (int i = 0; i < patients.length; i++) {
          await seedPatient(db, 'FP_$i', patients[i]);
        }

        final provider = await bootProvider();
        final rng = Random(20261206);

        // Shadow ground-truth state
        final Map<String, int> shadowStock = {};
        final Map<String, double> shadowSupBal = {for (final s in suppliers) s: 0.0};
        final Map<String, double> shadowPatBal = {for (final p in patients) p: 0.0};

        final List<_TrackedPurchase> activePurchases = [];
        final List<_TrackedSale> activeSales = [];
        final List<_TrackedAdj> activeAdjs = [];
        final List<_TrackedWriteOff> activeWOs = [];
        int seq = 1;

        for (int step = 0; step < 45; step++) {
          final op = rng.nextInt(9);
          final pid = products[rng.nextInt(products.length)];
          final batch = batches[rng.nextInt(batches.length)];
          final key = '$pid|$batch';
          final sup = suppliers[rng.nextInt(suppliers.length)];
          final pat = patients[rng.nextInt(patients.length)];
          final curStock = shadowStock[key] ?? 0;

          if (op <= 1 || activePurchases.isEmpty) {
            // Purchase (credit or partial)
            final qty = 2 + rng.nextInt(5);
            final fQty = rng.nextInt(2);
            final total = qty * 100.0;
            final isPaid = rng.nextBool();
            final paid = isPaid ? total : (rng.nextInt(3) * 50.0).clamp(0.0, total);
            final entryNo = '${1000 + seq++}';
            await provider.savePurchase(makePurchase(
              entryNo: entryNo,
              supplier: sup,
              date: DateTime(2026, 12, 1).add(Duration(hours: step)),
              grandTotal: total,
              paymentStatus: isPaid ? 1 : 0,
              paidAmount: paid,
              items: [PurchaseItem(id: pid, productName: 'FuzzMed_$pid', batch: batch, expiry: '12/28', packin: 10, qty: qty, fQty: fQty, mrp: 150, pRate: 100, sRate: 120, total: total)],
            ));
            final added = (qty + fQty) * 10;
            shadowStock[key] = curStock + added;
            final unpaid = isPaid ? 0.0 : (total - paid);
            shadowSupBal[sup] = shadowSupBal[sup]! + unpaid;
            activePurchases.add(_TrackedPurchase(entryNo, sup, pid, batch, qty, fQty, added, total, isPaid ? 1 : 0, paid));
          } else if (op == 2 && activePurchases.isNotEmpty) {
            // Edit a purchase (sometimes validly up, sometimes possibly invalidly down to verify clean rollback)
            final tp = activePurchases[rng.nextInt(activePurchases.length)];
            final newQty = 1 + rng.nextInt(6);
            final newAdded = (newQty + tp.fQty) * 10;
            final delta = newAdded - tp.looseUnits;
            final newTotal = newQty * 100.0;
            final newPaid = tp.payStatus == 1 ? newTotal : tp.paidAmount.clamp(0.0, newTotal);
            final tKey = '${tp.pid}|${tp.batch}';
            try {
              await provider.savePurchase(
                makePurchase(
                  entryNo: tp.entryNo,
                  supplier: tp.supplier,
                  date: DateTime(2026, 12, 1),
                  grandTotal: newTotal,
                  paymentStatus: tp.payStatus,
                  paidAmount: newPaid,
                  items: [PurchaseItem(id: tp.pid, productName: 'FuzzMed_${tp.pid}', batch: tp.batch, expiry: '12/28', packin: 10, qty: newQty, fQty: tp.fQty, mrp: 150, pRate: 100, sRate: 120, total: newTotal)],
                ),
                isEditMode: true,
              );
              shadowStock[tKey] = (shadowStock[tKey] ?? 0) + delta;
              final oldUnpaid = tp.payStatus == 1 ? 0.0 : (tp.total - tp.paidAmount);
              final newUnpaid = tp.payStatus == 1 ? 0.0 : (newTotal - newPaid);
              shadowSupBal[tp.supplier] = shadowSupBal[tp.supplier]! - oldUnpaid + newUnpaid;
              tp.qty = newQty;
              tp.looseUnits = newAdded;
              tp.total = newTotal;
              tp.paidAmount = newPaid;
            } catch (_) {
              // Blocked cleanly when stock already consumed
            }
          } else if (op == 3) {
            // Sale (sometimes attempting oversell to test clean failure!)
            final want = 5 + rng.nextInt(30);
            final total = want * 12.0;
            final isPaid = rng.nextBool();
            final acc = isPaid ? (rng.nextBool() ? 'UPI' : 'CASH') : 'Credit';
            final rcvd = isPaid ? total : (rng.nextInt(3) * 20.0).clamp(0.0, total);
            final entryNo = 'FS${1000 + seq++}';
            final prod = Product(id: pid, name: 'FuzzMed_$pid', batch: batch, expiry: '12/28', packSize: 10, stock: curStock, purchaseRate: 10, salePrice: 12, mrp: 15);
            try {
              await provider.saveSale(makeSale(
                entryNo: entryNo,
                date: DateTime(2026, 12, 2).add(Duration(hours: step)),
                customerAcc: acc,
                patient: pat,
                grandTotal: total,
                rcvdAmt: rcvd,
                isPaid: isPaid,
                items: [SaleItem(product: prod, qty: want, packin: 10, mrp: 15, sRate: 12, total: total)],
              ));
              shadowStock[key] = curStock - want;
              final unpaid = isPaid ? 0.0 : (total - rcvd);
              shadowPatBal[pat] = shadowPatBal[pat]! + unpaid;
              activeSales.add(_TrackedSale(entryNo, pat, acc, isPaid, pid, batch, want, total, rcvd));
            } catch (_) {
              // Stock shortage cleanly rolled back
            }
          } else if (op == 4 && activeSales.isNotEmpty) {
            // Partial Sales Return on an active sale
            final ts = activeSales.last;
            if (ts.returned + 2 <= ts.qty) {
              const retQty = 2;
              const retAmt = retQty * 12.0;
              final prod = Product(id: ts.pid, name: 'FuzzMed_${ts.pid}', batch: ts.batch, expiry: '12/28', packSize: 10, stock: 0, purchaseRate: 10, salePrice: 12, mrp: 15);
              await provider.saveSaleReturn(SaleReturnInvoice(
                entryNo: '${2000 + seq++}',
                date: DateTime(2026, 12, 3),
                customerAcc: ts.acc,
                patient: ts.patient,
                doctor: 'Dr. Test',
                originalInvoiceNo: ts.entryNo,
                grandTotal: retAmt,
                financialYear: '2026-27',
                items: [SaleItem(product: prod, qty: retQty, packin: 10, mrp: 15, sRate: 12, total: retAmt)],
              ));
              final sKey = '${ts.pid}|${ts.batch}';
              shadowStock[sKey] = (shadowStock[sKey] ?? 0) + retQty;
              shadowPatBal[ts.patient] = shadowPatBal[ts.patient]! - retAmt;
              ts.returned += retQty;
            }
          } else if (op == 5 && curStock > 0) {
            // Adjustment (+ or -)
            final delta = rng.nextBool() ? 5 : -min(3, curStock);
            final adjNo = 'FADJ_${seq++}';
            final prod = Product(id: pid, name: 'FuzzMed_$pid', batch: batch, expiry: '12/28', packSize: 10, stock: curStock, purchaseRate: 10, salePrice: 12, mrp: 15);
            await provider.saveStockAdjustment(StockAdjustment(
              entryNo: adjNo,
              date: DateTime(2026, 12, 2),
              items: [StockAdjustmentItem(product: prod, qty: delta, purchaseRate: 10, total: delta * 10.0)],
            ));
            shadowStock[key] = curStock + delta;
            activeAdjs.add(_TrackedAdj(adjNo, pid, batch, delta));
          } else if (op == 6 && curStock >= 4) {
            // Write-off
            final woId = 'FWO_${seq++}';
            final prod = Product(id: pid, name: 'FuzzMed_$pid', batch: batch, expiry: '12/28', packSize: 10, stock: curStock, purchaseRate: 10, salePrice: 12, mrp: 15);
            await provider.saveWriteOff(StockWriteOff(
              id: woId,
              date: DateTime(2026, 12, 2),
              product: prod,
              quantity: 4,
              reason: 'Expired',
              lossValue: 40.0,
            ));
            shadowStock[key] = curStock - 4;
            activeWOs.add(_TrackedWriteOff(woId, pid, batch, 4));
          } else if (op == 7 && activeAdjs.isNotEmpty) {
            final ta = activeAdjs.removeLast();
            final tKey = '${ta.pid}|${ta.batch}';
            try {
              await provider.deleteStockAdjustment(ta.entryNo);
              shadowStock[tKey] = (shadowStock[tKey] ?? 0) - ta.delta;
            } catch (_) {
              activeAdjs.add(ta);
            }
          } else if (op == 8) {
            // Payment / Credit Note cycle
            final spId = 'FSP_${seq++}';
            await provider.addSupplierPayment(SupplierPayment(id: spId, supplierName: sup, date: DateTime(2026, 12, 2), amount: 25.0));
            shadowSupBal[sup] = shadowSupBal[sup]! - 25.0;
            await provider.updateSupplierPayment(SupplierPayment(id: spId, supplierName: sup, date: DateTime(2026, 12, 2), amount: 40.0));
            shadowSupBal[sup] = shadowSupBal[sup]! - 15.0;
            await provider.deleteSupplierPayment(spId);
            shadowSupBal[sup] = shadowSupBal[sup]! + 40.0;

            final ppId = 'FPP_${seq++}';
            await provider.addPatientPayment(SupplierPayment(id: ppId, supplierName: pat, date: DateTime(2026, 12, 2), amount: 30.0));
            shadowPatBal[pat] = shadowPatBal[pat]! - 30.0;
            await provider.deletePatientPayment(ppId);
            shadowPatBal[pat] = shadowPatBal[pat]! + 30.0;

            if (activeWOs.isNotEmpty) {
              final two = activeWOs.removeLast();
              await provider.deleteWriteOff(two.id);
              final wKey = '${two.pid}|${two.batch}';
              shadowStock[wKey] = (shadowStock[wKey] ?? 0) + two.qty;
            }
          }

          // Check ALL invariants after EVERY single step
          await assertStockBatchLedgerInvariant(db);
          for (final entry in shadowStock.entries) {
            final parts = entry.key.split('|');
            expect(
              await getBatchStock(db, parts[0], parts[1]),
              entry.value,
              reason: 'Step $step stock drift on ${entry.key}',
            );
          }
          for (final s in suppliers) {
            expect(
              await getSupplierBalance(db, s),
              closeTo(shadowSupBal[s]!, 0.02),
              reason: 'Step $step supplier balance drift on $s',
            );
          }
          for (final p in patients) {
            expect(
              await getPatientBalance(db, p),
              closeTo(shadowPatBal[p]!, 0.02),
              reason: 'Step $step patient balance drift on $p',
            );
          }
        }

        expect(logs.where(containsSqlError), isEmpty);
      } finally {
        debugPrint = origPrint;
      }
    });
  });
}

class _TrackedPurchase {
  final String entryNo;
  final String supplier;
  final String pid;
  final String batch;
  int qty;
  final int fQty;
  int looseUnits;
  double total;
  final int payStatus;
  double paidAmount;

  _TrackedPurchase(
    this.entryNo,
    this.supplier,
    this.pid,
    this.batch,
    this.qty,
    this.fQty,
    this.looseUnits,
    this.total,
    this.payStatus,
    this.paidAmount,
  );
}

class _TrackedSale {
  final String entryNo;
  final String patient;
  final String acc;
  final bool isPaid;
  final String pid;
  final String batch;
  final int qty;
  final double total;
  final double rcvdAmt;
  int returned = 0;

  _TrackedSale(
    this.entryNo,
    this.patient,
    this.acc,
    this.isPaid,
    this.pid,
    this.batch,
    this.qty,
    this.total,
    this.rcvdAmt,
  );
}

class _TrackedAdj {
  final String entryNo;
  final String pid;
  final String batch;
  final int delta;

  _TrackedAdj(this.entryNo, this.pid, this.batch, this.delta);
}

class _TrackedWriteOff {
  final String id;
  final String pid;
  final String batch;
  final int qty;

  _TrackedWriteOff(this.id, this.pid, this.batch, this.qty);
}
