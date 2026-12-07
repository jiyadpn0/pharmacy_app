import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/services/update_checker_service.dart';

void main() {
  group('update source allowlist', () {
    test('accepts this project\'s GitHub release URLs only', () {
      expect(
        UpdateCheckerService.isTrustedUpdateUrl(Uri.parse(
            'https://github.com/jiyadpn0/pharmacy_app/releases/download/v4.6.2/PharmacyERP_v4.6.2_Portable.zip')),
        isTrue,
      );
      expect(UpdateCheckerService.isTrustedUpdateUrl(Uri.parse('https://evil.example.com/update.zip')), isFalse);
      expect(UpdateCheckerService.isTrustedUpdateUrl(Uri.parse('https://github.com/attacker/repo/a.zip')), isFalse);
      expect(UpdateCheckerService.isTrustedUpdateUrl(Uri.parse('http://github.com/jiyadpn0/pharmacy_app/a.zip')), isFalse);
      expect(UpdateCheckerService.isTrustedUpdateUrl(Uri.parse('https://github.com.evil.io/jiyadpn0/a.zip')), isFalse);
    });

    test('CDN hosts are accepted only as redirect targets', () {
      final cdn = Uri.parse('https://objects.githubusercontent.com/x/y.zip');
      expect(UpdateCheckerService.isTrustedUpdateUrl(cdn), isFalse);
      expect(UpdateCheckerService.isTrustedUpdateUrl(cdn, isRedirectHop: true), isTrue);
    });

    test('parseSha256 reads hash files and rejects junk', () {
      final h = 'A' * 64;
      expect(UpdateCheckerService.parseSha256('$h  file.zip'), 'a' * 64);
      expect(UpdateCheckerService.parseSha256('not a hash'), isNull);
    });
  });

  group('database lockdown scripts', () {
    String read(String p) => File(p).readAsStringSync();

    test('no setup script grants write access on app_versions to anon', () {
      for (final f in [
        'lib/database/setup_supabase_v3.4.4_update.sql',
        'lib/database/setup_supabase_v4.2.2_update.sql',
        'lib/database/setup_supabase_v4.2.3_update.sql',
      ]) {
        final s = read(f);
        expect(s.contains('GRANT ALL ON public.app_versions TO anon'), isFalse, reason: f);
        expect(s.contains('CREATE POLICY "Allow All app_versions"'), isFalse, reason: f);
      }
    });

    test('embedded setup script respects the lockdown marker', () {
      final s = read('lib/services/supabase_sync_service.dart');
      expect(s.contains("to_regclass('public._security_lockdown') IS NULL"), isTrue);
      expect(s.contains('GRANT ALL ON ALL TABLES IN SCHEMA public TO anon, authenticated, service_role;'), isFalse);
    });

    test('hardening script creates the marker', () {
      expect(read('lib/database/supabase_security_hardening.sql').contains('_security_lockdown'), isTrue);
    });
  });
}
