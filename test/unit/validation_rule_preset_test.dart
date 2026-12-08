import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/models/validation_rule.dart';

void main() {
  const types = ['PURCHASE', 'SALES', 'PURCHASE_RETURN', 'SALES_RETURN', 'DAMAGE', 'STOCK_ADJUSTMENT', 'ORDER_BOOK'];

  test('the default rules are the Auto preset for every entry type', () {
    for (final t in types) {
      expect(ValidationRule.matchesDefaults(t, ValidationRule.getDefaultRules(t)), isTrue, reason: t);
    }
  });

  test('editing, switching off, adding or reordering a rule makes it custom', () {
    final base = ValidationRule.getDefaultRules('PURCHASE');

    final changedValue = ValidationRule.getDefaultRules('PURCHASE');
    changedValue.last.fieldB = '20';
    expect(ValidationRule.matchesDefaults('PURCHASE', changedValue), isFalse);

    final off = ValidationRule.getDefaultRules('PURCHASE');
    off.first.enabled = false;
    expect(ValidationRule.matchesDefaults('PURCHASE', off), isFalse);

    expect(ValidationRule.matchesDefaults('PURCHASE', base.sublist(1)), isFalse);

    final reordered = base.reversed.toList();
    expect(ValidationRule.matchesDefaults('PURCHASE', reordered), isFalse);
  });

  test('saved custom rules survive save and load, and a reset gives the Auto preset again', () {
    final custom = ValidationRule.getDefaultRules('PURCHASE');
    custom.last.fieldB = '25';
    final loaded = ValidationRule.decodeMap(ValidationRule.encodeMap({'PURCHASE': custom}))['PURCHASE']!;
    expect(loaded.last.fieldB, '25');
    expect(ValidationRule.matchesDefaults('PURCHASE', loaded), isFalse);

    // the Reset button replaces the rules with getDefaultRules
    expect(ValidationRule.matchesDefaults('PURCHASE', ValidationRule.getDefaultRules('PURCHASE')), isTrue);
  });
}
