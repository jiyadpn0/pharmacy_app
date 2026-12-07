import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform, HttpDate;
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'supabase_sync_service.dart';
import 'supabase_realtime_service.dart';
import 'supabase_auth_service.dart';
import 'delta_sync_service.dart';
import '../utils/app_logger.dart';

enum ServerConnectionStatus {
  disconnected,
  connecting,
  connected,
  error,
}

enum AppSyncMode {
  offline,
  lanOnly,
  hybridCloud,
  pureCloud,
}

class ServerConfigService extends ChangeNotifier {
  ServerConfigService._internal();
  static final ServerConfigService instance = ServerConfigService._internal();

  static const String _keyServerMode = 'server_mode_enabled';
  static const String _keySupabaseUrl = 'supabase_server_url';
  static const String _keySupabaseAnonKey = 'supabase_anon_key';
  static const String _keyStoreBranchId = 'store_branch_id';
  static const String _keyTerminalId = 'terminal_id';
  static const String _keyPruningTimerYears = 'cloud_data_pruning_timer_years';
  static const String _keyAutoSync = 'auto_sync_enabled';
  static const String _keySyncMode = 'app_sync_mode';
  static const String _keyLanSync = 'lan_sync_enabled';
  static const String _keyBgSyncOnSave = 'bg_sync_on_save';
  static const String _keyLastKnownEpoch = 'last_known_database_epoch';

  static const String _keyMachineUuid = 'machine_unique_uuid';
  static const String _keyTerminalConfigured = 'terminal_id_configured';
  static const String _keyComputerName = 'computer_registered_name';

  static const String _defaultSupabaseUrl = 'https://xspeibmvkpgdfjmexefd.supabase.co';
  static const String _defaultSupabaseAnonKey = 'sb_publishable__F1xjOzhGFhK_LdwD_r-Tw_I161akMJ';
  // Retired projects: any counter still saved on one of these is moved to the current default.
  static const List<String> _retiredProjectRefs = ['megmcfgqaosmqzvlirbt', 'awnfbjvvvtdzcluekwjl'];

  bool _isServerModeEnabled = true;
  bool _isLanSyncEnabled = true;
  bool _bgSyncOnSave = true;
  AppSyncMode _syncMode = AppSyncMode.hybridCloud;
  String _supabaseUrl = _defaultSupabaseUrl;
  String _supabaseAnonKey = _defaultSupabaseAnonKey;
  String _storeBranchId = 'MAIN_STORE';
  String _terminalId = 'POS-01';
  String _computerName = '';
  String _machineUuid = '';
  bool _isTerminalConfigured = false;
  String _lastKnownEpoch = '';
  int _cloudDataPruningTimerYears = 3;
  bool _autoSyncEnabled = true;
  bool _isWiping = false;
  int _lastPingMs = 0;
  ServerConnectionStatus _status = ServerConnectionStatus.disconnected;
  String _lastErrorMessage = '';

  int get lastPingMs => _lastPingMs;
  bool get isServerModeEnabled => _isServerModeEnabled;
  bool get isLanSyncEnabled => _isLanSyncEnabled;
  bool get bgSyncOnSave => _bgSyncOnSave;
  String get lastKnownEpoch => _lastKnownEpoch;
  AppSyncMode get syncMode => _syncMode;
  bool get isPureCloud => _syncMode == AppSyncMode.pureCloud;
  String get supabaseUrl => cleanServerUrl(_supabaseUrl);
  String get supabaseAnonKey => _supabaseAnonKey;
  String get storeBranchId => _storeBranchId;
  String get terminalId => _terminalId;
  String get computerName => _computerName;
  String get machineUuid {
    if (_machineUuid.isEmpty) {
      _machineUuid = "MACH_${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(100000)}";
    }
    return _machineUuid;
  }
  bool get isTerminalConfigured => _isTerminalConfigured;
  bool get isWiping => _isWiping;

  Duration _serverTimeOffset = Duration.zero;
  bool _hasServerTimeSync = false;
  bool get hasServerTimeSync => _hasServerTimeSync;
  Duration get serverTimeOffset => _serverTimeOffset;
  DateTime get serverNowUtc => DateTime.now().toUtc().add(_serverTimeOffset);
  DateTime get serverIstNow => serverNowUtc.add(const Duration(hours: 5, minutes: 30));

  bool get isOfflineModeSelected =>
      _syncMode == AppSyncMode.offline ||
      _syncMode == AppSyncMode.lanOnly ||
      !_isServerModeEnabled;

  void _updateServerTimeFromIso(String? isoStr) {
    if (isoStr == null || isoStr.trim().isEmpty) return;
    final parsed = DateTime.tryParse(isoStr.trim());
    if (parsed != null) {
      _serverTimeOffset = parsed.toUtc().difference(DateTime.now().toUtc());
      _hasServerTimeSync = true;
    }
  }

  void _updateServerTimeFromHttpHeader(Map<String, String> headers) {
    try {
      final dateHdr = headers['date'] ?? headers['Date'];
      if (dateHdr != null && dateHdr.isNotEmpty) {
        final serverUtc = HttpDate.parse(dateHdr).toUtc();
        _serverTimeOffset = serverUtc.difference(DateTime.now().toUtc());
        _hasServerTimeSync = true;
      }
    } catch (_) {}
  }

