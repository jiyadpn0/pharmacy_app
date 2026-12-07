import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/app_logger.dart';
import 'server_config_service.dart';

/// Signs this terminal in to Supabase Auth (email + password) and keeps a
/// fresh access token (JWT) available synchronously for REST / RPC / realtime.
///
/// Why: once the database is locked down with per-branch RLS policies
/// (`branch_id = current_branch_id()`), the shared publishable key alone is
/// not enough. Each terminal must present a user JWT whose
/// `app_metadata.branch_id` matches the rows it may touch.
///
/// Safe rollout: if no credentials are saved, or sign-in fails, callers fall
/// back to the publishable key (the legacy behaviour), so an updated app keeps
/// working against a database that is not yet locked down.
class SupabaseAuthService {
  SupabaseAuthService._();
  static final SupabaseAuthService instance = SupabaseAuthService._();

  static const String _keyEmail = 'supabase_auth_email';
  static const String _keyPassword = 'supabase_auth_password';

  String _email = '';
  String _password = '';
  String? _accessToken;
  String? _refreshToken;
  DateTime? _expiresAt;
  Timer? _refreshTimer;
  Future<bool>? _inFlight;
  String lastError = '';

  /// Notifies realtime (and anyone else) whenever the token changes.
  final ValueNotifier<String?> tokenNotifier = ValueNotifier<String?>(null);

  String get email => _email;
  bool get hasCredentials => _email.isNotEmpty && _password.isNotEmpty;

  /// A user JWT that is still valid for at least 30 more seconds, else null.
  String? get accessToken {
    final token = _accessToken;
    final exp = _expiresAt;
    if (token == null || exp == null) return null;
    if (DateTime.now().isAfter(exp.subtract(const Duration(seconds: 30)))) {
      return null;
    }
    return token;
  }

  bool get isSignedIn => accessToken != null;

  /// Loads saved credentials. Does not touch the network.
  ///
  /// NOTE: credentials live in SharedPreferences (plain text on this PC).
  /// Use a dedicated low-privilege Auth user per terminal, never an owner login,
  /// so a leaked PC can be cut off by disabling that single user.
  Future<void> loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _email = prefs.getString(_keyEmail) ?? '';
      _password = prefs.getString(_keyPassword) ?? '';
    } catch (e) {
      AppLogger.instance.supabase('Auth: failed to load saved credentials', details: e.toString(), level: LogLevel.warning);
    }
  }

  Future<void> saveCredentials(String email, String password) async {
    _email = email.trim();
    _password = password;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyEmail, _email);
      await prefs.setString(_keyPassword, _password);
    } catch (e) {
      AppLogger.instance.supabase('Auth: failed to save credentials', details: e.toString(), level: LogLevel.warning);
    }
    // New credentials invalidate any existing session.
    _clearSession();
  }

  Future<void> signOut() async {
    _email = '';
    _password = '';
    _clearSession();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyEmail);
      await prefs.remove(_keyPassword);
    } catch (_) {}
  }

  void _clearSession() {
    _accessToken = null;
    _refreshToken = null;
    _expiresAt = null;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    tokenNotifier.value = null;
  }

  /// Signs in if credentials exist and there is no valid token. Returns true
  /// when a valid token is available afterwards. Never throws.
  Future<bool> ensureSignedIn() {
    if (isSignedIn) return Future.value(true);
    if (!hasCredentials) return Future.value(false);
    // Coalesce concurrent callers into one network request.
    return _inFlight ??= _signInOrRefresh().whenComplete(() => _inFlight = null);
  }

  /// Explicit sign-in used by the settings screen "Test sign-in" button.
  Future<bool> signInWith(String email, String password) async {
    await saveCredentials(email, password);
    return ensureSignedIn();
  }

  Future<bool> _signInOrRefresh() async {
    if (_refreshToken != null) {
      final ok = await _request('refresh_token', {'refresh_token': _refreshToken});
      if (ok) return true;
    }
    return _request('password', {'email': _email, 'password': _password});
  }

  Future<bool> _request(String grantType, Map<String, dynamic> body) async {
    final config = ServerConfigService.instance;
    final url = ServerConfigService.cleanServerUrl(config.supabaseUrl);
    final anonKey = config.supabaseAnonKey.trim();
    if (url.isEmpty || anonKey.isEmpty) {
      lastError = 'Supabase URL or API key missing.';
      return false;
    }
    try {
      final res = await http
          .post(
            Uri.parse('$url/auth/v1/token?grant_type=$grantType'),
            headers: {'apikey': anonKey, 'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final token = data['access_token'] as String?;
        if (token == null || token.isEmpty) {
          lastError = 'Sign-in response had no access token.';
          return false;
        }
        _accessToken = token;
        _refreshToken = data['refresh_token'] as String?;
        final secs = (data['expires_in'] as num?)?.toInt() ?? 3600;
        _expiresAt = DateTime.now().add(Duration(seconds: secs));
        lastError = '';
        _scheduleRefresh(secs);
        tokenNotifier.value = token;
        AppLogger.instance.supabase('Auth: signed in as $_email (token valid ${secs}s)');
        return true;
      }

      String msg = 'HTTP ${res.statusCode}';
      try {
        final err = jsonDecode(res.body);
        if (err is Map) {
          msg = (err['error_description'] ?? err['msg'] ?? err['message'] ?? msg).toString();
        }
      } catch (_) {}
      lastError = msg;
      if (grantType == 'refresh_token') {
        // Refresh token rejected: drop it so the caller retries with password.
        _refreshToken = null;
      } else {
        AppLogger.instance.supabase('Auth: sign-in failed', details: msg, level: LogLevel.warning);
      }
      return false;
    } catch (e) {
      lastError = 'Network error: $e';
      return false;
    }
  }

  void _scheduleRefresh(int expiresInSecs) {
    _refreshTimer?.cancel();
    // Refresh at 80% of lifetime (min 30s) so requests never carry an expired token.
    final wait = Duration(seconds: (expiresInSecs * 0.8).round().clamp(30, 86400));
    _refreshTimer = Timer(wait, () async {
      final ok = await _signInOrRefresh();
      if (!ok) {
        // Retry soon; token will lapse and callers fall back to the anon key.
        _refreshTimer = Timer(const Duration(seconds: 60), () => ensureSignedIn());
      }
    });
  }

  void dispose() {
    _refreshTimer?.cancel();
  }
}
