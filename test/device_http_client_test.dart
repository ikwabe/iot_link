import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iot_link/iot_link.dart';

/// What the raw test server does with one request.
sealed class _Reply {}

class _Respond extends _Reply {
  _Respond(this.status, this.body, {this.reason = 'OK'});
  final int status;
  final String body;
  final String reason;
}

/// Closes the connection without answering.
class _Drop extends _Reply {}

/// Never answers.
class _Hang extends _Reply {}

/// Sends [reply] after [delay].
class _Delay extends _Reply {
  _Delay(this.delay, this.reply);
  final Duration delay;
  final _Respond reply;
}

/// A bare-bones HTTP server that records each request exactly as received,
/// so tests can check header case and framing byte for byte.
class _RawServer {
  _RawServer._(this._server, this._handler, this._closeAfterResponse) {
    _server.listen(_onConnection);
  }

  static Future<_RawServer> start(
    _Reply Function(int index) handler, {
    bool closeAfterResponse = true,
  }) async {
    final server = _RawServer._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      handler,
      closeAfterResponse,
    );
    _running.add(server);
    return server;
  }

  static final List<_RawServer> _running = [];

  /// Stops every server started by the current test.
  static Future<void> stopAll() async {
    final servers = List.of(_running);
    _running.clear();
    for (final server in servers) {
      await server.stop();
    }
  }

  final ServerSocket _server;
  final _Reply Function(int index) _handler;
  final bool _closeAfterResponse;
  final List<Socket> _sockets = [];

  /// Each request as raw text: request line, headers, blank line, body.
  final List<String> requests = [];

  /// How many connections were opened.
  int connections = 0;

  int get port => _server.port;

  void _onConnection(Socket socket) {
    connections++;
    _sockets.add(socket);
    final buffer = <int>[];
    socket.listen(
      (data) {
        buffer.addAll(data);
        while (true) {
          final text = latin1.decode(buffer);
          final headerEnd = text.indexOf('\r\n\r\n');
          if (headerEnd < 0) return;
          final lengthMatch = RegExp(
            r'^content-length:\s*(\d+)',
            caseSensitive: false,
            multiLine: true,
          ).firstMatch(text.substring(0, headerEnd));
          final total =
              headerEnd + 4 + (int.tryParse(lengthMatch?.group(1) ?? '') ?? 0);
          if (buffer.length < total) return;
          requests.add(latin1.decode(buffer.sublist(0, total)));
          buffer.removeRange(0, total);
          switch (_handler(requests.length - 1)) {
            case final _Respond reply:
              _respond(socket, reply);
            case _Delay(:final delay, :final reply):
              Timer(delay, () => _respond(socket, reply));
            case _Drop():
              socket.destroy();
              return;
            case _Hang():
              return;
          }
        }
      },
      onError: (Object _) {},
      cancelOnError: true,
    );
  }

  void _respond(Socket socket, _Respond reply) {
    final bytes = utf8.encode(reply.body);
    try {
      socket.add(
        latin1.encode(
          'HTTP/1.1 ${reply.status} ${reply.reason}\r\n'
          'Content-Type: application/json\r\n'
          'Content-Length: ${bytes.length}\r\n'
          '${_closeAfterResponse ? 'Connection: close\r\n' : ''}'
          '\r\n',
        ),
      );
      socket.add(bytes);
      if (_closeAfterResponse) unawaited(socket.close());
    } on StateError {
      // The client gave up and the socket is gone.
    }
  }

  Future<void> stop() async {
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

Matcher _httpError(DeviceHttpErrorCode code) =>
    isA<DeviceHttpException>().having((e) => e.code, 'code', code);

/// An [HttpClient] whose connecting step is scripted: [onOpen] decides what
/// `openUrl` does. Installed with [HttpOverrides] by [_withClient].
class _ScriptedClient implements HttpClient {
  _ScriptedClient(this.onOpen);

  final Future<HttpClientRequest> Function() onOpen;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => onOpen();

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Runs [body] with every new [HttpClient] being [client].
Future<void> _withClient(
  _ScriptedClient client,
  Future<void> Function() body,
) => HttpOverrides.runZoned(body, createHttpClient: (_) => client);

/// A client that never manages to connect.
_ScriptedClient _neverConnects() =>
    _ScriptedClient(() => Completer<HttpClientRequest>().future);

void main() {
  late _RawServer server;

  tearDown(_RawServer.stopAll);

  test(
    'POST keeps header case, sends Host and Content-Length, and the JSON body',
    () async {
      server = await _RawServer.start((_) => _Respond(200, '{"ok":true}'));
      final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

      final response = await client.post('/settings', json: {'mode': 'cool'});

      expect(response.statusCode, 200);
      expect(response.isSuccess, isTrue);
      expect(response.jsonMap(), {'ok': true});
      final raw = server.requests.single;
      expect(raw, startsWith('POST /settings HTTP/1.1\r\n'));
      expect(
        raw,
        contains('\r\nContent-Type: application/json; charset=UTF-8\r\n'),
      );
      expect(raw, contains('\r\nContent-Length: 15\r\n'));
      expect(raw, contains('\r\nHost: 127.0.0.1:${server.port}\r\n'));
      expect(raw, endsWith('\r\n\r\n{"mode":"cool"}'));
      expect(raw.toLowerCase(), isNot(contains('transfer-encoding')));
    },
  );

  test('PUT sends raw bytes as they are', () async {
    server = await _RawServer.start((_) => _Respond(200, '{}'));
    final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

    await client.put(
      'config',
      body: utf8.encode('a=1'),
      headers: {'Content-Type': 'text/plain'},
    );

    final raw = server.requests.single;
    expect(raw, startsWith('PUT /config HTTP/1.1\r\n'));
    expect(raw, contains('\r\nContent-Type: text/plain\r\n'));
    expect(raw, isNot(contains('application/json')));
    expect(raw, endsWith('\r\n\r\na=1'));
  });

  test('GET adds query parameters and keeps custom header case', () async {
    server = await _RawServer.start((_) => _Respond(200, '[1,2]'));
    final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

    final response = await client.get(
      '/status?verbose=1',
      query: {'id': '7'},
      headers: {'X-Device-Key': 'abc'},
    );

    expect(response.json(), [1, 2]);
    final raw = server.requests.single;
    expect(raw, startsWith('GET /status?verbose=1&id=7 HTTP/1.1\r\n'));
    expect(raw, contains('\r\nX-Device-Key: abc\r\n'));
    // dart:io leaves Content-Length: 0 out of bodiless GET requests.
    expect(raw.toLowerCase(), isNot(contains('content-length')));
  });

  test(
    'a per-request header replaces a default one with the same name',
    () async {
      server = await _RawServer.start((_) => _Respond(200, '{}'));
      final client = DeviceHttpClient(
        host: '127.0.0.1',
        port: server.port,
        defaultHeaders: {'X-Token': 'default'},
      );

      await client.post('/x', json: {}, headers: {'x-token': 'override'});

      final raw = server.requests.single;
      expect(raw, contains('\r\nx-token: override\r\n'));
      expect(raw, isNot(contains('default')));
    },
  );

  test(
    'error responses are returned, and non-JSON bodies are reported',
    () async {
      server = await _RawServer.start(
        (_) =>
            _Respond(405, 'Method Not Allowed', reason: 'Method Not Allowed'),
      );
      final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

      final response = await client.get('/x');

      expect(response.isSuccess, isFalse);
      expect(response.statusCode, 405);
      expect(response.text, 'Method Not Allowed');
      expect(response.tryJson(), isNull);
      expect(
        response.json,
        throwsA(_httpError(DeviceHttpErrorCode.badResponse)),
      );
    },
  );

  test('jsonMap rejects JSON that is not an object', () async {
    server = await _RawServer.start((_) => _Respond(200, '[1]'));
    final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

    final response = await client.get('/x');

    expect(
      response.jsonMap,
      throwsA(_httpError(DeviceHttpErrorCode.badResponse)),
    );
  });

  test('a closed port is reported as connectionRefused', () async {
    server = await _RawServer.start((_) => _Respond(200, '{}'));
    final port = server.port;
    await server.stop();
    final client = DeviceHttpClient(host: '127.0.0.1', port: port);

    await expectLater(
      client.get('/x'),
      throwsA(_httpError(DeviceHttpErrorCode.connectionRefused)),
    );
  });

  test('a device that never answers times out', () async {
    server = await _RawServer.start((_) => _Hang());
    final client = DeviceHttpClient(
      host: '127.0.0.1',
      port: server.port,
      timeout: const Duration(milliseconds: 300),
    );
    final stopwatch = Stopwatch()..start();

    await expectLater(
      client.get('/x'),
      throwsA(_httpError(DeviceHttpErrorCode.timeout)),
    );
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('retries a failed attempt when asked to', () async {
    server = await _RawServer.start(
      (index) => index == 0 ? _Drop() : _Respond(200, '{"ok":true}'),
    );
    final client = DeviceHttpClient(
      host: '127.0.0.1',
      port: server.port,
      retries: 1,
      retryDelay: const Duration(milliseconds: 10),
    );

    final response = await client.post('/x', json: {});

    expect(response.statusCode, 200);
    expect(server.requests, hasLength(2));
  });

  test('does not retry by default', () async {
    server = await _RawServer.start((_) => _Drop());
    final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

    await expectLater(
      client.post('/x', json: {}),
      throwsA(_httpError(DeviceHttpErrorCode.connectionFailed)),
    );
    expect(server.requests, hasLength(1));
  });

  test('opens a fresh connection for every request by default', () async {
    server = await _RawServer.start(
      (_) => _Respond(200, '{}'),
      closeAfterResponse: false,
    );
    final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

    await client.get('/a');
    await client.get('/b');

    expect(server.connections, 2);
  });

  test('reuses the connection with keepAlive', () async {
    server = await _RawServer.start(
      (_) => _Respond(200, '{}'),
      closeAfterResponse: false,
    );
    final client = DeviceHttpClient(
      host: '127.0.0.1',
      port: server.port,
      keepAlive: true,
    );

    await client.get('/a');
    await client.get('/b');
    client.close();

    expect(server.requests, hasLength(2));
    expect(server.connections, 1);
  });

  test('connectTimeout leaves the rest of timeout for a slow answer', () async {
    server = await _RawServer.start(
      (_) => _Delay(
        const Duration(milliseconds: 400),
        _Respond(200, '{"ok":true}'),
      ),
    );
    final client = DeviceHttpClient(
      host: '127.0.0.1',
      port: server.port,
      timeout: const Duration(seconds: 5),
      connectTimeout: const Duration(milliseconds: 100),
    );

    final response = await client.get('/slow');

    expect(response.statusCode, 200);
    expect(response.jsonMap(), {'ok': true});
  });

  test('a device that connects but never answers fails with timeout', () async {
    server = await _RawServer.start((_) => _Hang());
    final client = DeviceHttpClient(
      host: '127.0.0.1',
      port: server.port,
      timeout: const Duration(milliseconds: 300),
      connectTimeout: const Duration(milliseconds: 100),
    );

    await expectLater(
      client.get('/x'),
      throwsA(_httpError(DeviceHttpErrorCode.timeout)),
    );
  });

  test('a connection that takes too long fails with connectTimeout', () async {
    final scripted = _neverConnects();
    await _withClient(scripted, () async {
      final client = DeviceHttpClient(
        host: '192.168.4.1',
        timeout: const Duration(seconds: 10),
        connectTimeout: const Duration(milliseconds: 100),
      );
      final stopwatch = Stopwatch()..start();

      await expectLater(
        client.get('/x'),
        throwsA(_httpError(DeviceHttpErrorCode.connectTimeout)),
      );
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(scripted.connectionTimeout, const Duration(milliseconds: 100));
    });
  });

  test('connectTimeout can be set for one request', () async {
    final scripted = _neverConnects();
    await _withClient(scripted, () async {
      final client = DeviceHttpClient(
        host: '192.168.4.1',
        timeout: const Duration(seconds: 10),
      );
      final stopwatch = Stopwatch()..start();

      await expectLater(
        client.post(
          '/x',
          json: {},
          connectTimeout: const Duration(milliseconds: 100),
        ),
        throwsA(_httpError(DeviceHttpErrorCode.connectTimeout)),
      );
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    });
  });

  test('connecting never takes longer than timeout', () async {
    final scripted = _neverConnects();
    await _withClient(scripted, () async {
      final client = DeviceHttpClient(
        host: '192.168.4.1',
        timeout: const Duration(milliseconds: 150),
        connectTimeout: const Duration(seconds: 10),
      );

      await expectLater(
        client.get('/x'),
        throwsA(_httpError(DeviceHttpErrorCode.connectTimeout)),
      );
      expect(scripted.connectionTimeout, const Duration(milliseconds: 150));
    });
  });

  test('HttpClient connection timeouts count as connectTimeout', () async {
    final scripted = _ScriptedClient(
      () => Future<HttpClientRequest>.error(
        const SocketException(
          'HTTP connection timed out after 0:00:00.100000, '
          'host: 192.168.4.1, port: 80',
        ),
      ),
    );
    await _withClient(scripted, () async {
      final client = DeviceHttpClient(
        host: '192.168.4.1',
        connectTimeout: const Duration(milliseconds: 100),
      );

      await expectLater(
        client.get('/x'),
        throwsA(_httpError(DeviceHttpErrorCode.connectTimeout)),
      );
    });
  });

  test('rejects json and body together, and use after close', () async {
    server = await _RawServer.start((_) => _Respond(200, '{}'));
    final client = DeviceHttpClient(host: '127.0.0.1', port: server.port);

    await expectLater(
      client.post('/x', json: {}, body: [1]),
      throwsArgumentError,
    );
    client.close();
    await expectLater(client.get('/x'), throwsStateError);
  });
}
