import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/app_logger.dart';
import 'server_config_service.dart';
import 'supabase_auth_service.dart';
import 'delta_sync_service.dart';
import 'supabase_sync_service.dart';
import 'app_notification_service.dart';
import 'update_checker_service.dart';
import 'sync_event_bus.dart';
import '../database/db_helper.dart';

/// Real-time service utilizing Postgres changes (lightweight WebSocket payloads)
/// instead of .stream() full table scans.
class SupabaseRealtimeService {
  static final SupabaseRealtimeService instance = SupabaseRealtimeService._internal();
  SupabaseRealtimeService._internal();

  bool _isInitialized = false;
  final Map<String, RealtimeChannel> _activeChannels = {};
  Timer? _heartbeatTimer;

  void Function()? _cachedOnRealtimeEvent;
  void Function(String tableName, String eventType, List<Map<String, dynamic>> rows)? _cachedOnTableEvent;

  final Map<String, DateTime> _recentlyPushedKeys = {};
  final Map<String, List<Map<String, dynamic>>> _eventBuffers = {};
  final Map<String, Timer> _bufferTimers = {};

  @visibleForTesting
  int get pendingBufferTimerCountForTest => _bufferTimers.length;

  @visibleForTesting
  void enqueueRowForTest(
    String tableName,
    String eventTypeStr,
    Map<String, dynamic> rowRecord, {
    void Function()? onRealtimeEvent,
    void Function(String tableName, String eventType, List<Map<String, dynamic>> rows)? onTableEvent,
  }) {
    _enqueueRealtimeRow(tableName, eventTypeStr, rowRecord, onRealtimeEvent, onTableEvent);
  }

  void _cancelPendingBufferTimers({String? tableName}) {
    if (tableName == null) {
      for (final timer in _bufferTimers.values) {
        timer.cancel();
      }
      _bufferTimers.clear();
      _eventBuffers.clear();
      return;
    }
    final prefix = '$tableName|';
    final keysToRemove = _bufferTimers.keys.where((k) => k.startsWith(prefix)).toList();
    for (final key in keysToRemove) {
      _bufferTimers.remove(key)?.cancel();
      _eventBuffers.remove(key);
    }
    final bufKeys = _eventBuffers.keys.where((k) => k.startsWith(prefix)).toList();
    for (final key in bufKeys) {
      _eventBuffers.remove(key);
    }
  }

  void _enqueueRealtimeRow(
    String tableName,
    String eventTypeStr,
    Map<String, dynamic> rowRecord,
    void Function()? onRealtimeEvent,
    void Function(String tableName, String eventType, List<Map<String, dynamic>> rows)? onTableEvent,
  ) {
    if (_isPaused || ServerConfigService.instance.isWiping) return;
    final key = "$tableName|$eventTypeStr";
    _eventBuffers.putIfAbsent(key, () => []).add(rowRecord);

    // High-speed responsiveness for stock and catalog changes (instant local cache & disk sync)
    final int batchDelayMs = (tableName == 'stock_batches' || tableName == 'product_master')
        ? 80
        : ((tableName == 'sales_invoices' ||
                tableName == 'sales_items' ||
                tableName == 'purchase_entries' ||
                tableName == 'purchase_items' ||
                tableName == 'sales_return_invoices' ||
                tableName == 'sales_return_items' ||
                tableName == 'purchase_return_entries' ||
                tableName == 'purchase_return_items' ||
                tableName == 'stock_adjustments')
            ? 300
            : 400);

    _bufferTimers[key]?.cancel();
    _bufferTimers[key] = Timer(Duration(milliseconds: batchDelayMs), () {
      final bufferedRows = _eventBuffers.remove(key) ?? [];
      _bufferTimers.remove(key);
      if (_isPaused || ServerConfigService.instance.isWiping) return;

      if (bufferedRows.isNotEmpty) {
        AppLogger.instance.supabase("⚡ Realtime [$tableName]: Batch $eventTypeStr received (${bufferedRows.length} rows)");
        if (onTableEvent != null) {
          onTableEvent(tableName, eventTypeStr, bufferedRows);
        }
        _emitWatchdogSummary(tableName, eventTypeStr, bufferedRows);
        onRealtimeEvent?.call();
      }
    });
  }

