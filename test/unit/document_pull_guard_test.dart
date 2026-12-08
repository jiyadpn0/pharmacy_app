import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_app/services/supabase_sync_service.dart';

bool _skip({
  bool ready = true,
  bool wiping = false,
  bool syncing = false,
  bool manual = false,
  bool paused = false,
  bool locked = false,
  bool allow = false,
}) =>
    SupabaseSyncService.shouldSkipDocumentPull(
      isReady: ready,
      isWiping: wiping,
      isSyncing: syncing,
      isManualTransfer: manual,
      syncPaused: paused,
      recoveryLocked: locked,
      allowWhileSyncing: allow,
    );

void main() {
  test('normal pull runs when idle', () => expect(_skip(), isFalse));

  test('normal pull waits while the big sync is running', () {
    expect(_skip(syncing: true), isTrue);
  });

  test('latest-documents-first pull may run during the big sync', () {
    expect(_skip(syncing: true, allow: true), isFalse);
  });

  test('allow flag never overrides not-ready, wipe, manual transfer, pause or recovery lock', () {
    expect(_skip(ready: false, allow: true), isTrue);
    expect(_skip(wiping: true, allow: true), isTrue);
    expect(_skip(manual: true, allow: true), isTrue);
    expect(_skip(paused: true, allow: true), isTrue);
    expect(_skip(locked: true, allow: true), isTrue);
  });
}
