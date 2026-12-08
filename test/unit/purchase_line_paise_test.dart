import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/screens/purchase_screen.dart';

void main() {
  PurchaseItemData line(double rate, int qty, double disc, double gst) {
    final it = PurchaseItemData();
    it.pRate = rate;
    it.qty = qty;
    it.discPercent = disc;
    it.gstPercent = gst;
    it.recalculate(isGstMode: true);
    return it;
  }

  int paise(double v) => (v * 100).round();

  test('every money figure on a purchase line is whole paise', () {
    final it = line(33.3333, 7, 7.5, 12);
    for (final v in [it.gross, it.discAmt, it.net, it.gstAmt, it.cgstAmt, it.sgstAmt, it.total]) {
      expect((v * 100 - (v * 100).round()).abs() < 1e-6, true, reason: '$v is not a whole number of paise');
    }
    expect(paise(it.total), paise(it.net) + paise(it.gstAmt));
  });

  test('CGST + SGST always equals GST, even with an odd paisa', () {
    for (final rate in [10.01, 12.34, 99.99, 5.55, 17.17]) {
      final it = line(rate, 3, 0, 5);
      expect(paise(it.cgstAmt) + paise(it.sgstAmt), paise(it.gstAmt), reason: 'rate $rate');
    }
  });
}