  void _emitWatchdogSummary(String tableName, String eventTypeStr, List<Map<String, dynamic>> bufferedRows) {
    try {
      if (bufferedRows.isEmpty) return;
      final firstRow = bufferedRows.first;
      String pcName = (firstRow['terminal_id'] ?? firstRow['branch_id'] ?? 'Cloud Server').toString().trim();
      if (pcName.isEmpty || pcName == 'MAIN_STORE') pcName = 'Cloud Server';

      final String opType = eventTypeStr == 'DELETE'
          ? 'DELETE'
          : (eventTypeStr == 'UPDATE'
              ? (tableName.contains('stock') ? 'STOCK_CHANGE' : 'EDIT')
              : 'ADDITION');

      final String actionLabel = opType == 'DELETE' ? 'deleted' : (opType == 'EDIT' ? 'edited' : (opType == 'STOCK_CHANGE' ? 'adjusted' : 'added'));

      if (tableName == 'sales_invoices') {
        final cnt = bufferedRows.length;
        if (cnt > 3) {
          final countStr = NumberFormat('#,##,##0').format(cnt);
          AppNotificationService.instance.addWatchdogLog(
            title: 'Sales Import',
            message: '$countStr sales invoices $actionLabel - $pcName',
            terminalName: pcName,
            actionRoute: 'sales',
            badgeColorValue: 0xFF2E7D32,
            operationType: opType == 'ADDITION' ? 'IMPORT' : opType,
          );
        } else {
          final entryNo = (firstRow['entry_no'] ?? firstRow['invoice_no'] ?? '').toString().trim();
          final displayNo = entryNo.isNotEmpty ? '#$entryNo ' : '';
          AppNotificationService.instance.addWatchdogLog(
            title: 'Sales Entry',
            message: 'Sale Entry $displayNo$actionLabel - $pcName',
            terminalName: pcName,
            actionRoute: 'sales',
            badgeColorValue: opType == 'DELETE' ? 0xFFD32F2F : (opType == 'EDIT' ? 0xFF1976D2 : 0xFF2E7D32),
            actionPayload: {'type': 'sales', 'entryNo': entryNo},
            operationType: opType,
          );
        }
      } else if (tableName == 'purchase_entries') {
        final cnt = bufferedRows.length;
        if (cnt > 3) {
          final countStr = NumberFormat('#,##,##0').format(cnt);
          AppNotificationService.instance.addWatchdogLog(
            title: 'Purchase Import',
            message: '$countStr purchase entries $actionLabel - $pcName',
            terminalName: pcName,
            actionRoute: 'purchases',
            badgeColorValue: 0xFF1565C0,
            operationType: opType == 'ADDITION' ? 'IMPORT' : opType,
          );
        } else {
          final entryNo = (firstRow['entry_no'] ?? firstRow['purchase_no'] ?? '').toString().trim();
          final displayNo = entryNo.isNotEmpty ? '#$entryNo ' : '';
          AppNotificationService.instance.addWatchdogLog(
            title: 'Purchase Entry',
            message: 'Purchase Entry $displayNo$actionLabel - $pcName',
            terminalName: pcName,
            actionRoute: 'purchases',
            badgeColorValue: opType == 'DELETE' ? 0xFFD32F2F : 0xFF1565C0,
            actionPayload: {'type': 'purchases', 'entryNo': entryNo},
            operationType: opType,
          );
        }
      } else if (tableName == 'sales_return_invoices' || tableName == 'purchase_return_entries') {
        final cnt = bufferedRows.length;
        if (cnt > 3) {
          final countStr = NumberFormat('#,##,##0').format(cnt);
          AppNotificationService.instance.addWatchdogLog(
            title: 'Returns Import',
            message: '$countStr return invoices $actionLabel - $pcName',
            terminalName: pcName,
            actionRoute: tableName == 'sales_return_invoices' ? 'sales_returns' : 'purchase_returns',
            badgeColorValue: 0xFFC62828,
            operationType: opType == 'ADDITION' ? 'IMPORT' : opType,
          );
        } else {
          final entryNo = (firstRow['entry_no'] ?? '').toString().trim();
          final displayNo = entryNo.isNotEmpty ? '#$entryNo ' : '';
          final isSaleReturn = tableName == 'sales_return_invoices';
          AppNotificationService.instance.addWatchdogLog(
            title: isSaleReturn ? 'Sales Return' : 'Purchase Return',
            message: '${isSaleReturn ? "Sales Return" : "Purchase Return"} $displayNo$actionLabel - $pcName',
            terminalName: pcName,
            actionRoute: isSaleReturn ? 'sales_returns' : 'purchase_returns',
            badgeColorValue: 0xFFC62828,
            operationType: opType,
          );
        }
      } else if (tableName == 'product_master') {
        final cnt = bufferedRows.length;
        final countStr = NumberFormat('#,##,##0').format(cnt);
        AppNotificationService.instance.addWatchdogLog(
          title: 'Product Catalog',
          message: '$countStr product${cnt > 1 ? "s" : ""} $actionLabel - $pcName',
          terminalName: pcName,
          badgeColorValue: 0xFF6A1B9A,
          operationType: opType == 'ADDITION' ? 'IMPORT' : opType,
        );
      } else if (tableName == 'stock_batches') {
        final cnt = bufferedRows.length;
        final countStr = NumberFormat('#,##,##0').format(cnt);
        AppNotificationService.instance.addWatchdogLog(
          title: 'Stock Batches',
          message: '$countStr stock batch${cnt > 1 ? "es" : ""} adjusted - $pcName',
          terminalName: pcName,
          badgeColorValue: 0xFFEF6C00,
          operationType: 'STOCK_CHANGE',
        );
      } else if (tableName == 'stock_adjustments') {
        AppNotificationService.instance.addWatchdogLog(
          title: 'Stock Adjustment',
          message: 'Stock adjustment entry $actionLabel - $pcName',
          terminalName: pcName,
          badgeColorValue: 0xFFEF6C00,
          operationType: 'STOCK_CHANGE',
        );
      }
    } catch (e) {
      debugPrint('Watchdog emission error: $e');
    }
  }

