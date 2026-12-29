import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../errors.dart';
import 'device_response.dart';

/// Sends HTTP requests to a device on the local network, such as a device
/// whose hotspot the phone joined with `IotWifi.connectToDevice`.
///
/// Small device web servers are often stricter than normal web servers, so
/// by default this client:
///
/// - keeps header names exactly as written (`Content-Type`, not
///   `content-type`), because some devices only match the exact case;
/// - always sends `Host`, and sends bodies with `Content-Length` instead of
///   chunked encoding (`dart:io` leaves `Content-Length: 0` out of GET and
///   DELETE requests);
/// - opens a fresh connection for every request, because many devices
///   handle reused connections badly. Set [keepAlive] to reuse them.
///
/// ```dart
/// final device = DeviceHttpClient(host: '192.168.4.1');
/// final response = await device.post('/settings', json: {'mode': 'cool'});
/// if (response.isSuccess) print(response.jsonMap());
/// ```
///
/// Failures throw a [DeviceHttpException]. A response is returned for every
/// HTTP status, including errors; check [DeviceResponse.isSuccess].
class DeviceHttpClient {
  /// Creates a client for the device at [host] (an IP address or name) and
  /// [port].
  ///
  /// [timeout] bounds each attempt, from connecting to reading the whole
  /// response. [connectTimeout] bounds only the connecting part, so a device
  /// that is out of reach fails quickly while a slow answer still gets the
  /// whole [timeout]. Failed attempts are retried [retries] times, waiting
  /// [retryDelay] in between. Retries are off by default because many device
  /// commands aren't safe to send twice.
  ///
  /// [defaultHeaders] are sent with every request, before any per-request
  /// headers. They default to `Content-Type: application/json; charset=UTF-8`.
  DeviceHttpClient({
    required this.host,
    this.port = 80,
    this.timeout = const Duration(seconds: 5),
    this.connectTimeout,
    this.retries = 0,
    this.retryDelay = const Duration(milliseconds: 300),
    Map<String, String>? defaultHeaders,
    this.sendHostHeader = true,
    this.sendContentLength = true,
    this.keepAlive = false,
  }) : assert(retries >= 0, 'retries must not be negative'),
       defaultHeaders = Map.unmodifiable(
         defaultHeaders ??
             const {'Content-Type': 'application/json; charset=UTF-8'},
       );

  /// The device's IP address or host name.
  final String host;

  /// The device's HTTP port.
  final int port;

  /// The longest a single attempt may take, from connecting to reading the
  /// whole response.
  final Duration timeout;

  /// The longest connecting may take, within [timeout]. When null,
  /// connecting may use all of [timeout].
  ///
  /// Connecting to a device on the local network usually takes milliseconds.
  /// A short limit here reports an unreachable device quickly, while a longer
  /// [timeout] leaves time for slow answers, such as a Wi-Fi scan. When it
  /// runs out, the request fails with [DeviceHttpErrorCode.connectTimeout].
  final Duration? connectTimeout;

  /// How many times a failed attempt is repeated. Responses with an HTTP
  /// error status are not retried.
  final int retries;

  /// How long to wait before a retry.
  final Duration retryDelay;

  /// Headers sent with every request.
  final Map<String, String> defaultHeaders;

  /// Whether to send a `Host` header when none is given.
  final bool sendHostHeader;

  /// Whether to send a `Content-Length` header. When false, requests with a
  /// body use chunked encoding, which many devices don't support.
  final bool sendContentLength;

  /// Whether to reuse connections between requests.
  final bool keepAlive;

  HttpClient? _sharedClient;
  final Set<HttpClient> _openClients = <HttpClient>{};
  bool _closed = false;

