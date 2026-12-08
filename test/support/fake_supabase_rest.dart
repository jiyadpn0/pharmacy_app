import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A tiny in-memory stand-in for the parts of Supabase (PostgREST + Realtime) that the sandbox
/// tests use, served on 127.0.0.1. Tests point the app and their own HTTP calls at [url], so they
/// no longer need the internet or a real Supabase project.
///
/// Supported: GET/HEAD with `col=eq.x`, `col=in.(a,b)`, `select=a,b`, `limit`, `offset`
/// and a `content-range` header (row counts); POST insert (object or list) with
/// `Prefer: return=representation`; PATCH and DELETE with the same filters;
/// `/auth/v1/settings`; `/rest/v1/rpc/*`; and a WebSocket that answers Phoenix joins and heartbeats.
class FakeSupabaseRest {
  FakeSupabaseRest._(this._server) {
    _server.listen(_handle);
  }

  final HttpServer _server;

  /// table name -> rows
  final Map<String, List<Map<String, dynamic>>> tables = {};

  /// "METHOD /path?query" of every request, in order.
  final List<String> requestLog = [];

  String get url => 'http://127.0.0.1:${_server.port}';

  static Future<FakeSupabaseRest> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return FakeSupabaseRest._(server);
  }

  Future<void> close() => _server.close(force: true);

  static const _reserved = {'select', 'limit', 'offset', 'order', 'on_conflict', 'columns'};

  bool _matches(Map<String, dynamic> row, Map<String, String> query) {
    for (final e in query.entries) {
      if (_reserved.contains(e.key)) continue;
      final v = e.value;
      final cell = row[e.key]?.toString();
      if (v.startsWith('eq.')) {
        if (cell != v.substring(3)) return false;
      } else if (v.startsWith('in.(') && v.endsWith(')')) {
        final set = v.substring(4, v.length - 1).split(',').map((s) => s.trim()).toSet();
        if (cell == null || !set.contains(cell)) return false;
      } else if (v == 'not.is.null') {
        if (row[e.key] == null) return false;
      }
      // other operators are ignored (treated as matching)
    }
    return true;
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      requestLog.add('${req.method} ${req.uri}');
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        ws.listen((dynamic raw) {
          try {
            final msg = jsonDecode(raw as String);
            // Phoenix v1 array frame: [join_ref, ref, topic, event, payload]
            if (msg is List && msg.length >= 5) {
              final reply = [
                msg[0],
                msg[1],
                msg[2],
                'phx_reply',
                {
                  'status': 'ok',
                  'response': {'postgres_changes': []}
                },
              ];
              ws.add(jsonEncode(reply));
            }
          } catch (_) {}
        }, onError: (_) {});
        return;
      }

      final body = await utf8.decoder.bind(req).join();
      final path = req.uri.path;
      final res = req.response;
      res.headers.contentType = ContentType.json;

      if (path.startsWith('/auth/v1/settings')) {
        res.statusCode = 200;
        res.write('{}');
        await res.close();
        return;
      }
      if (path.startsWith('/rest/v1/rpc/')) {
        res.statusCode = 200;
        res.write('[]');
        await res.close();
        return;
      }
      if (!path.startsWith('/rest/v1/')) {
        res.statusCode = 404;
        res.write('{"message":"not found"}');
        await res.close();
        return;
      }

      final table = path.substring('/rest/v1/'.length);
      final rows = tables.putIfAbsent(table, () => []);
      final query = req.uri.queryParameters;
      final prefer = (req.headers.value('prefer') ?? '').toLowerCase();
      final wantsRows = prefer.contains('return=representation');

      switch (req.method) {
        case 'GET':
        case 'HEAD':
          final matched = rows.where((r) => _matches(r, query)).toList();
          final total = matched.length;
          final offset = int.tryParse(query['offset'] ?? '') ?? 0;
          final limit = int.tryParse(query['limit'] ?? '');
          var page = matched.skip(offset);
          if (limit != null) page = page.take(limit);
          var out = page.toList();
          final select = query['select'];
          if (select != null && select != '*' && select.isNotEmpty) {
            final cols = select.split(',').map((s) => s.trim()).toList();
            out = out.map((r) => {for (final c in cols) if (r.containsKey(c)) c: r[c]}).toList();
          }
          res.statusCode = 200;
          res.headers.set('content-range', total == 0 ? '*/0' : '$offset-${offset + out.length - 1}/$total');
          if (req.method == 'GET') res.write(jsonEncode(out));
          break;
        case 'POST':
          final decoded = body.isEmpty ? <String, dynamic>{} : jsonDecode(body);
          final incoming = decoded is List ? decoded.cast<Map<String, dynamic>>() : [decoded as Map<String, dynamic>];
          final upsert = prefer.contains('resolution=merge-duplicates') || query.containsKey('on_conflict');
          for (final row in incoming) {
            if (upsert && row['id'] != null) {
              rows.removeWhere((r) => r['id']?.toString() == row['id']?.toString());
            }
            rows.add(Map<String, dynamic>.from(row));
          }
          res.statusCode = 201;
          if (wantsRows) res.write(jsonEncode(incoming));
          break;
        case 'PATCH':
          final patch = jsonDecode(body) as Map<String, dynamic>;
          final changed = <Map<String, dynamic>>[];
          for (final r in rows) {
            if (_matches(r, query)) {
              r.addAll(patch);
              changed.add(r);
            }
          }
          if (wantsRows) {
            res.statusCode = 200;
            res.write(jsonEncode(changed));
          } else {
            res.statusCode = 204;
          }
          break;
        case 'DELETE':
          rows.removeWhere((r) => _matches(r, query));
          res.statusCode = 204;
          break;
        default:
          res.statusCode = 405;
      }
      await res.close();
    } catch (e) {
      try {
        req.response.statusCode = 500;
        req.response.write('{"message":"fake server error: $e"}');
        await req.response.close();
      } catch (_) {}
    }
  }
}
