import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pharmacy_app/services/server_config_service.dart';
import 'package:pharmacy_app/services/supabase_auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SupabaseAuthService.instance.signOut();
  });

  test('falls back to the publishable key when not signed in', () {
    final config = ServerConfigService.instance;
    expect(SupabaseAuthService.instance.accessToken, isNull);
    expect(config.restHeaders['Authorization'], 'Bearer ${config.supabaseAnonKey.trim()}');
  });

  test('no credentials means no network call and no token', () async {
    var calls = 0;
    final ok = await http.runWithClient(
      () => SupabaseAuthService.instance.ensureSignedIn(),
      () => MockClient((_) async {
        calls++;
        return http.Response('{}', 200);
      }),
    );
    expect(ok, isFalse);
    expect(calls, 0);
  });

  test('password sign-in stores the token and headers use it', () async {
    final ok = await http.runWithClient(
      () => SupabaseAuthService.instance.signInWith('counter1@shop.test', 'pw-123456'),
      () => MockClient((req) async {
        expect(req.url.path, '/auth/v1/token');
        expect(req.url.queryParameters['grant_type'], 'password');
        expect(req.headers['apikey'], isNotEmpty);
        expect(jsonDecode(req.body)['email'], 'counter1@shop.test');
        return http.Response(
          jsonEncode({'access_token': 'jwt.abc.def', 'refresh_token': 'r1', 'expires_in': 3600}),
          200,
        );
      }),
    );
    expect(ok, isTrue);
    expect(SupabaseAuthService.instance.accessToken, 'jwt.abc.def');
    expect(ServerConfigService.instance.restHeaders['Authorization'], 'Bearer jwt.abc.def');
    expect(ServerConfigService.instance.restMutationHeaders['Authorization'], 'Bearer jwt.abc.def');
  });

  test('wrong password reports the server error and keeps the anon fallback', () async {
    final ok = await http.runWithClient(
      () => SupabaseAuthService.instance.signInWith('counter1@shop.test', 'bad'),
      () => MockClient((_) async => http.Response(
            jsonEncode({'error_description': 'Invalid login credentials'}),
            400,
          )),
    );
    expect(ok, isFalse);
    expect(SupabaseAuthService.instance.lastError, 'Invalid login credentials');
    expect(SupabaseAuthService.instance.accessToken, isNull);
  });

  test('an already expired token is not used', () async {
    await http.runWithClient(
      () => SupabaseAuthService.instance.signInWith('a@b.test', 'x'),
      () => MockClient((_) async => http.Response(
            jsonEncode({'access_token': 'old', 'refresh_token': 'r', 'expires_in': 5}),
            200,
          )),
    );
    // expires_in 5s is inside the 30s safety margin, so it must not be served.
    expect(SupabaseAuthService.instance.accessToken, isNull);
  });
}
