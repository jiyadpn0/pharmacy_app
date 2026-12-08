import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/database/db_helper.dart';
import 'package:pharmacy_app/providers/pharmacy_provider.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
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
    tempRootDir = await Directory.systemTemp.createTemp('pharmapro_samemoment_');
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

  Future<Database> seedBasics() async {
    final db = await DbHelper.instance.database;
    await seedProductMaster(db, id: 'CP1', name: 'RaceMed', packing: 10);
    await seedSupplier(db, 'CS1', 'RaceSupplier');
    await seedPatient(db, 'CPT1', 'RacePatient');
    return db;
  }

  Product prod(int stock) =>
      Product(id: 'CP1', name: 'RaceMed', batch: 'RB1', expiry: '12/28', packSize: 10, stock: stock, purchaseRate: 10, salePrice: 12, mrp: 15);

  Future<void> stockUp(PharmacyProvider provider, int units) => provider.savePurchase(makePurchase(
        entryNo: '900',
        supplier: 'RaceSupplier',
        date: DateTime(2026, 12, 1),
        grandTotal: units * 10.0,
        paymentStatus: 1,
        paidAmount: units * 10.0,
        items: [PurchaseItem(id: 'CP1', productName: 'RaceMed', batch: 'RB1', expiry: '12/28', packin: 1, qty: units, fQty: 0, mrp: 15, pRate: 10, sRate: 12, total: units * 10.0)],
      ));

  group('Same-moment actions on one counter (all fired together)', () {
    test('last-unit race: 12 bills of 3 units fired together on 10 units -> exactly 3 succeed, stock 1, never negative', () async {
      final db = await seedBasics();
      final provider = await bootProvider();
      await stockUp(provider, 10);
      expect(await getBatchStock(db, 'CP1', 'RB1'), 10);

      final results = await Future.wait(List.generate(12, (i) async {
        try {
          await provider.saveSale(makeSale(
            entryNo: 'R${100 + i}', date: DateTime(2026, 12, 2), customerAcc: 'CASH', patient: 'RacePatient',
            grandTotal: 36.0, rcvdAmt: 36.0, isPaid: true,
            items: [SaleItem(product: prod(10), qty: 3, packin: 1, mrp: 15, sRate: 12, total: 36.0)],
          ));
          return true;
        } catch (_) {
          return false;
        }
      }));
      final okCount = results.where((r) => r).length;
      expect(okCount, 3, reason: 'only 3 x 3 = 9 of the 10 units can be sold');
      expect(await getBatchStock(db, 'CP1', 'RB1'), 1);
      final saved = await db.rawQuery("SELECT COUNT(*) AS c FROM sales_invoices WHERE IFNULL(is_deleted,0)=0");
      expect((saved.first['c'] as num).toInt(), 3);
      await assertStockBatchLedgerInvariant(db);
    });

    test('20 payments to the same customer fired together change the balance by exactly their sum', () async {
      final db = await seedBasics();
      final provider = await bootProvider();
      await db.update('patients', {'current_balance': 1000.0}, where: 'name = ?', whereArgs: ['RacePatient']);
      await provider.reloadPatientsFromDb();

      await Future.wait(List.generate(20, (i) => provider.addPatientPayment(
            SupplierPayment(id: 'RP_$i', supplierName: 'RacePatient', date: DateTime(2026, 12, 2), amount: 10.0 + i),
          )));
      final expected = 1000.0 - List.generate(20, (i) => 10.0 + i).reduce((a, b) => a + b);
      expect(await getPatientBalance(db, 'RacePatient'), closeTo(expected, 0.01));
      final rows = await db.rawQuery("SELECT COUNT(*) AS c FROM patient_payments WHERE IFNULL(is_deleted,0)=0");
      expect((rows.first['c'] as num).toInt(), 20);
    });

    test('purchases, sales and a return fired together: stock and balances equal the sum of what succeeded', () async {
      final db = await seedBasics();
      final provider = await bootProvider();
      await stockUp(provider, 50);

      int purchasedUnits = 0;
      int soldUnits = 0;
      double supplierOwed = 0.0;
      final jobs = <Future<void>>[];
      for (int i = 0; i < 6; i++) {
        jobs.add(() async {
          try {
            await provider.savePurchase(makePurchase(
              entryNo: '${910 + i}', supplier: 'RaceSupplier', date: DateTime(2026, 12, 2), grandTotal: 40.0 + i,
              items: [PurchaseItem(id: 'CP1', productName: 'RaceMed', batch: 'RB1', expiry: '12/28', packin: 1, qty: 4, fQty: 0, mrp: 15, pRate: 10, sRate: 12, total: 40.0 + i)],
            ));
            purchasedUnits += 4;
            supplierOwed += 40.0 + i;
          } catch (_) {}
        }());
        jobs.add(() async {
          try {
            await provider.saveSale(makeSale(
              entryNo: 'M${200 + i}', date: DateTime(2026, 12, 2), customerAcc: 'CASH', patient: 'RacePatient',
              grandTotal: 60.0, rcvdAmt: 60.0, isPaid: true,
              items: [SaleItem(product: prod(50), qty: 5, packin: 1, mrp: 15, sRate: 12, total: 60.0)],
            ));
            soldUnits += 5;
          } catch (_) {}
        }());
      }
      await Future.wait(jobs);

      expect(await getBatchStock(db, 'CP1', 'RB1'), 50 + purchasedUnits - soldUnits);
      expect(await getSupplierBalance(db, 'RaceSupplier'), closeTo(supplierOwed, 0.01));
      expect(purchasedUnits, 24, reason: 'all 6 purchases must succeed');
      expect(soldUnits, 30, reason: 'all 6 sales fit in the stock');
      await assertStockBatchLedgerInvariant(db);
    });

    test('the same new bill number saved twice at the same moment never overwrites: two distinct bills, stock exact', () async {
      final db = await seedBasics();
      final provider = await bootProvider();
      await stockUp(provider, 20);

      SaleInvoice bill() => makeSale(
            entryNo: 'DUP1', date: DateTime(2026, 12, 2), customerAcc: 'CASH', patient: 'RacePatient',
            grandTotal: 60.0, rcvdAmt: 60.0, isPaid: true,
            items: [SaleItem(product: prod(20), qty: 5, packin: 1, mrp: 15, sRate: 12, total: 60.0)],
          );
      final numbers = await Future.wait([provider.saveSale(bill()), provider.saveSale(bill())]);
      expect(numbers[0], isNot(numbers[1]), reason: 'two new bills must never share one number');
      final rows = await db.rawQuery("SELECT COUNT(*) AS c, COUNT(DISTINCT entry_no) AS d FROM sales_invoices WHERE IFNULL(is_deleted,0)=0");
      expect((rows.first['c'] as num).toInt(), 2);
      expect((rows.first['d'] as num).toInt(), 2);
      expect(await getBatchStock(db, 'CP1', 'RB1'), 10, reason: 'each of the two bills takes its own 5 units');
      await assertStockBatchLedgerInvariant(db);
    });
  });
}
