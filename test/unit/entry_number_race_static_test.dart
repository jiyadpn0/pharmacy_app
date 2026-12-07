import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

/// Guards the "two PCs save at once and get the same entry number" fix.
/// New documents must get their number from the server's row-locked counter,
/// never from the on-screen preview.
String _read(String path) => File(path).readAsStringSync();

void main() {
  final helper = _read('lib/providers/pharmacy_convergence_helper.dart');
  final masterSql = _read('lib/database/stock_convergence_master.sql');
  final patchSql = _read('lib/database/fix_entry_number_race.sql');

  group('client sends no number for NEW entries', () {
    test('sale / purchase send an empty entry_no unless editing', () {
      expect(helper, contains("final reqEntryNo = isEditMode ? _cleanIntEntry(sale.entryNo) : '';"));
      expect(helper, contains("final reqEntryNo = isEditMode ? _cleanIntEntry(purchase.entryNo) : '';"));
    });

    test('returns and adjustments send an empty entry_no unless editing', () {
      final matches = RegExp(r": ''; // new entry: server assigns the number atomically").allMatches(helper);
      expect(matches.length, 3, reason: 'sales return, purchase return, stock adjustment');
    });

    test('every save helper rejects a response without an entry number', () {
      final guards = RegExp(r'Server did not return an entry number').allMatches(helper);
      expect(guards.length, 5);
    });
  });

  group('screens do not burn numbers with their own pre-allocation', () {
    const screens = [
      'lib/screens/sales_return_screen.dart',
      'lib/screens/purchase_return_screen.dart',
      'lib/screens/damage_entry_screen.dart',
      'lib/screens/quick_adjust_dialog.dart',
      'lib/screens/stock_adjustment_batch_screen.dart',
      'lib/screens/reports/supplier_expiry_return_screen.dart',
    ];
    for (final f in screens) {
      test(f, () => expect(_read(f), isNot(contains('allocateRemoteAtomicSequence'))));
    }
  });

  group('server always allocates for NEW documents', () {
    test('master script no longer keeps a client-sent number', () {
      expect(masterSql, isNot(contains("IF v_entry_no = '' OR v_existing_found THEN")));
      expect(masterSql, isNot(contains("OR v_entry_no = 'AUTO' OR v_existing_found THEN")));
      expect(RegExp('IF NOT v_is_edit THEN').allMatches(masterSql).length, greaterThanOrEqualTo(5));
    });

    test('live patch covers all five functions and refuses to guess', () {
      for (final fn in [
        'fn_process_sale_atomic',
        'fn_process_purchase_atomic',
        'fn_process_sales_return_atomic',
        'fn_process_purchase_return_atomic',
        'fn_process_stock_adjustment_atomic',
      ]) {
        expect(patchSql, contains("'$fn'"));
      }
      expect(patchSql, contains('RAISE EXCEPTION'));
    });
  });
}
