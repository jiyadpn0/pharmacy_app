import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/utils/tax_calculator.dart';

({int subPaise, int roundOffPaise, int grandPaise}) footer(List<double> lines,
        {double discount = 0, double other = 0, double lessCr = 0}) =>
    TaxCalculator.purchaseFooterPaise(
        lineTotals: lines, discount: discount, otherCharge: other, lessCreditNote: lessCr);

void main() {
  test('a total of exactly 123.50 rounds up to 124 (floating point used to give 123)', () {
    const lines = [37.83, 28.74, 38.32, 18.61];

    // The old way: floating-point sum, then roundToDouble.
    final oldSum = lines.fold(0.0, (s, v) => s + v);
    expect(oldSum, isNot(123.5), reason: 'the floating-point sum drifts below 123.50');
    expect(oldSum.roundToDouble(), 123.0, reason: 'so the old footer rounded the wrong way');

    final f = footer(lines);
    expect(f.subPaise, 12350);
    expect(f.grandPaise, 12400);
    expect(f.roundOffPaise, 50);
  });

  test('more half-rupee cases that floating point gets wrong', () {
    expect(footer([50.53, 20.02, 57.91, 34.04]).grandPaise, 16300); // exactly 162.50
    expect(footer([35.03, 43.04, 20.38, 1.05]).grandPaise, 10000); // exactly 99.50
  });

  test('discount, other charge and credit note are applied in paise', () {
    final f = footer([100.10, 200.20], discount: 10.05, other: 5.05, lessCr: 0.10);
    // 300.30 - 10.05 + 5.05 - 0.10 = 295.20 -> 295, round-off -0.20
    expect(f.subPaise, 30030);
    expect(f.grandPaise, 29500);
    expect(f.roundOffPaise, -20);
  });

  test('never below zero, and an empty entry is zero', () {
    final f = footer([10.00], discount: 50.00);
    expect(f.grandPaise, 0);
    expect(f.roundOffPaise, 0);
    expect(footer([]).grandPaise, 0);
  });

  test('whole-rupee totals have no round-off', () {
    final f = footer([40.00, 60.00]);
    expect(f.grandPaise, 10000);
    expect(f.roundOffPaise, 0);
  });

  test('grand total always equals final amount plus round-off, within half a rupee', () {
    for (final lines in [
      [0.01],
      [99.99, 0.01],
      [12.34, 56.78, 90.12],
      [1234.56, 0.44]
    ]) {
      final f = footer(lines);
      expect(f.grandPaise % 100, 0);
      expect(f.roundOffPaise.abs(), lessThanOrEqualTo(50));
      expect(f.subPaise + f.roundOffPaise, f.grandPaise);
    }
  });
}
