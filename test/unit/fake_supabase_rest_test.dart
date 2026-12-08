import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../support/fake_supabase_rest.dart';

/// The fake Supabase used by the sandbox tests must behave like the real REST interface for
/// the few operations the tests rely on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSupabaseRest fake;
  HttpOverrides? saved;
  final json = {'Content-Type': 'application/json', 'Prefer': 'return=representation'};

  setUp(() async {
    saved = HttpOverrides.current;
    HttpOverrides.global = null; // flutter_test blocks real sockets by default; loopback is fine
    fake = await FakeSupabaseRest.start();
  });

  tearDown(() async {
    await fake.close();
    HttpOverrides.global = saved;
  });

  test('insert then read back with equals filters and select', () async {
    final post = await http.post(Uri.parse('${fake.url}/rest/v1/product_master'),
        headers: json, body: jsonEncode({'id': 'P1', 'product_name': 'A', 'branch_id': 'B1'}));
    expect(post.statusCode, 201);
    expect(jsonDecode(post.body), hasLength(1));
    await http.post(Uri.parse('${fake.url}/rest/v1/product_master'),
        headers: json, body: jsonEncode({'id': 'P2', 'product_name': 'B', 'branch_id': 'B2'}));

    final get = await http.get(Uri.parse('${fake.url}/rest/v1/product_master?branch_id=eq.B1&select=id,product_name'));
    expect(get.statusCode, 200);
    final rows = jsonDecode(get.body) as List;
    expect(rows, [
      {'id': 'P1', 'product_name': 'A'}
    ]);
    expect(get.headers['content-range'], '0-0/1');
  });

  test('count header is 0 for nothing and the total for many', () async {
    final none = await http.get(Uri.parse('${fake.url}/rest/v1/patients?select=id&limit=1'));
    expect(none.statusCode, 200);
    expect(none.headers['content-range'], '*/0');
    for (var i = 0; i < 3; i++) {
      await http.post(Uri.parse('${fake.url}/rest/v1/patients'), headers: json, body: jsonEncode({'id': 'X$i'}));
    }
    final some = await http.get(Uri.parse('${fake.url}/rest/v1/patients?select=id&limit=1'));
    expect(some.headers['content-range'], '0-0/3');
  });

  test('patch changes only the matching rows, delete removes only them', () async {
    for (final id in ['1', '2']) {
      await http.post(Uri.parse('${fake.url}/rest/v1/sales_invoices'),
          headers: json, body: jsonEncode({'invoice_no': id, 'branch_id': 'B', 'customer_name': 'old'}));
    }
    final patch = await http.patch(Uri.parse('${fake.url}/rest/v1/sales_invoices?invoice_no=eq.1&branch_id=eq.B'),
        headers: json, body: jsonEncode({'customer_name': 'new'}));
    expect(patch.statusCode, 200);
    var all = jsonDecode((await http.get(Uri.parse('${fake.url}/rest/v1/sales_invoices'))).body) as List;
    expect(all.firstWhere((r) => r['invoice_no'] == '1')['customer_name'], 'new');
    expect(all.firstWhere((r) => r['invoice_no'] == '2')['customer_name'], 'old');

    final del = await http.delete(Uri.parse('${fake.url}/rest/v1/sales_invoices?invoice_no=eq.1&branch_id=eq.B'));
    expect(del.statusCode, 204);
    all = jsonDecode((await http.get(Uri.parse('${fake.url}/rest/v1/sales_invoices'))).body) as List;
    expect(all.map((r) => r['invoice_no']), ['2']);
  });

  test('the connection probe the app uses succeeds, unknown paths are 404', () async {
    final probe = await http.get(Uri.parse('${fake.url}/rest/v1/product_master?select=id&limit=1'));
    expect(probe.statusCode, 200);
    expect((await http.get(Uri.parse('${fake.url}/auth/v1/settings'))).statusCode, 200);
    expect((await http.get(Uri.parse('${fake.url}/nothing'))).statusCode, 404);
  });

  test('realtime websocket answers a Phoenix join', () async {
    final ws = await WebSocket.connect('ws://127.0.0.1:${Uri.parse(fake.url).port}/realtime/v1/websocket');
    ws.add(jsonEncode(['1', '1', 'realtime:public:sales_invoices', 'phx_join', {}]));
    final reply = jsonDecode(await ws.first as String) as List;
    expect(reply[3], 'phx_reply');
    expect((reply[4] as Map)['status'], 'ok');
    await ws.close();
  });
}
