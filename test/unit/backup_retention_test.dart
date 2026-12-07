import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/database/db_helper.dart';

void main() {
  test('retention keeps newest, one per day, one per month, and never touches manual copies', () async {
    final dir = await Directory.systemTemp.createTemp('retention_test_');
    final now = DateTime(2026, 12, 7, 12);
    File make(String name, DateTime when) {
      final f = File('${dir.path}/$name')..writeAsStringSync('x');
      f.setLastModifiedSync(when);
      return f;
    }

    // 30 backups on the same day (should collapse), plus older days/months.
    for (var i = 0; i < 30; i++) {
      make('backup_2026_12_07_$i.db', now.subtract(Duration(minutes: i)));
    }
    final dayOld = make('backup_2026_11_20.db', DateTime(2026, 11, 20, 9));
    final monthOld = make('backup_2026_06_15.db', DateTime(2026, 6, 15, 9));
    final monthOldDup = make('backup_2026_06_14.db', DateTime(2026, 6, 14, 9));
    final ancient = make('backup_2025_01_01.db', DateTime(2025, 1, 1, 9));
    final manual = make('pre_repair_20261207.db', DateTime(2026, 1, 1));

    await DbHelper.pruneAutomaticBackups(dir, now: now);

    final left = dir.listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toSet();
    expect(left.contains('pre_repair_20261207.db'), isTrue, reason: 'manual copies are never deleted');
    expect(manual.existsSync(), isTrue);
    expect(dayOld.existsSync(), isTrue, reason: 'newest of its day within 30 days is kept');
    expect(monthOld.existsSync(), isTrue, reason: 'newest of its month within a year is kept');
    expect(monthOldDup.existsSync(), isFalse, reason: 'second backup of the same old month is pruned');
    expect(ancient.existsSync(), isFalse, reason: 'older than a year is pruned');
    final sameDay = left.where((n) => n.startsWith('backup_2026_12_07_')).length;
    expect(sameDay, lessThanOrEqualTo(10), reason: 'same-day backups collapse to the newest 10');
    await dir.delete(recursive: true);
  });
}
