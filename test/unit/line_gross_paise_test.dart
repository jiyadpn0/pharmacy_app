import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/utils/tax_calculator.dart';

void main() {
  test('unit rate is not rounded to a paisa before multiplying by qty', () {
    // 70.00 per strip of 15, 50 tablets -> 233.33 (not 4.67 x 50 = 233.50)
    expect(TaxCalculator.lineGrossPaise(unitRate: 70 / 15, qty: 50, packing: 15, packRate1: 70), 23333);
    // a bill reloaded with the stored 2-decimal rate gets the same answer
    expect(TaxCalculator.lineGrossPaise(unitRate: 4.67, qty: 50, packing: 15, packRate1: 70), 23333);
  });
  test('manually changed rates are used as typed', () {
    expect(TaxCalculator.lineGrossPaise(unitRate: 4.0, qty: 50, packing: 15, packRate1: 70), 20000);
  });
  test('clean rates are unchanged', () {
    expect(TaxCalculator.lineGrossPaise(unitRate: 10, qty: 3, packing: 1, packRate1: 10), 3000);
    expect(TaxCalculator.lineGrossPaise(unitRate: 0, qty: 3, packing: 0), 0);
  });
}
