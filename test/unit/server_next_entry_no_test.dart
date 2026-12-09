import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';

void main() {
  group('highestEntryNo (server last-number lookup)', () {
    test('compares numbers, not text: 100 beats 99', () {
      final rows = [
        {'entry_no': '99'},
        {'entry_no': '100'},
        {'entry_no': '9'},
      ];
      expect(SupabaseSyncService.highestEntryNo(rows, 'entry_no'), '100');
    });

    test('newest-first rows still return the real maximum', () {
      final rows = [
        {'entry_no': '19'},
        {'entry_no': '18'},
        {'entry_no': '20'},
      ];
      expect(SupabaseSyncService.highestEntryNo(rows, 'entry_no'), '20');
    });

    test('ignores blank, non-numeric and timestamp-style numbers', () {
      final rows = [
        {'entry_no': ''},
        {'entry_no': null},
        {'entry_no': 'abc'},
        {'entry_no': '202612091234567'},
        {'entry_no': '7'},
      ];
      expect(SupabaseSyncService.highestEntryNo(rows, 'entry_no'), '7');
    });

    test('empty or unusable list gives null', () {
      expect(SupabaseSyncService.highestEntryNo([], 'entry_no'), isNull);
      expect(SupabaseSyncService.highestEntryNo([{'entry_no': 'x'}], 'entry_no'), isNull);
    });
  });

  test('the next-number preview waits long enough for a slow server (not 1.5 s)', () {
    final provider = File('lib/providers/pharmacy_provider.dart').readAsStringSync();
    final peek = provider.substring(provider.indexOf('Future<String> _peekNextNo('));
    expect(peek.contains('fetchRemoteNextEntryNo('), isTrue);
    expect(peek.substring(0, 6000).contains('Duration(milliseconds: 1500)'), isFalse,
        reason: 'a 1.5 s limit made slow links fall back to a stale local number');
  });
}