  Future<bool> syncServerTime({Duration timeout = const Duration(seconds: 6)}) async {
    final cleanUrl = cleanServerUrl(_supabaseUrl);
    final cleanKey = _supabaseAnonKey.trim();
    if (cleanUrl.isEmpty || cleanKey.isEmpty || isOfflineModeSelected) return false;
    try {
      final sw = Stopwatch()..start();
      final uri = Uri.parse('$cleanUrl/rest/v1/rpc/fn_get_server_time');
      final res = await httpClient.post(uri, headers: restHeaders, body: '{}').timeout(timeout);
      sw.stop();
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body);
        if (decoded is String) {
          _updateServerTimeFromIso(decoded);
        } else if (decoded is Map && decoded['server_time'] != null) {
          _updateServerTimeFromIso(decoded['server_time'].toString());
        } else {
          _updateServerTimeFromHttpHeader(res.headers);
        }
        _lastPingMs = sw.elapsedMilliseconds;
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> setTerminalId(String id) async {
    final normalized = id.trim().toUpperCase();
    if (normalized.isEmpty) return;
    _terminalId = normalized;
    _isTerminalConfigured = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyTerminalId, _terminalId);
      await prefs.setBool(_keyTerminalConfigured, true);

      if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty && !isOfflineModeSelected) {
        final cleanUrl = cleanServerUrl(_supabaseUrl);
        final rpcUri = Uri.parse('$cleanUrl/rest/v1/rpc/fn_heartbeat_and_check_terminal');
        String hostName = _computerName;
        if (hostName.isEmpty && !kIsWeb) {
          try {
            hostName = Platform.localHostname;
          } catch (_) {}
        }
        unawaited(httpClient.post(
          rpcUri,
          headers: restHeaders,
          body: jsonEncode({
            'p_machine_id': machineUuid,
            'p_terminal_id': _terminalId,
            'p_branch_id': _storeBranchId,
            'p_computer_name': hostName,
          }),
        ).timeout(const Duration(seconds: 4)).catchError((_) => http.Response('', 500)));
      }
    } catch (_) {}
    notifyListeners();
  }

  void overrideTerminalId(String id) {
    if (id.trim().isEmpty) return;
    _terminalId = id.trim().toUpperCase();
    _machineUuid = "MACH_VIRTUAL_$_terminalId";
    _isTerminalConfigured = true;
    notifyListeners();
  }

  Future<void> setStoreBranchId(String branchId) async {
    _storeBranchId = branchId.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyStoreBranchId, _storeBranchId);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setLastKnownEpoch(String epoch) async {
    _lastKnownEpoch = epoch;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyLastKnownEpoch, epoch);
    } catch (e) {
      debugPrint('Error saving lastKnownEpoch: $e');
    }
  }

  Future<void> setBgSyncOnSave(bool enabled) async {
    _bgSyncOnSave = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keyBgSyncOnSave, enabled);
    } catch (e) {
      debugPrint('Error saving bgSyncOnSave: $e');
    }
    notifyListeners();
  }

  void setWiping(bool value) {
    _isWiping = value;
    if (value) {
      _status = ServerConnectionStatus.connected;
      _lastErrorMessage = '';
      notifyListeners();
    }
  }

  /// Pure Global Integer Sequence Guarantee:
  /// Entry numbers NEVER include PC/terminal prefixes (1, 2, 3...).
  /// The PC/Terminal ID (POS-01, POS-02, POS-03...) is stored in its own dedicated `terminal_id` column.
  String get terminalPrefix => '';

  String? _duplicateTerminalWarning;
  String? get duplicateTerminalWarning => _duplicateTerminalWarning;

  /// Verifies that other active computers on Supabase do not share the exact same Terminal ID.
  /// If a duplicate terminal ID is detected for another active machine_id, automatically assigns
  /// the next unused POS-XX slot so every PC keeps a distinct `terminal_id`.
  Future<String?> verifyDistinctTerminalId({
    List<Map<String, dynamic>>? activeComputers,
    String? currentTerminalId,
  }) async {
    final effectiveTerm = (currentTerminalId ?? _terminalId).trim().toUpperCase();
    if (effectiveTerm.isEmpty) {
      _duplicateTerminalWarning = "SETUP ISSUE: Terminal ID is missing! Each PC must have a unique Terminal ID.";
      notifyListeners();
      return _duplicateTerminalWarning;
    }

    try {
      List list;
      if (activeComputers != null) {
        list = activeComputers;
      } else {
        final cleanUrl = cleanServerUrl(_supabaseUrl);
        if (cleanUrl.isEmpty || _supabaseAnonKey.isEmpty || isOfflineModeSelected) return null;
        final uri = Uri.parse('$cleanUrl/rest/v1/active_computers?branch_id=eq.$_storeBranchId&select=machine_id,terminal_id,last_seen_at,last_seen');
        final response = await httpClient.get(uri, headers: restHeaders).timeout(const Duration(seconds: 5));
        if (response.statusCode == 200) {
          final decoded = jsonDecode(response.body);
          list = decoded is List ? decoded : [];
        } else {
          list = [];
        }
      }

      final nowUtc = serverNowUtc;
      final Set<String> activeOtherTerminals = {};
      bool conflictFound = false;

      for (var item in list) {
        final otherMachine = item['machine_id']?.toString().trim() ?? '';
        if (otherMachine.isEmpty || otherMachine == _machineUuid) continue;

        final lastSeenStr = item['last_seen_at']?.toString() ?? item['last_seen']?.toString() ?? '';
        final lastSeen = DateTime.tryParse(lastSeenStr)?.toUtc();
        if (lastSeen != null && nowUtc.difference(lastSeen).inMinutes > 10) continue;

        final otherTerm = item['terminal_id']?.toString().trim().toUpperCase() ?? '';
        if (otherTerm.isEmpty) continue;
        activeOtherTerminals.add(otherTerm);

        if (otherTerm == effectiveTerm) {
          conflictFound = true;
        }
      }

      if (conflictFound) {
        String newTermId = effectiveTerm;
        for (int n = 1; n <= 99; n++) {
          final candidate = 'POS-${n.toString().padLeft(2, '0')}';
          if (!activeOtherTerminals.contains(candidate)) {
            newTermId = candidate;
            break;
          }
        }
        if (newTermId != effectiveTerm) {
          await setTerminalId(newTermId);
          _duplicateTerminalWarning = "TERMINAL CONFLICT AUTO-RESOLVED: Another PC is using '$effectiveTerm'. Automatically assigned '$newTermId' to this PC.";
          AppLogger.instance.supabase(_duplicateTerminalWarning!);
          notifyListeners();
          return _duplicateTerminalWarning;
        }
      }

      _duplicateTerminalWarning = null;
    } catch (e) {
      debugPrint('verifyDistinctTerminalId notice: $e');
    }
    notifyListeners();
    return _duplicateTerminalWarning;
  }

  /// Registers this PC's `machine_id` with Supabase `fn_heartbeat_and_check_terminal`
  /// and resolves any `terminal_id` collision across concurrent PCs automatically.
  Future<void> autoLeaseTerminalFromServer() async {
    final cleanUrl = cleanServerUrl(_supabaseUrl);
    final cleanKey = _supabaseAnonKey.trim();
    if (cleanUrl.isEmpty || cleanKey.isEmpty || isOfflineModeSelected) return;

    final mId = machineUuid;
    String hostName = '';
    if (!kIsWeb) {
      try {
        hostName = Platform.localHostname;
      } catch (_) {}
    }
    if (hostName.isEmpty) {
      final safeEnd = mId.length > 6 ? mId.substring(mId.length - 6) : mId;
      hostName = 'PC-$safeEnd';
    }

    final uri = Uri.parse('$cleanUrl/rest/v1/rpc/fn_heartbeat_and_check_terminal');
    try {
      final response = await httpClient.post(
        uri,
        headers: restHeaders,
        body: jsonEncode({
          'p_machine_id': mId,
          'p_terminal_id': _terminalId,
          'p_branch_id': _storeBranchId,
          'p_computer_name': hostName,
        }),
      ).timeout(const Duration(seconds: 6));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final data = jsonDecode(response.body);
        if (data is Map && data['success'] == true) {
          final assignedTerm = data['terminal_id']?.toString().trim().toUpperCase() ?? '';
          final conflictDetected = data['conflict_detected'] == true;

          bool hasChanges = false;
          if (assignedTerm.isNotEmpty && assignedTerm != _terminalId && (conflictDetected || !_isTerminalConfigured)) {
            _terminalId = assignedTerm;
            _isTerminalConfigured = true;
            hasChanges = true;
            _duplicateTerminalWarning = data['message']?.toString();
          }
          if (hostName.isNotEmpty && hostName != _computerName) {
            _computerName = hostName;
            hasChanges = true;
          }

          if (hasChanges) {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString(_keyTerminalId, _terminalId);
            await prefs.setString(_keyComputerName, _computerName);
            await prefs.setBool(_keyTerminalConfigured, true);
            AppLogger.instance.supabase("TERMINAL SYNCED WITH SERVER: $_terminalId (${_computerName.isNotEmpty ? _computerName : hostName})");
            notifyListeners();
          }
        }
      } else {
        await verifyDistinctTerminalId();
      }
    } catch (e) {
      debugPrint('autoLeaseTerminalFromServer notice: $e');
      unawaited(verifyDistinctTerminalId());
    }
  }

  int get cloudDataPruningTimerYears => _cloudDataPruningTimerYears;
  bool get autoSyncEnabled => _autoSyncEnabled;
  ServerConnectionStatus get status => _status;
  String get lastErrorMessage => _lastErrorMessage;
  bool get isConnected => _status == ServerConnectionStatus.connected;

  /// Marks the server connection active after any successful live HTTP/REST request.
  void markServerActive({int? pingMs}) {
    if (pingMs != null && pingMs > 0) _lastPingMs = pingMs;
    _lastSuccessfulProbeTime = DateTime.now();
    if (_status != ServerConnectionStatus.connected) {
      _status = ServerConnectionStatus.connected;
      _lastErrorMessage = '';
      notifyListeners();
      SupabaseRealtimeService.instance.resumeSubscriptions();
      SupabaseSyncService.instance.initRealtimeListeners();
      unawaited(SupabaseRealtimeService.instance.ensureRealtimeListenersActive());
    }
  }

  http.Client? _persistentClient;

  /// High-performance persistent HTTP client for REST operations with Keep-Alive enabled
  http.Client get httpClient {
    _persistentClient ??= http.Client();
    return _persistentClient!;
  }

  /// Resets the persistent HTTP client (e.g. on URL change or network reset)
  void resetHttpClient() {
    try {
      _persistentClient?.close();
    } catch (_) {}
    _persistentClient = null;
  }

  /// Bearer token for REST/RPC calls: the signed-in terminal's user JWT when
  /// available, otherwise the publishable key (legacy behaviour, works only
  /// while the database still allows the anon role).
  String get bearerToken =>
      SupabaseAuthService.instance.accessToken ?? _supabaseAnonKey.trim();

  /// Standard HTTP headers for Supabase REST API requests
  Map<String, String> get restHeaders {
    return {
      'apikey': _supabaseAnonKey.trim(),
      'Authorization': 'Bearer $bearerToken',
      'Content-Type': 'application/json',
      'Accept-Encoding': 'gzip, deflate',
    };
  }

  /// Headers optimized for REST inserts and updates
  Map<String, String> get restMutationHeaders {
    return {
      'apikey': _supabaseAnonKey.trim(),
      'Authorization': 'Bearer $bearerToken',
      'Content-Type': 'application/json',
      'Prefer': 'return=minimal,resolution=merge-duplicates',
      'Accept-Encoding': 'gzip, deflate',
    };
  }

  static String cleanServerUrl(String rawUrl) {
    var clean = rawUrl.trim();
    // Strip accidental surrounding quotes
    if ((clean.startsWith('"') && clean.endsWith('"')) ||
        (clean.startsWith("'") && clean.endsWith("'"))) {
      clean = clean.substring(1, clean.length - 1).trim();
    }
    // Strip trailing slashes, backslashes, dots, and whitespace
    while (clean.endsWith('/') || clean.endsWith(r'\') || clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1).trim();
    }
    // Remove accidentally pasted paths like /rest/v1 or /auth/v1
    if (clean.toLowerCase().endsWith('/rest/v1')) {
      clean = clean.substring(0, clean.length - 8).trim();
    } else if (clean.toLowerCase().endsWith('/auth/v1')) {
      clean = clean.substring(0, clean.length - 8).trim();
    }
    while (clean.endsWith('/') || clean.endsWith(r'\') || clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1).trim();
    }
    // Auto prepend https:// if missing
    if (clean.isNotEmpty && !clean.startsWith('http://') && !clean.startsWith('https://')) {
      clean = 'https://$clean';
    }
    return clean;
  }

  /// Initializes persisted server configurations on app launch and auto-connects if enabled.
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _supabaseUrl = cleanServerUrl(prefs.getString(_keySupabaseUrl) ?? _defaultSupabaseUrl);
      _supabaseAnonKey = prefs.getString(_keySupabaseAnonKey) ?? _defaultSupabaseAnonKey;
      if (_supabaseUrl.isEmpty || _retiredProjectRefs.any(_supabaseUrl.contains)) {
        _supabaseUrl = _defaultSupabaseUrl;
        _supabaseAnonKey = _defaultSupabaseAnonKey;
        await prefs.setString(_keySupabaseUrl, _supabaseUrl);
        await prefs.setString(_keySupabaseAnonKey, _supabaseAnonKey);
      }
      if (_supabaseAnonKey.isEmpty || _supabaseAnonKey.length < 20) {
        _supabaseAnonKey = _defaultSupabaseAnonKey;
        await prefs.setString(_keySupabaseAnonKey, _supabaseAnonKey);
      }
      _storeBranchId = prefs.getString(_keyStoreBranchId) ?? 'MAIN_STORE';
      await SupabaseAuthService.instance.loadSaved();
      _machineUuid = prefs.getString(_keyMachineUuid) ?? '';
      if (_machineUuid.isEmpty) {
        _machineUuid = 'MACH_${DateTime.now().millisecondsSinceEpoch}_${(100000 + DateTime.now().microsecond % 900000)}';
        await prefs.setString(_keyMachineUuid, _machineUuid);
      }
      _isTerminalConfigured = prefs.getBool(_keyTerminalConfigured) ?? false;
      _computerName = prefs.getString(_keyComputerName) ?? '';
      var savedTerminal = prefs.getString(_keyTerminalId) ?? '';
      if (savedTerminal.isEmpty) {
        savedTerminal = 'POS-01';
        await prefs.setString(_keyTerminalId, savedTerminal);
      }
      _terminalId = savedTerminal;

      _cloudDataPruningTimerYears = prefs.getInt(_keyPruningTimerYears) ?? 3;
      _autoSyncEnabled = prefs.getBool(_keyAutoSync) ?? true;
      _isLanSyncEnabled = prefs.getBool(_keyLanSync) ?? true;
      _bgSyncOnSave = prefs.getBool(_keyBgSyncOnSave) ?? true;
      _lastKnownEpoch = prefs.getString(_keyLastKnownEpoch) ?? '';

      // Always auto-enable Server Mode on startup whenever credentials exist
      _isServerModeEnabled = _supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty;
      await prefs.setBool(_keyServerMode, _isServerModeEnabled);

      // Restore saved sync mode if valid
      final savedSyncIdx = prefs.getInt(_keySyncMode);
      if (savedSyncIdx != null && savedSyncIdx >= 0 && savedSyncIdx < AppSyncMode.values.length) {
        _syncMode = AppSyncMode.values[savedSyncIdx];
      } else {
        _syncMode = _isServerModeEnabled ? AppSyncMode.hybridCloud : (_isLanSyncEnabled ? AppSyncMode.lanOnly : AppSyncMode.offline);
      }

      if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
        _status = ServerConnectionStatus.connecting;
        notifyListeners();

        // Auto connect on software startup with Server Mode enabled
        unawaited(connectServer(
          url: _supabaseUrl,
          anonKey: _supabaseAnonKey,
          branchId: _storeBranchId,
          enableMode: true,
          silent: false,
        ));
      } else {
        _status = ServerConnectionStatus.disconnected;
        notifyListeners();
      }
      _startConnectionWatchdog();
    } catch (e) {
      debugPrint('ServerConfigService init error: $e');
      _status = ServerConnectionStatus.error;
      _lastErrorMessage = e.toString();
      notifyListeners();
    }
  }

  /// Sets the sync architecture mode (Offline, LAN Only, Hybrid Cloud, Pure Cloud Live)
  Future<void> setSyncMode(AppSyncMode mode) async {
    _syncMode = mode;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_keySyncMode, mode.index);

      switch (mode) {
        case AppSyncMode.offline:
          _isLanSyncEnabled = false;
          _isServerModeEnabled = false;
          await prefs.setBool(_keyLanSync, false);
          await prefs.setBool(_keyServerMode, false);
          _reconnectWatchdogTimer?.cancel();
          _status = ServerConnectionStatus.disconnected;
          SupabaseSyncService.instance.stopRealtimeListeners();
          break;
        case AppSyncMode.lanOnly:
          _isLanSyncEnabled = true;
          _isServerModeEnabled = false;
          await prefs.setBool(_keyLanSync, true);
          await prefs.setBool(_keyServerMode, false);
          _reconnectWatchdogTimer?.cancel();
          _status = ServerConnectionStatus.disconnected;
          SupabaseSyncService.instance.stopRealtimeListeners();
          break;
        case AppSyncMode.hybridCloud:
        case AppSyncMode.pureCloud:
          _isLanSyncEnabled = true;
          _isServerModeEnabled = true;
          await prefs.setBool(_keyLanSync, true);
          await prefs.setBool(_keyServerMode, true);
          if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
            unawaited(connectServer(
              url: _supabaseUrl,
              anonKey: _supabaseAnonKey,
              branchId: _storeBranchId,
              enableMode: true,
              silent: true,
            ));
          }
          break;
      }
    } catch (e) {
      debugPrint('Error setting sync mode: $e');
    }
    notifyListeners();
  }

  /// Toggles LAN UDP broadcast local sync.
  Future<void> setLanSyncEnabled(bool enabled) async {
    _isLanSyncEnabled = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keyLanSync, enabled);
      _updateSyncModeFromToggles();
    } catch (e) {
      debugPrint('Error saving LAN sync setting: $e');
    }
    notifyListeners();
  }

  void _updateSyncModeFromToggles() {
    if (_isServerModeEnabled && _isLanSyncEnabled) {
      _syncMode = AppSyncMode.hybridCloud;
    } else if (_isLanSyncEnabled) {
      _syncMode = AppSyncMode.lanOnly;
    } else {
      _syncMode = AppSyncMode.offline;
    }
  }

  Timer? _reconnectWatchdogTimer;
  Future<bool>? _inFlightCheck;
  DateTime? _lastSuccessfulProbeTime;

  /// Strict live reachability verification (never trusts a stale cached status).
  /// Used before ANY Save / Edit / Delete / Import / Merge mutation to enforce Offline Read-Only Mode.
  Future<bool> checkLiveReachability({Duration timeout = const Duration(seconds: 12)}) async {
    if (_isWiping) return false;
    if (isOfflineModeSelected) {
      if (_status != ServerConnectionStatus.disconnected) {
        _status = ServerConnectionStatus.disconnected;
        _lastErrorMessage = "You're in offline mode.";
        notifyListeners();
      }
      return false;
    }

    final cleanUrl = cleanServerUrl(_supabaseUrl);
    final cleanKey = _supabaseAnonKey.trim();
    if (cleanUrl.isEmpty || cleanKey.isEmpty) {
      _status = ServerConnectionStatus.disconnected;
      _lastErrorMessage = 'Server URL or API key is missing.';
      notifyListeners();
      return false;
    }

    final wasConnected = _status == ServerConnectionStatus.connected;

    // 1. Live RPC ping + Server Time Sync
    try {
      final sw = Stopwatch()..start();
      final rpcUri = Uri.parse('$cleanUrl/rest/v1/rpc/fn_get_server_time');
      final res = await httpClient.post(rpcUri, headers: restHeaders, body: '{}').timeout(timeout);
      sw.stop();

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(res.body);
        if (decoded is String) {
          _updateServerTimeFromIso(decoded);
        } else if (decoded is Map && decoded['server_time'] != null) {
          _updateServerTimeFromIso(decoded['server_time'].toString());
        } else {
          _updateServerTimeFromHttpHeader(res.headers);
        }
        _lastPingMs = sw.elapsedMilliseconds;
        _lastSuccessfulProbeTime = DateTime.now();
        if (!wasConnected || _lastErrorMessage.isNotEmpty) {
          _status = ServerConnectionStatus.connected;
          _lastErrorMessage = '';
          notifyListeners();
          SupabaseRealtimeService.instance.resumeSubscriptions();
          SupabaseSyncService.instance.initRealtimeListeners();
          unawaited(SupabaseRealtimeService.instance.ensureRealtimeListenersActive());
        }
        return true;
      }

      if (res.statusCode == 401 || res.statusCode == 403) {
        _status = ServerConnectionStatus.error;
        _lastErrorMessage = 'HTTP ${res.statusCode} Unauthorized: Invalid Supabase API key.';
        notifyListeners();
        return false;
      }
    } catch (e) {
      final eStr = e.toString().toLowerCase();
      if (e is TimeoutException || eStr.contains('timeout') || eStr.contains('socketexception') || eStr.contains('failed host lookup') || eStr.contains('network is unreachable') || eStr.contains('11001')) {
        _status = ServerConnectionStatus.error;
        _lastErrorMessage = "You're in offline: Server unreachable.";
        notifyListeners();
        return false;
      }
    }

    // 2. Fallback REST probe (e.g. if fn_get_server_time isn't deployed yet)
    final isAlive = await testConnection(cleanUrl, cleanKey, timeout: timeout);
    if (isAlive) {
      _lastSuccessfulProbeTime = DateTime.now();
      if (!wasConnected) {
        SupabaseRealtimeService.instance.resumeSubscriptions();
        SupabaseSyncService.instance.initRealtimeListeners();
        unawaited(SupabaseRealtimeService.instance.ensureRealtimeListenersActive());
      }
      return true;
    }

    return false;
  }

  /// Verifies live Supabase reachability and shows an explicit "You're in offline" popup if offline.
  /// Returns true ONLY when the server responded live; false blocks the mutation.
  Future<bool> verifyLiveConnectionOrWarn(
    BuildContext? context, {
    Duration timeout = const Duration(seconds: 12),
    String actionLabel = 'Save / Edit / Delete',
  }) async {
    final ok = await checkLiveReachability(timeout: timeout);
    if (ok) return true;

    if (context != null && context.mounted) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.cloud_off_rounded, color: Colors.red),
              SizedBox(width: 8),
              Text("You're in offline"),
            ],
          ),
          content: Text(
            "You're in offline.\n\n"
            "Live Supabase server connection is required for $actionLabel. "
            "No changes were saved. Please reconnect to the live server and try again.",
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
    return false;
  }

  /// Fast manual / on-demand probe that checks connection immediately without waiting for watchdog
  Future<bool> checkConnectionNow({Duration timeout = const Duration(seconds: 3)}) async {
    if (_isWiping) return false;
    if (!isPureCloud && !_isServerModeEnabled) return false;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return false;

    // Cooldown guard: if already connected and probed successfully within the last 5s, reuse status
    if (_status == ServerConnectionStatus.connected && _lastSuccessfulProbeTime != null) {
      if (DateTime.now().difference(_lastSuccessfulProbeTime!).inSeconds < 5) {
        return true;
      }
    }

    if (_inFlightCheck != null) {
      return _inFlightCheck!;
    }

    _inFlightCheck = _runProbe(timeout: timeout);
    try {
      return await _inFlightCheck!;
    } finally {
      _inFlightCheck = null;
    }
  }

  Future<bool> _runProbe({required Duration timeout}) async {
    final wasConnected = _status == ServerConnectionStatus.connected;
    final isAlive = await testConnection(_supabaseUrl, _supabaseAnonKey, timeout: timeout);
    if (isAlive) {
      _lastSuccessfulProbeTime = DateTime.now();
      if (!wasConnected) {
        _status = ServerConnectionStatus.connected;
        _lastErrorMessage = '';
        notifyListeners();
        SupabaseRealtimeService.instance.resumeSubscriptions();
        SupabaseSyncService.instance.initRealtimeListeners();
        unawaited(SupabaseRealtimeService.instance.ensureRealtimeListenersActive());
        SupabaseSyncService.instance.triggerInstantSync();
        unawaited(DeltaSyncService.instance.triggerReconnectionCatchupSync());
      }
    } else {
      if (wasConnected) {
        _status = ServerConnectionStatus.error;
        notifyListeners();
      }
    }
    _scheduleWatchdogTick();
    return isAlive;
  }

  void _scheduleWatchdogTick() {
    _reconnectWatchdogTimer?.cancel();
    if (_isWiping) return;
    if (!isPureCloud && !_isServerModeEnabled) return;
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) return;

    final Duration interval = (_status == ServerConnectionStatus.connected)
        ? const Duration(seconds: 25)
        : const Duration(seconds: 4);

    _reconnectWatchdogTimer = Timer(interval, () async {
      final probeTimeout = (_status == ServerConnectionStatus.connected)
          ? const Duration(seconds: 4)
          : const Duration(seconds: 6);
      await checkConnectionNow(timeout: probeTimeout);
    });
  }

  void stopWatchdog() {
    _reconnectWatchdogTimer?.cancel();
    _reconnectWatchdogTimer = null;
  }

  void _startConnectionWatchdog() {
    _reconnectWatchdogTimer?.cancel();

    // Quick startup retries at 2s and 6s if initial connection attempt didn't succeed immediately
    for (var delaySeconds in [2, 6]) {
      Future.delayed(Duration(seconds: delaySeconds), () async {
        if (_isWiping || !_isServerModeEnabled) return;
        if (_supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty) {
          if (_status != ServerConnectionStatus.connected) {
            await checkConnectionNow(timeout: const Duration(seconds: 5));
          }
        }
      });
    }

    _scheduleWatchdogTick();
  }

  /// Sets the cloud data retention / pruning timer in years (0 = disabled/keep all).
  Future<void> setCloudDataPruningTimerYears(int years) async {
    _cloudDataPruningTimerYears = years;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_keyPruningTimerYears, years);
    } catch (e) {
      debugPrint('Error saving pruning timer: $e');
    }
    notifyListeners();
  }

  /// Sets whether automatic background cloud sync is enabled.
  Future<void> setAutoSyncEnabled(bool enabled) async {
    _autoSyncEnabled = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keyAutoSync, enabled);
    } catch (e) {
      debugPrint('Error saving auto sync setting: $e');
    }
    notifyListeners();
  }

  /// Saves settings and connects or reconnects to the specified Supabase instance dynamically.
  Future<bool> connectServer({
    required String url,
    required String anonKey,
    String branchId = 'MAIN_STORE',
    required bool enableMode,
    bool silent = false,
  }) async {
    _status = ServerConnectionStatus.connecting;
    _lastErrorMessage = '';
    if (!silent) notifyListeners();

    final cleanUrl = cleanServerUrl(url);
    final cleanKey = anonKey.trim();
    final cleanBranch = branchId.trim().isEmpty ? 'MAIN_STORE' : branchId.trim();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keyServerMode, enableMode);
      await prefs.setString(_keySupabaseUrl, cleanUrl);
      await prefs.setString(_keySupabaseAnonKey, cleanKey);
      await prefs.setString(_keyStoreBranchId, cleanBranch);

      _isServerModeEnabled = enableMode;
      _supabaseUrl = cleanUrl;
      _supabaseAnonKey = cleanKey;
      _storeBranchId = cleanBranch;
      resetHttpClient();

      if (!enableMode || cleanUrl.isEmpty || cleanKey.isEmpty) {
        _reconnectWatchdogTimer?.cancel();
        _status = ServerConnectionStatus.disconnected;
        SupabaseSyncService.instance.stopRealtimeListeners();
        notifyListeners();
        return true;
      }

      // Sign this terminal in (no-op when no credentials are saved), so the
      // ping and all later calls carry a per-branch user token.
      await SupabaseAuthService.instance.ensureSignedIn();

      // Verify connection via quick REST ping
      final bool isAlive = await testConnection(cleanUrl, cleanKey);
      if (isAlive) {
        _status = ServerConnectionStatus.connected;
        _lastErrorMessage = '';
        SupabaseRealtimeService.instance.resumeSubscriptions();
        AppLogger.instance.supabase("SERVER CONNECTED successfully. Branch: $_storeBranchId, URL: $cleanUrl");
        unawaited(autoLeaseTerminalFromServer());
      } else {
        _status = ServerConnectionStatus.error;
        if (_lastErrorMessage.isEmpty) {
          _lastErrorMessage = 'Server reached, but returned invalid response.';
        }
        AppLogger.instance.supabase("SERVER DISCONNECTED / ERROR: $_lastErrorMessage ($cleanUrl)", level: LogLevel.error);
        SupabaseRealtimeService.instance.pauseSubscriptions();
        SupabaseRealtimeService.instance.disposeAllChannelsOnly();
      }
    } catch (e) {
      _status = ServerConnectionStatus.error;
      _lastErrorMessage = 'Failed to connect: $e';
      AppLogger.instance.supabase("SERVER DISCONNECTED / CONNECTION ERROR", details: e.toString(), level: LogLevel.error);
      debugPrint('Supabase connection error: $e');
      SupabaseRealtimeService.instance.pauseSubscriptions();
      SupabaseRealtimeService.instance.disposeAllChannelsOnly();
    }

    notifyListeners();
    return _status == ServerConnectionStatus.connected;
  }

  /// Disables server mode and returns the application to local-only standalone operation.
  Future<void> disableServerMode() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyServerMode, false);
    _isServerModeEnabled = false;
    _reconnectWatchdogTimer?.cancel();
    _status = ServerConnectionStatus.disconnected;
    _lastErrorMessage = '';
    SupabaseSyncService.instance.stopRealtimeListeners();
    notifyListeners();
  }

  /// Tests connection latency and health for a given Supabase URL and Key.
  /// Tests connection latency and health for a given Supabase URL and Key.
  Future<bool> testConnection(
    String url,
    String anonKey, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (_isWiping) return true;
    _lastErrorMessage = '';
    final cleanUrl = cleanServerUrl(url);
    var cleanKey = anonKey.trim();
    if ((cleanKey.startsWith('"') && cleanKey.endsWith('"')) ||
        (cleanKey.startsWith("'") && cleanKey.endsWith("'"))) {
      cleanKey = cleanKey.substring(1, cleanKey.length - 1).trim();
    }

    if (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://')) {
      const newMsg = 'Invalid URL format (must start with https://)';
      if (_status != ServerConnectionStatus.error || _lastErrorMessage != newMsg) {
        _lastErrorMessage = newMsg;
        _status = ServerConnectionStatus.error;
        notifyListeners();
      }
      return false;
    }

    if (cleanKey.isEmpty) {
      const newMsg = 'API Key is missing. Please enter your Supabase anon key.';
      if (_status != ServerConnectionStatus.error || _lastErrorMessage != newMsg) {
        _lastErrorMessage = newMsg;
        _status = ServerConnectionStatus.error;
        notifyListeners();
      }
      return false;
    }

    final headers = {
      'apikey': cleanKey,
      'Authorization': 'Bearer ${SupabaseAuthService.instance.accessToken ?? cleanKey}',
    };

    // 1. Primary Health Check: Test the database REST endpoint directly
    // This directly confirms database connectivity, API key validity, PostgREST operation,
    // and works reliably with BOTH legacy JWT anon keys and new sb_publishable keys.
    try {
      final sw = Stopwatch()..start();
      final tableUri = Uri.parse('$cleanUrl/rest/v1/product_master?select=id&limit=1');
      final res = await http.get(tableUri, headers: headers).timeout(timeout);
      sw.stop();

      debugPrint('Supabase REST connection check status code: ${res.statusCode} (${sw.elapsedMilliseconds}ms)');

      if (res.statusCode >= 200 && res.statusCode < 300) {
        _lastPingMs = sw.elapsedMilliseconds;
        _updateServerTimeFromHttpHeader(res.headers);
        if (_status != ServerConnectionStatus.connected || _lastErrorMessage.isNotEmpty) {
          _status = ServerConnectionStatus.connected;
          _lastErrorMessage = '';
          notifyListeners();
        }
        return true;
      }

      // If REST returns 401 or 403, key is invalid or RLS blocked
      if (res.statusCode == 401 || res.statusCode == 403) {
        String newError = 'HTTP ${res.statusCode} Unauthorized: Invalid API Key. Please verify your Supabase anon key.';
        if (res.body.contains('permission denied') || res.body.contains('42501')) {
          newError = 'Database Permission Error (42501): The "anon" role lacks permissions on Supabase.';
        }
        if (_status != ServerConnectionStatus.error || _lastErrorMessage != newError) {
          _status = ServerConnectionStatus.error;
          _lastErrorMessage = newError;
          notifyListeners();
        }
        return false;
      }
    } catch (e) {
      debugPrint('Primary REST probe notice: $e');
      // If primary probe timed out or threw, try secondary fallbacks below
    }

    // 2. Secondary fallback: Test sales_invoices endpoint
    try {
      final sw = Stopwatch()..start();
      final tableUri = Uri.parse('$cleanUrl/rest/v1/sales_invoices?select=entry_no&limit=1');
      final res = await http.get(tableUri, headers: headers).timeout(timeout);
      sw.stop();

      if (res.statusCode >= 200 && res.statusCode < 300) {
        _lastPingMs = sw.elapsedMilliseconds;
        if (_status != ServerConnectionStatus.connected || _lastErrorMessage.isNotEmpty) {
          _status = ServerConnectionStatus.connected;
          _lastErrorMessage = '';
          notifyListeners();
        }
        return true;
      }
    } catch (_) {}

    // 3. Tertiary fallback: /auth/v1/settings
    try {
      final sw = Stopwatch()..start();
      final uri = Uri.parse('$cleanUrl/auth/v1/settings');
      final res = await http.get(uri, headers: headers).timeout(timeout);
      sw.stop();

      if (res.statusCode >= 200 && res.statusCode < 300) {
        _lastPingMs = sw.elapsedMilliseconds;
        if (_status != ServerConnectionStatus.connected || _lastErrorMessage.isNotEmpty) {
          _status = ServerConnectionStatus.connected;
          _lastErrorMessage = '';
          notifyListeners();
        }
        return true;
      }

      String newError = 'HTTP ${res.statusCode}: Connection failed.';
      if (res.statusCode == 401 || res.statusCode == 403) {
        newError = 'HTTP ${res.statusCode} Unauthorized: Invalid API Key. Please verify your Supabase anon key.';
      } else if (res.statusCode == 404) {
        newError = 'HTTP 404: Incorrect Supabase URL or project path.';
      } else if (res.statusCode >= 500) {
        newError = 'HTTP ${res.statusCode}: Server or database error/starting up.';
      }

      if (_status != ServerConnectionStatus.error || _lastErrorMessage != newError) {
        _status = ServerConnectionStatus.error;
        _lastErrorMessage = newError;
        notifyListeners();
      }
      return false;
    } catch (e) {
      debugPrint('Supabase connection attempt error: $e');
      String newError = 'Connection Failed: $e';
      final eStr = e.toString().toLowerCase();
      if (eStr.contains('11001') || eStr.contains('failed host lookup') || eStr.contains('socketexception') || eStr.contains('network is unreachable')) {
        newError = 'Internet Disconnected: Unable to reach host or no internet connection.';
      } else if (e is TimeoutException || eStr.contains('timeout')) {
        newError = 'Server Timeout: Cloud server is taking too long to respond.';
      } else {
        newError = 'Server Connection Error: $e';
      }

      if (_status != ServerConnectionStatus.error || _lastErrorMessage != newError) {
        _status = ServerConnectionStatus.error;
        _lastErrorMessage = newError;
        notifyListeners();
      }
      return false;
    }
  }
}