  /// Marks a specific key (e.g. batch key, invoice entry_no, product ID) as recently pushed by this device
  /// to suppress self-echoes from child tables that lack a terminal_id column.
  void markKeyRecentlyPushed(String key) {
    if (key.trim().isEmpty) return;
    final cleanKey = key.trim().toLowerCase();
    _recentlyPushedKeys[cleanKey] = DateTime.now();
    _cleanupExpiredPushedKeys();
  }

  bool _isRecentlyPushed(String key) {
    if (key.trim().isEmpty) return false;
    _cleanupExpiredPushedKeys();
    final cleanKey = key.trim().toLowerCase();
    final timestamp = _recentlyPushedKeys[cleanKey];
    if (timestamp == null) return false;
    return DateTime.now().difference(timestamp).inSeconds < 60;
  }

  void _cleanupExpiredPushedKeys() {
    final now = DateTime.now();
    _recentlyPushedKeys.removeWhere((_, time) => now.difference(time).inSeconds >= 60);
  }

  void _applyRealtimeAuth() {
    final token = SupabaseAuthService.instance.accessToken;
    if (!_isInitialized || token == null) return;
    try {
      Supabase.instance.client.realtime.setAuth(token);
    } catch (e) {
      debugPrint('SupabaseRealtimeService: setAuth failed: $e');
    }
  }

