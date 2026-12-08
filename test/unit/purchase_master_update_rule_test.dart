import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/providers/pharmacy_convergence_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE purchase_entries (entry_no TEXT, date TEXT, is_deleted INTEGER)');
    await db.execute('CREATE TABLE purchase_items (entry_no TEXT, product_id TEXT)');
    Future<void> add(String no, String date, {int del = 0}) async {
      await db.insert('purchase_entries', {'entry_no': no, 'date': date, 'is_deleted': del});
      await db.insert('purchase_items', {'entry_no': no, 'product_id': 'P1'});
    }
    await add('1', DateTime(2026, 1, 1).toIso8601String());
    await add('2', DateTime(2026, 3, 1).toIso8601String());
    await add('3', DateTime(2026, 6, 1).toIso8601String(), del: 1);
  });

  tearDown(() => db.close());

  Future<bool> check(String no, DateTime d, bool edit, {String p = 'P1'}) =>
      PharmacyConvergenceHelper.shouldUpdateProductMasterFromPurchase(
        db, productId: p, entryNo: no, purchaseDate: d, isEditMode: edit);

  test('new purchase always updates master', () async {
    expect(await check('9', DateTime(2020, 1, 1), false), isTrue);
  });

  test('editing an old bill does not update master', () async {
    expect(await check('1', DateTime(2026, 1, 1), true), isFalse);
  });

  test('editing the latest bill updates master (deleted later bill ignored)', () async {
    expect(await check('2', DateTime(2026, 3, 1), true), isTrue);
  });

  test('editing a bill for a product with no other purchases updates master', () async {
    expect(await check('1', DateTime(2026, 1, 1), true, p: 'P2'), isTrue);
  });
}