  /// Sends a GET request to [path], with optional [query] parameters.
  Future<DeviceResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    Duration? connectTimeout,
  }) => send(
    'GET',
    path,
    query: query,
    headers: headers,
    timeout: timeout,
    connectTimeout: connectTimeout,
  );

  /// Sends a POST request. Pass either [json] (encoded as UTF-8 JSON) or raw
  /// [body] bytes.
  Future<DeviceResponse> post(
    String path, {
    Object? json,
    List<int>? body,
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    Duration? connectTimeout,
  }) => send(
    'POST',
    path,
    json: json,
    body: body,
    query: query,
    headers: headers,
    timeout: timeout,
    connectTimeout: connectTimeout,
  );

  /// Sends a PUT request. Pass either [json] or raw [body] bytes.
  Future<DeviceResponse> put(
    String path, {
    Object? json,
    List<int>? body,
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    Duration? connectTimeout,
  }) => send(
    'PUT',
    path,
    json: json,
    body: body,
    query: query,
    headers: headers,
    timeout: timeout,
    connectTimeout: connectTimeout,
  );

  /// Sends a DELETE request.
  Future<DeviceResponse> delete(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    Duration? connectTimeout,
  }) => send(
    'DELETE',
    path,
    query: query,
    headers: headers,
    timeout: timeout,
    connectTimeout: connectTimeout,
  );

  /// Sends a request with any HTTP [method].
  ///
  /// [path] may include a query string; [query] parameters are added to it.
  /// Pass either [json] or [body], not both. [timeout] and [connectTimeout]
  /// override the client's [DeviceHttpClient.timeout] and
  /// [DeviceHttpClient.connectTimeout] for this request.
  Future<DeviceResponse> send(
    String method,
    String path, {
    Object? json,
    List<int>? body,
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    Duration? connectTimeout,
  }) async {
    if (_closed) throw StateError('This DeviceHttpClient has been closed.');
    if (json != null && body != null) {
      throw ArgumentError('Pass either json or body, not both.');
    }
    final Uint8List? bytes = body != null
        ? Uint8List.fromList(body)
        : json != null
        ? utf8.encode(jsonEncode(json))
        : null;
    final uri = _uri(path, query);
    final limit = timeout ?? this.timeout;
    final connectLimit = connectTimeout ?? this.connectTimeout;
    // Connecting is part of the attempt, so it never gets longer than that.
    final connectWithin = connectLimit == null || connectLimit > limit
        ? limit
        : connectLimit;

    var attempt = 0;
    while (true) {
      try {
        return await _sendOnce(
          method.toUpperCase(),
          uri,
          bytes,
          headers,
          limit,
          connectWithin,
        );
      } on DeviceHttpException catch (error) {
        final retriable = error.code != DeviceHttpErrorCode.badResponse;
        if (!retriable || attempt >= retries || _closed) rethrow;
        attempt++;
        await Future<void>.delayed(retryDelay);
      }
    }
  }

  /// Closes the client. Requests in progress fail, and new ones throw a
  /// [StateError].
  void close() {
    _closed = true;
    for (final client in _openClients.toList()) {
      client.close(force: true);
    }
    _openClients.clear();
    _sharedClient = null;
  }

  Future<DeviceResponse> _sendOnce(
    String method,
    Uri uri,
    Uint8List? bytes,
    Map<String, String>? headers,
    Duration limit,
    Duration connectLimit,
  ) async {
    final client = keepAlive ? (_sharedClient ??= _newClient()) : _newClient();
    client.connectionTimeout = connectLimit;
    final stopwatch = Stopwatch()..start();
    Duration remaining() {
      final left = limit - stopwatch.elapsed;
      return left.isNegative ? Duration.zero : left;
    }

    HttpClientRequest? request;
    // openUrl completes once the connection is made (at once when a kept-alive
    // connection is reused). Failures before that mean nothing was sent.
    var connected = false;
    try {
      request = await client.openUrl(method, uri).timeout(connectLimit);
      connected = true;
      _writeHeaders(request, headers, bytes);
      if (bytes != null && bytes.isNotEmpty) request.add(bytes);
      final response = await request.close().timeout(remaining());
      final responseBytes = await _readBody(response).timeout(remaining());
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        responseHeaders[name] = values.join(', ');
      });
      return DeviceResponse(
        statusCode: response.statusCode,
        reasonPhrase: response.reasonPhrase,
        headers: responseHeaders,
        bodyBytes: responseBytes,
      );
    } on TimeoutException {
      request?.abort();
      if (!connected) throw _connectTimeoutError(connectLimit);
      throw DeviceHttpException(
        DeviceHttpErrorCode.timeout,
        "The device at $_hostHeader didn't answer within "
        '${limit.inMilliseconds} ms.',
      );
    } on SocketException catch (error) {
      throw _socketError(
        error,
        connected: connected,
        connectLimit: connectLimit,
      );
    } on HttpException catch (error) {
      throw DeviceHttpException(
        DeviceHttpErrorCode.connectionFailed,
        'The connection to $_hostHeader failed: ${error.message}',
        details: error,
      );
    } finally {
      if (!keepAlive) {
        _openClients.remove(client);
        client.close(force: true);
      }
    }
  }

  HttpClient _newClient() {
    final client = HttpClient()..idleTimeout = const Duration(seconds: 5);
    _openClients.add(client);
    return client;
  }

  void _writeHeaders(
    HttpClientRequest request,
    Map<String, String>? extra,
    Uint8List? bytes,
  ) {
    final merged = <String, String>{};
    void addAll(Map<String, String> source) {
      for (final entry in source.entries) {
        final lower = entry.key.toLowerCase();
        merged.removeWhere((name, _) => name.toLowerCase() == lower);
        merged[entry.key] = entry.value;
      }
    }

    addAll(defaultHeaders);
    if (extra != null) addAll(extra);
    final names = merged.keys.map((name) => name.toLowerCase()).toSet();
    if (sendHostHeader && !names.contains('host')) {
      merged['Host'] = _hostHeader;
    }
    if (sendContentLength && !names.contains('content-length')) {
      merged['Content-Length'] = '${bytes?.length ?? 0}';
    }
    for (final entry in merged.entries) {
      request.headers.set(entry.key, entry.value, preserveHeaderCase: true);
    }
  }

  Uri _uri(String path, Map<String, String>? query) {
    final normalized = path.startsWith('/') ? path : '/$path';
    final authority = host.contains(':') ? '[$host]' : host;
    final uri = Uri.parse('http://$authority:$port$normalized');
    if (query == null || query.isEmpty) return uri;
    return uri.replace(queryParameters: {...uri.queryParameters, ...query});
  }

  String get _hostHeader {
    final name = host.contains(':') ? '[$host]' : host;
    return port == 80 ? name : '$name:$port';
  }

  DeviceHttpException _connectTimeoutError(
    Duration limit, [
    SocketException? details,
  ]) => DeviceHttpException(
    DeviceHttpErrorCode.connectTimeout,
    "Couldn't connect to the device at $_hostHeader within "
    "${limit.inMilliseconds} ms. Is the phone connected to the device's Wi-Fi?",
    details: details,
  );

  DeviceHttpException _socketError(
    SocketException error, {
    required bool connected,
    required Duration connectLimit,
  }) {
    const refused = {61, 111, 10061};
    const unreachable = {51, 65, 101, 113, 10051, 10065};
    const timedOut = {60, 110, 10060};
    final code = error.osError?.errorCode;
    if (code != null && refused.contains(code)) {
      return DeviceHttpException(
        DeviceHttpErrorCode.connectionRefused,
        'The device at $host refused the connection on port $port. '
        'Is its web server running on that port?',
        details: error,
      );
    }
    if (code != null && unreachable.contains(code)) {
      return DeviceHttpException(
        DeviceHttpErrorCode.unreachable,
        "Can't reach $host. Is the phone connected to the device's Wi-Fi?",
        details: error,
      );
    }
    if ((code != null && timedOut.contains(code)) ||
        error.message.toLowerCase().contains('timed out')) {
      // HttpClient.connectionTimeout ends a slow connection this way too.
      if (!connected) return _connectTimeoutError(connectLimit, error);
      return DeviceHttpException(
        DeviceHttpErrorCode.timeout,
        "The device at $_hostHeader didn't answer in time.",
        details: error,
      );
    }
    return DeviceHttpException(
      DeviceHttpErrorCode.connectionFailed,
      'The connection to $_hostHeader failed: ${error.message}'
      '${error.osError == null ? '' : ' (${error.osError!.message})'}',
      details: error,
    );
  }

  static Future<Uint8List> _readBody(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}