  Future<void> initialize() async {
    startHeartbeat();

    if (_isInitialized) return;

    final config = ServerConfigService.instance;
    final url = config.supabaseUrl.trim();
    final key = config.supabaseAnonKey.trim();

    if (url.isEmpty || key.isEmpty) {
      debugPrint('SupabaseRealtimeService: Skipped initialization - missing URL or Key.');
      return;
    }

    try {
      await Supabase.initialize(
        url: url,
        publishableKey: key,
      );
      _isInitialized = true;
      // Realtime must carry the terminal's user JWT too, or per-branch RLS
      // would filter every event out. Re-applied whenever the token refreshes.
      SupabaseAuthService.instance.tokenNotifier.removeListener(_applyRealtimeAuth);
      SupabaseAuthService.instance.tokenNotifier.addListener(_applyRealtimeAuth);
      _applyRealtimeAuth();
      debugPrint('SupabaseRealtimeService: Successfully initialized Supabase Client.');
    } catch (e) {
      debugPrint('SupabaseRealtimeService init error: $e');
    }
  }

  /// Ensures active WebSocket channel subscriptions exist upon network reconnection.
  Future<void> ensureRealtimeListenersActive() async {
    if (ServerConfigService.instance.isWiping) {
      debugPrint('SupabaseRealtimeService: Skipped restoring listeners - System reset in progress.');
      return;
    }
    if (!ServerConfigService.instance.isConnected) {
      debugPrint('SupabaseRealtimeService: Skipped restoring listeners - Server is disconnected.');
      return;
    }
    if (!_isInitialized) {
      await initialize();
    }
    _isPaused = false;
    if (_isInitialized && _cachedOnRealtimeEvent != null) {
      if (ServerConfigService.instance.isWiping || !ServerConfigService.instance.isConnected) return;
      debugPrint('SupabaseRealtimeService: Restoring WebSocket channels after reconnect...');
      startAllRealtimeListeners(
        onRealtimeEvent: _cachedOnRealtimeEvent!,
        onTableEvent: _cachedOnTableEvent,
      );
      // Trigger incremental catch-up delta sync after reconnect to recover any missed events within 15-20s
      unawaited(DeltaSyncService.instance.triggerReconnectionCatchupSync());
    }
  }

  int _heartbeatCounter = 0;

