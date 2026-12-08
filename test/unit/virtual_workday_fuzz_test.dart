import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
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
    tempRootDir = await Directory.systemTemp.createTemp('pharmapro_workday_');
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

  /// Document totals must equal their lines (the fuzz uses one line per document).
  Future<void> assertDocumentTotals(Database db, {required String where}) async {
    final sales = await db.rawQuery('''
      SELECT si.entry_no AS no, si.grand_total AS gt, COALESCE(SUM(it.total), 0) AS lines
      FROM sales_invoices si LEFT JOIN sales_items it ON it.invoice_no = si.entry_no
      WHERE IFNULL(si.is_deleted, 0) = 0
      GROUP BY si.entry_no, si.grand_total
    ''');
    for (final r in sales) {
      expect((r['gt'] as num).toDouble(), closeTo((r['lines'] as num).toDouble(), 0.02),
          reason: '$where: sale ${r['no']} total differs from its lines');
    }
    final purchases = await db.rawQuery('''
      SELECT pe.entry_no AS no, pe.grand_total AS gt, COALESCE(SUM(it.total), 0) AS lines
      FROM purchase_entries pe LEFT JOIN purchase_items it ON it.entry_no = pe.entry_no
      WHERE IFNULL(pe.is_deleted, 0) = 0
      GROUP BY pe.entry_no, pe.grand_total
    ''');
    for (final r in purchases) {
      expect((r['gt'] as num).toDouble(), closeTo((r['lines'] as num).toDouble(), 0.02),
          reason: '$where: purchase ${r['no']} total differs from its lines');
    }
  }

  // Virtual workday: many random add / edit / delete / return operations against a shadow model.
  // Every operation that the model says must be refused (not enough stock, return still active...)
  // has to be refused; every other one has to succeed and move stock and balances exactly.
  // Failures print the seed and the step so they can be replayed.
  const seeds = <int>[20261206, 7, 99, 424242, 31337];
  final Map<String, int> cov = {};
  void hit(String k) => cov.update(k, (v) => v + 1, ifAbsent: () => 1);
  const steps = 160;

  for (final seed in seeds) {
    test('Virtual workday seed $seed ($steps operations) keeps stock, balances and totals exact', () async {
      final List<String> logs = [];
      final origPrint = debugPrint;
      debugPrint = (String? msg, {int? wrapWidth}) {
        if (msg != null) logs.add(msg);
      };

      try {
        final db = await DbHelper.instance.database;
        const products = ['WP1', 'WP2', 'WP3'];
        const batches = ['WB1', 'WB2'];
        const suppliers = ['WorkSupA', 'WorkSupB'];
        const patients = ['WorkPatA', 'WorkPatB'];
        for (final pid in products) {
          await seedProductMaster(db, id: pid, name: 'WorkMed_$pid', packing: 10);
        }
        for (int i = 0; i < suppliers.length; i++) {
          await seedSupplier(db, 'WS_$i', suppliers[i]);
        }
        for (int i = 0; i < patients.length; i++) {
          await seedPatient(db, 'WP_$i', patients[i]);
        }
        final provider = await bootProvider();
        final rng = Random(seed);

        final Map<String, int> shadowStock = {};
        final Map<String, double> shadowSupBal = {for (final s in suppliers) s: 0.0};
        final Map<String, double> shadowPatBal = {for (final p in patients) p: 0.0};
        final List<_WPurchase> purchases = [];
        final List<_WSale> sales = [];
        final List<_WReturn> returns = [];
        int seq = 1;
        String last = 'start';

        Product prodOf(String pid, String batch, int stock) =>
            Product(id: pid, name: 'WorkMed_$pid', batch: batch, expiry: '12/28', packSize: 10, stock: stock, purchaseRate: 10, salePrice: 12, mrp: 15);

        for (int step = 0; step < steps; step++) {
          final op = rng.nextInt(10);
          final pid = products[rng.nextInt(products.length)];
          final batch = batches[rng.nextInt(batches.length)];
          final key = '$pid|$batch';
          final sup = suppliers[rng.nextInt(suppliers.length)];
          final pat = patients[rng.nextInt(patients.length)];
          final cur = shadowStock[key] ?? 0;

          if (op <= 2 || purchases.isEmpty) {
            // purchase (credit / partly paid / paid)
            final qty = 2 + rng.nextInt(6);
            final fQty = rng.nextInt(3);
            final total = qty * 100.0;
            final isPaid = rng.nextBool();
            final paid = isPaid ? total : (rng.nextInt(3) * 50.0).clamp(0.0, total);
            final no = '${1000 + seq++}';
            last = 'purchase $no $key qty=$qty+$fQty';
            await provider.savePurchase(makePurchase(
              entryNo: no, supplier: sup, date: DateTime(2026, 12, 1).add(Duration(hours: step)),
              grandTotal: total, paymentStatus: isPaid ? 1 : 0, paidAmount: paid,
              items: [PurchaseItem(id: pid, productName: 'WorkMed_$pid', batch: batch, expiry: '12/28', packin: 10, qty: qty, fQty: fQty, mrp: 150, pRate: 100, sRate: 120, total: total)],
            ));
            final added = (qty + fQty) * 10;
            shadowStock[key] = cur + added;
            shadowSupBal[sup] = shadowSupBal[sup]! + (isPaid ? 0.0 : total - paid);
            purchases.add(_WPurchase(no, sup, pid, batch, qty, fQty, added, total, isPaid ? 1 : 0, paid));
          } else if (op == 3) {
            // purchase edit: refused when it would take more stock away than is on the shelf
            final tp = purchases[rng.nextInt(purchases.length)];
            final newQty = 1 + rng.nextInt(4);
            final newAdded = (newQty + tp.fQty) * 10;
            final delta = newAdded - tp.units;
            final tKey = '${tp.pid}|${tp.batch}';
            final mustRefuse = (shadowStock[tKey] ?? 0) + delta < 0;
            final newTotal = newQty * 100.0;
            final newPaid = tp.payStatus == 1 ? newTotal : tp.paid.clamp(0.0, newTotal);
            last = 'purchase edit ${tp.no} qty ${tp.qty}->$newQty';
            bool ok = true;
            try {
              await provider.savePurchase(
                makePurchase(entryNo: tp.no, supplier: tp.supplier, date: DateTime(2026, 12, 1), grandTotal: newTotal,
                    paymentStatus: tp.payStatus, paidAmount: newPaid,
                    items: [PurchaseItem(id: tp.pid, productName: 'WorkMed_${tp.pid}', batch: tp.batch, expiry: '12/28', packin: 10, qty: newQty, fQty: tp.fQty, mrp: 150, pRate: 100, sRate: 120, total: newTotal)]),
                isEditMode: true,
              );
            } catch (_) {
              ok = false;
            }
            hit('purchase edit ${ok ? 'done' : 'refused'}');
            expect(ok, !mustRefuse, reason: 'seed $seed step $step ($last): edit should have ${mustRefuse ? 'been refused' : 'worked'}');
            if (ok) {
              shadowStock[tKey] = (shadowStock[tKey] ?? 0) + delta;
              final oldUnpaid = tp.payStatus == 1 ? 0.0 : tp.total - tp.paid;
              final newUnpaid = tp.payStatus == 1 ? 0.0 : newTotal - newPaid;
              shadowSupBal[tp.supplier] = shadowSupBal[tp.supplier]! - oldUnpaid + newUnpaid;
              tp.qty = newQty; tp.units = newAdded; tp.total = newTotal; tp.paid = newPaid;
            }
          } else if (op == 4) {
            // sale (sometimes more than is on the shelf: must be refused)
            final want = 3 + rng.nextInt(30);
            final total = want * 12.0;
            final isPaid = rng.nextBool();
            final acc = isPaid ? (rng.nextBool() ? 'UPI' : 'CASH') : 'Credit';
            final rcvd = isPaid ? total : (rng.nextInt(3) * 20.0).clamp(0.0, total);
            final no = 'WS${1000 + seq++}';
            final mustRefuse = want > cur;
            last = 'sale $no $key qty=$want (stock $cur)';
            bool ok = true;
            try {
              await provider.saveSale(makeSale(entryNo: no, date: DateTime(2026, 12, 2).add(Duration(hours: step)),
                  customerAcc: acc, patient: pat, grandTotal: total, rcvdAmt: rcvd, isPaid: isPaid,
                  items: [SaleItem(product: prodOf(pid, batch, cur), qty: want, packin: 10, mrp: 15, sRate: 12, total: total)]));
            } catch (_) {
              ok = false;
            }
            hit('sale ${ok ? 'done' : 'refused'}');
            expect(ok, !mustRefuse, reason: 'seed $seed step $step ($last): sale should have ${mustRefuse ? 'been refused' : 'worked'}');
            if (ok) {
              shadowStock[key] = cur - want;
              shadowPatBal[pat] = shadowPatBal[pat]! + (isPaid ? 0.0 : total - rcvd);
              sales.add(_WSale(no, pat, acc, isPaid, pid, batch, want, total, rcvd));
            }
          } else if (op == 5 && sales.isNotEmpty) {
            // sale edit (only sales without returns; quantity up or down)
            final ts = sales[rng.nextInt(sales.length)];
            if (ts.returned == 0) {
              final sKey = '${ts.pid}|${ts.batch}';
              final newQty = 1 + rng.nextInt(30);
              final newTotal = newQty * 12.0;
              final newRcvd = ts.isPaid ? newTotal : ts.rcvd.clamp(0.0, newTotal);
              final avail = (shadowStock[sKey] ?? 0) + ts.qty;
              final mustRefuse = newQty > avail;
              last = 'sale edit ${ts.no} qty ${ts.qty}->$newQty (avail $avail)';
              bool ok = true;
              try {
                await provider.saveSale(
                  makeSale(entryNo: ts.no, date: DateTime(2026, 12, 2), customerAcc: ts.acc, patient: ts.patient,
                      grandTotal: newTotal, rcvdAmt: newRcvd, isPaid: ts.isPaid,
                      items: [SaleItem(product: prodOf(ts.pid, ts.batch, avail), qty: newQty, packin: 10, mrp: 15, sRate: 12, total: newTotal)]),
                  isEditMode: true,
                );
              } catch (_) {
                ok = false;
              }
              hit('sale edit ${ok ? 'done' : 'refused'}');
            expect(ok, !mustRefuse, reason: 'seed $seed step $step ($last): sale edit should have ${mustRefuse ? 'been refused' : 'worked'}');
              if (ok) {
                shadowStock[sKey] = avail - newQty;
                final oldUnpaid = ts.isPaid ? 0.0 : ts.total - ts.rcvd;
                final newUnpaid = ts.isPaid ? 0.0 : newTotal - newRcvd;
                shadowPatBal[ts.patient] = shadowPatBal[ts.patient]! - oldUnpaid + newUnpaid;
                ts.qty = newQty; ts.total = newTotal; ts.rcvd = newRcvd;
              }
            }
          } else if (op == 6 && sales.isNotEmpty) {
            // sale delete: refused while a return on it is active
            final ts = sales[rng.nextInt(sales.length)];
            final mustRefuse = ts.returned > 0;
            last = 'sale delete ${ts.no} (returned ${ts.returned})';
            bool ok = true;
            try {
              await provider.deleteSale(ts.no);
            } catch (_) {
              ok = false;
            }
            hit('sale delete ${ok ? 'done' : 'refused'}');
            expect(ok, !mustRefuse, reason: 'seed $seed step $step ($last): sale delete should have ${mustRefuse ? 'been refused' : 'worked'}');
            if (ok) {
              final sKey = '${ts.pid}|${ts.batch}';
              shadowStock[sKey] = (shadowStock[sKey] ?? 0) + ts.qty;
              shadowPatBal[ts.patient] = shadowPatBal[ts.patient]! - (ts.isPaid ? 0.0 : ts.total - ts.rcvd);
              sales.remove(ts);
            }
          } else if (op == 7 && sales.isNotEmpty) {
            // partial sales return, or delete of an earlier return
            if (returns.isNotEmpty && rng.nextBool()) {
              final tr = returns[rng.nextInt(returns.length)];
              final rKey = '${tr.sale.pid}|${tr.sale.batch}';
              final mustRefuse = (shadowStock[rKey] ?? 0) < tr.qty;
              last = 'return delete ${tr.no}';
              bool ok = true;
              try {
                await provider.deleteSaleReturn(tr.no);
              } catch (_) {
                ok = false;
              }
              hit('return delete ${ok ? 'done' : 'refused'}');
            expect(ok, !mustRefuse, reason: 'seed $seed step $step ($last): return delete should have ${mustRefuse ? 'been refused' : 'worked'}');
              if (ok) {
                shadowStock[rKey] = (shadowStock[rKey] ?? 0) - tr.qty;
                shadowPatBal[tr.sale.patient] = shadowPatBal[tr.sale.patient]! + tr.amount;
                tr.sale.returned -= tr.qty;
                returns.remove(tr);
              }
            } else {
              final ts = sales[rng.nextInt(sales.length)];
              const retQty = 2;
              if (ts.returned + retQty <= ts.qty) {
                const amt = retQty * 12.0;
                last = 'return of sale ${ts.no}';
                final no = await provider.saveSaleReturn(SaleReturnInvoice(
                  entryNo: '${2000 + seq++}', date: DateTime(2026, 12, 3), customerAcc: ts.acc, patient: ts.patient,
                  doctor: 'Dr. Test', originalInvoiceNo: ts.no, grandTotal: amt, financialYear: '2026-27',
                  items: [SaleItem(product: prodOf(ts.pid, ts.batch, 0), qty: retQty, packin: 10, mrp: 15, sRate: 12, total: amt)],
                ));
                final sKey = '${ts.pid}|${ts.batch}';
                shadowStock[sKey] = (shadowStock[sKey] ?? 0) + retQty;
                shadowPatBal[ts.patient] = shadowPatBal[ts.patient]! - amt;
                ts.returned += retQty;
                returns.add(_WReturn(no, ts, retQty, amt));
              }
            }
          } else if (op == 8 && purchases.isNotEmpty) {
            // purchase delete: refused when its stock was already used
            final tp = purchases[rng.nextInt(purchases.length)];
            final tKey = '${tp.pid}|${tp.batch}';
            final mustRefuse = (shadowStock[tKey] ?? 0) < tp.units;
            last = 'purchase delete ${tp.no} (units ${tp.units}, shelf ${shadowStock[tKey] ?? 0})';
            bool ok = true;
            try {
              await provider.deletePurchase(tp.no);
            } catch (_) {
              ok = false;
            }
            hit('purchase delete ${ok ? 'done' : 'refused'}');
            expect(ok, !mustRefuse, reason: 'seed $seed step $step ($last): purchase delete should have ${mustRefuse ? 'been refused' : 'worked'}');
            if (ok) {
              shadowStock[tKey] = (shadowStock[tKey] ?? 0) - tp.units;
              shadowSupBal[tp.supplier] = shadowSupBal[tp.supplier]! - (tp.payStatus == 1 ? 0.0 : tp.total - tp.paid);
              purchases.remove(tp);
            }
          } else if (op == 9) {
            // supplier + customer payment cycle (add, edit, delete)
            final id = 'WSP_${seq++}';
            last = 'payments $id';
            await provider.addSupplierPayment(SupplierPayment(id: id, supplierName: sup, date: DateTime(2026, 12, 2), amount: 25.0));
            await provider.updateSupplierPayment(SupplierPayment(id: id, supplierName: sup, date: DateTime(2026, 12, 2), amount: 40.5));
            shadowSupBal[sup] = shadowSupBal[sup]! - 40.5;
            if (rng.nextBool()) {
              await provider.deleteSupplierPayment(id);
              shadowSupBal[sup] = shadowSupBal[sup]! + 40.5;
            }
            final pid2 = 'WPP_${seq++}';
            await provider.addPatientPayment(SupplierPayment(id: pid2, supplierName: pat, date: DateTime(2026, 12, 2), amount: 30.25));
            shadowPatBal[pat] = shadowPatBal[pat]! - 30.25;
            if (rng.nextBool()) {
              await provider.deletePatientPayment(pid2);
              shadowPatBal[pat] = shadowPatBal[pat]! + 30.25;
            }
          }

          if (last.startsWith('purchase ') && !last.startsWith('purchase edit') && !last.startsWith('purchase delete')) hit('purchase added');
          if (last.startsWith('payments')) hit('payment cycle');
          if (last.startsWith('return of sale')) hit('sales return added');
          final where = 'seed $seed step $step after: $last';
          await assertStockBatchLedgerInvariant(db);
          for (final e in shadowStock.entries) {
            final p = e.key.split('|');
            expect(await getBatchStock(db, p[0], p[1]), e.value, reason: '$where stock drift on ${e.key}');
          }
          for (final s in suppliers) {
            expect(await getSupplierBalance(db, s), closeTo(shadowSupBal[s]!, 0.02), reason: '$where supplier balance drift on $s');
          }
          for (final p in patients) {
            expect(await getPatientBalance(db, p), closeTo(shadowPatBal[p]!, 0.02), reason: '$where patient balance drift on $p');
          }
          await assertDocumentTotals(db, where: where);
        }

        expect(logs.where(containsSqlError), isEmpty, reason: 'seed $seed produced SQL errors');
      } finally {
        debugPrint = origPrint;
      }
    });
  }

  test('the workday really exercised every kind of operation, including refusals', () {
    for (final k in ['purchase added', 'purchase edit done', 'purchase edit refused', 'sale done', 'sale refused', 'sale edit done', 'sale delete done', 'purchase delete done', 'purchase delete refused', 'return delete done', 'sales return added', 'payment cycle']) {
      expect(cov[k] ?? 0, greaterThan(0), reason: 'never exercised: $k (counts: $cov)');
    }
    debugPrint('WORKDAY COVERAGE: $cov');
  });
}

class _WPurchase {
  final String no, supplier, pid, batch;
  int qty, units;
  final int fQty, payStatus;
  double total, paid;
  _WPurchase(this.no, this.supplier, this.pid, this.batch, this.qty, this.fQty, this.units, this.total, this.payStatus, this.paid);
}

class _WSale {
  final String no, patient, acc, pid, batch;
  final bool isPaid;
  int qty, returned = 0;
  double total, rcvd;
  _WSale(this.no, this.patient, this.acc, this.isPaid, this.pid, this.batch, this.qty, this.total, this.rcvd);
}

class _WReturn {
  final String no;
  final _WSale sale;
  final int qty;
  final double amount;
  _WReturn(this.no, this.sale, this.qty, this.amount);
}