  void startHeartbeat() {
    _heartbeatTimer?.cancel();
    _sendHeartbeatPing();
    // 120-second heartbeat (reduces DB write load by 50% while maintaining accurate online status)
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 120), (_) {
      _sendHeartbeatPing();
    });
  }

  Future<void> _sendHeartbeatPing() async {
    final config = ServerConfigService.instance;
    if (!config.isConnected || config.isOfflineModeSelected) return;
    final url = ServerConfigService.cleanServerUrl(config.supabaseUrl);
    final key = config.supabaseAnonKey.trim();
    if (url.isEmpty || key.isEmpty) return;

    _heartbeatCounter++;
    final terminalId = config.terminalId;
    final branchId = config.storeBranchId;
    final machineId = config.machineUuid;
    final nowStr = config.serverNowUtc.toIso8601String();

    // 1. Primary: Atomic RPC heartbeat & terminal conflict check (fixes 42P10 & auto-resolves duplicates)
    try {
      final rpcUri = Uri.parse('$url/rest/v1/rpc/fn_heartbeat_and_check_terminal');
      final rpcRes = await config.httpClient.post(
        rpcUri,
        headers: config.restHeaders,
        body: jsonEncode({
          'p_machine_id': machineId,
          'p_terminal_id': terminalId,
          'p_branch_id': branchId,
          'p_computer_name': config.computerName,
        }),
      ).timeout(const Duration(seconds: 5));

      if (rpcRes.statusCode >= 200 && rpcRes.statusCode < 300) {
        final decoded = jsonDecode(rpcRes.body);
        if (decoded is Map && decoded['success'] == true) {
          final conflict = decoded['conflict_detected'] == true;
          final assigned = decoded['assigned_terminal_id']?.toString().trim().toUpperCase()
              ?? decoded['terminal_id']?.toString().trim().toUpperCase()
              ?? '';
          if (conflict && assigned.isNotEmpty && assigned != terminalId) {
            await config.setTerminalId(assigned);
          }
          return;
        }
      }
    } catch (_) {}

    // 2. Fallback: Upsert active_computers by machine_id only (with 42P10 PATCH->POST self-heal)
    final pingPayload = <String, dynamic>{
      'machine_id': machineId,
      'branch_id': branchId,
      'terminal_id': terminalId,
      'app_version': UpdateCheckerService.currentVersion,
      'last_seen_at': nowStr,
    };

    try {
      final uri = Uri.parse('$url/rest/v1/active_computers?on_conflict=machine_id');
      final headers = Map<String, String>.from(config.restHeaders);
      headers['Prefer'] = 'resolution=merge-duplicates';

      var res = await config.httpClient.post(
        uri,
        headers: headers,
        body: jsonEncode(pingPayload),
      ).timeout(const Duration(seconds: 5));

      // Self-heal if target Supabase instance lacks optional telemetry columns (PGRST204)
      for (int attempt = 0; attempt < 3 && res.statusCode == 400 && res.body.contains('PGRST204'); attempt++) {
        final match = RegExp(r"Could not find the '([^']+)' column").firstMatch(res.body);
        final missingCol = match?.group(1);
        if (missingCol == null || !pingPayload.containsKey(missingCol)) break;
        pingPayload.remove(missingCol);
        res = await config.httpClient.post(
          uri,
          headers: headers,
          body: jsonEncode(pingPayload),
        ).timeout(const Duration(seconds: 5));
      }

      // Self-heal if active_computers lacks a UNIQUE constraint on machine_id (42P10)
      if (res.statusCode == 400 && res.body.contains('42P10')) {
        final patchHeaders = Map<String, String>.from(config.restHeaders)
          ..['Prefer'] = 'return=representation';
        final patchUri = Uri.parse(
          '$url/rest/v1/active_computers?machine_id=eq.${Uri.encodeComponent(machineId)}&branch_id=eq.${Uri.encodeComponent(branchId)}',
        );
        final patchRes = await config.httpClient.patch(
          patchUri,
          headers: patchHeaders,
          body: jsonEncode(pingPayload),
        ).timeout(const Duration(seconds: 5));

        final bool updatedExisting = patchRes.statusCode >= 200 &&
            patchRes.statusCode < 300 &&
            patchRes.body.trim().startsWith('[') &&
            patchRes.body.trim() != '[]';
        if (!updatedExisting) {
          final insertRes = await config.httpClient.post(
            Uri.parse('$url/rest/v1/active_computers'),
            headers: config.restHeaders,
            body: jsonEncode(pingPayload),
          ).timeout(const Duration(seconds: 5));
          if (insertRes.statusCode == 409) {
            unawaited(config.verifyDistinctTerminalId());
          }
        }
      } else if (res.statusCode == 409) {
        unawaited(config.verifyDistinctTerminalId());
      }

      if (_heartbeatCounter % 5 == 0) {
        unawaited(config.verifyDistinctTerminalId());
      }
    } catch (e) {
      debugPrint('Supabase heartbeat ping notice: $e');
    }
  }

  /// Listens to INSERT, UPDATE, and DELETE events across core ERP tables
  bool _isPaused = false;
  bool get isPaused => _isPaused;

  /// Temporarily pauses Realtime WebSocket listeners (e.g. during bulk catalog/product imports)
  /// to prevent high WebSocket echo overhead and UI stuttering.
  void pauseSubscriptions() {
    _isPaused = true;
    disposeAllChannelsOnly();
    debugPrint('SupabaseRealtimeService: Realtime subscriptions paused.');
  }

  /// Resumes Realtime WebSocket listeners after bulk operations complete.
  void resumeSubscriptions() {
    _isPaused = false;
    debugPrint('SupabaseRealtimeService: Resuming realtime subscriptions...');
    if (_cachedOnRealtimeEvent != null) {
      startAllRealtimeListeners(
        onRealtimeEvent: _cachedOnRealtimeEvent!,
        onTableEvent: _cachedOnTableEvent,
      );
    }
  }

  /// Listens to INSERT, UPDATE, and DELETE events across core ERP tables
  /// without fetching full table dumps from the disk.
  void startAllRealtimeListeners({
    void Function()? onRealtimeEvent,
    void Function(String tableName, String eventType, List<Map<String, dynamic>> rows)? onTableEvent,
  }) {
    if (onRealtimeEvent != null) {
      _cachedOnRealtimeEvent = onRealtimeEvent;
    }
    if (onTableEvent != null) {
      _cachedOnTableEvent = onTableEvent;
    }

    if (ServerConfigService.instance.isWiping) {
      debugPrint('SupabaseRealtimeService: Cannot start listeners - System is wiping data.');
      return;
    }

    if (!ServerConfigService.instance.isConnected) {
      debugPrint('SupabaseRealtimeService: Cannot start listeners - Server is disconnected.');
      return;
    }

    if (_isPaused || SupabaseSyncService.instance.isSyncing) {
      debugPrint('SupabaseRealtimeService: Cannot start listeners - Subscriptions are currently paused or sync is in progress.');
      return;
    }

    if (!_isInitialized) {
      debugPrint('SupabaseRealtimeService: Cannot start listeners - Not initialized.');
      return;
    }

    final tables = [
      'sales_invoices',
      'sales_items',
      'purchase_entries',
      'purchase_items',
      'product_master',
      'stock_batches',
      'stock_adjustments',
      'sales_return_invoices',
      'sales_return_items',
      'purchase_return_entries',
      'purchase_return_items',
      'sync_journal',
      'system_security',
    ];

    // If all channels are already subscribed and active, skip redundant re-subscription
    if (_activeChannels.length == tables.length && !_isPaused) {
      return;
    }

    // Clean up existing channels first to prevent duplicate callbacks or channel memory leaks
    disposeAllChannelsOnly();

    try {
      final config = ServerConfigService.instance;
      final currentBranch = config.storeBranchId.trim();

      for (var tableName in tables) {
        final channel = Supabase.instance.client.channel('rt-$tableName');
        channel.onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: tableName,
          callback: (payload) {
            if (_isPaused || SupabaseSyncService.instance.isSyncing) return;

            final rowRecord = payload.newRecord.isNotEmpty ? payload.newRecord : payload.oldRecord;
            if (rowRecord.isEmpty) return;

            // Handle Global Wipe & Epoch Changes immediately across all terminals
            if (tableName == 'system_security' || (tableName == 'sync_journal' && rowRecord['action'] == 'WIPE')) {
              unawaited(SupabaseSyncService.instance.checkDatabaseEpoch());
              return;
            }

            // Handle Instant Tombstone Deletion across all terminals
            if (tableName == 'sync_journal') {
              final targetTable = rowRecord['table_name']?.toString() ?? '';
              final entityId = rowRecord['entity_id']?.toString() ?? '';
              final action = rowRecord['action']?.toString() ?? '';
              if (action == 'DELETE' && targetTable.isNotEmpty && entityId.isNotEmpty) {
                unawaited(_handleRemoteDeleteFromJournal(targetTable, entityId));
              }
              return;
            }

            // 0. Strict branch isolation filter check
            final rowBranch = rowRecord['branch_id']?.toString().trim() ?? '';
            if (rowBranch.isNotEmpty && currentBranch.isNotEmpty && rowBranch != currentBranch) {
              return; // Ignore other store branches
            }

            // 1. Document Entry/Invoice self-echo check for child and transaction tables
            // Uses local in-memory push registry so PC 2 receives updates even if both PCs share default terminal names
            final invNo = (rowRecord['invoice_no'] ?? rowRecord['entry_no'] ?? rowRecord['purchase_no'] ?? '').toString().trim();
            if (invNo.isNotEmpty && _isRecentlyPushed(invNo)) {
              return; // Ignore self-generated transaction echo
            }

            // 2. Stock batch / Product ID self-echo check
            final pId = (rowRecord['product_id'] ?? rowRecord['id'] ?? '').toString().trim();
            final bNo = (rowRecord['batch_number'] ?? rowRecord['batch'] ?? '').toString().trim();
            if (pId.isNotEmpty) {
              if (_isRecentlyPushed(pId)) return;
              if (bNo.isNotEmpty && _isRecentlyPushed("${pId}_$bNo")) return;
            }

            final eventTypeStr = payload.eventType.name.toUpperCase();
            _enqueueRealtimeRow(tableName, eventTypeStr, rowRecord, _cachedOnRealtimeEvent, _cachedOnTableEvent);
          },
        ).subscribe((status, error) {
          if (status == RealtimeSubscribeStatus.subscribed) {
            AppLogger.instance.supabase("Realtime channel active for '$tableName'");
          } else if (error != null) {
            final errStr = error.toString().toLowerCase();
            // Suppress benign disconnection/reconnect/sleep events (e.g. Code 1000 normal closure, 1006 connection lost)
            final isBenignOffline = errStr.contains('1000') ||
                errStr.contains('1006') ||
                errStr.contains('going away') ||
                errStr.contains('failed host lookup') ||
                errStr.contains('socket is not connected') ||
                errStr.contains('no such host is known');
            if (!isBenignOffline) {
              AppLogger.instance.error("REALTIME", "Realtime subscription notice [$tableName]", error: error);
            }
          }
        });

        _activeChannels[tableName] = channel;
      }

      // Automatically fetch today's activity logs to populate Watchdog feed for late-starting PCs
      unawaited(AppNotificationService.instance.fetchTodaysWatchdogLogsFromCloud());
    } catch (e) {
      debugPrint('SupabaseRealtimeService listener error: $e');
    }
  }

  void stopListening(String tableName) {
    _cancelPendingBufferTimers(tableName: tableName);
    if (_activeChannels.containsKey(tableName)) {
      final ch = _activeChannels.remove(tableName);
      if (ch != null) {
        try {
          Supabase.instance.client.removeChannel(ch);
        } catch (_) {}
      }
    }
  }

  void disposeAllChannelsOnly() {
    _cancelPendingBufferTimers();
    if (_activeChannels.isNotEmpty) {
      for (var entry in _activeChannels.entries) {
        try {
          Supabase.instance.client.removeChannel(entry.value);
        } catch (_) {}
      }
      _activeChannels.clear();
      debugPrint('SupabaseRealtimeService: Active realtime channels unsubscribed.');
    }
  }

  void disposeAll() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _recentlyPushedKeys.clear();
    disposeAllChannelsOnly();
  }

  Future<void> _handleRemoteDeleteFromJournal(String targetTable, String entityId) async {
    try {
      final db = await DbHelper.instance.database;
      if (targetTable == 'purchase_entries') {
        await db.delete('purchase_items', where: 'entry_no = ?', whereArgs: [entityId]);
        await db.delete('purchase_entries', where: 'entry_no = ?', whereArgs: [entityId]);
        SyncEventBus.instance.notifyTableChanged('purchase_entries');
        AppLogger.instance.supabase("⚡ Realtime Tombstone: Purged Purchase Entry #$entityId from local DB");
      } else if (targetTable == 'sales_invoices') {
        await db.delete('sales_items', where: 'invoice_no = ?', whereArgs: [entityId]);
        await db.delete('sales_invoices', where: 'invoice_no = ?', whereArgs: [entityId]);
        SyncEventBus.instance.notifyTableChanged('sales_invoices');
        AppLogger.instance.supabase("⚡ Realtime Tombstone: Purged Sale Invoice #$entityId from local DB");
      } else if (targetTable == 'stock_batches') {
        await db.delete('stock_batches', where: 'id = ?', whereArgs: [entityId]);
        SyncEventBus.instance.notifyTableChanged('stock_batches');
      }
    } catch (e) {
      debugPrint("Error handling remote delete from journal: $e");
    }
  }
}
