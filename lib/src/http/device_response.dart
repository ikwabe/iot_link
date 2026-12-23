import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../errors.dart';

/// A response from a device, returned by `DeviceHttpClient`.
///
/// A response is returned for every HTTP status code; check [isSuccess] or
/// [statusCode] to see whether the device accepted the request.
@immutable
class DeviceResponse {
  /// Creates a response.
  const DeviceResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
    this.reasonPhrase = '',
  });

  /// The HTTP status code, such as 200.
  final int statusCode;

  /// The status text that came with [statusCode], such as `OK`.
  final String reasonPhrase;

  /// The response headers. Names are lowercase; repeated headers are joined
  /// with `, `.
  final Map<String, String> headers;

  /// The raw body.
  final Uint8List bodyBytes;

  /// Whether [statusCode] is in the 2xx range.
  bool get isSuccess => statusCode >= 200 && statusCode < 300;

  /// The body decoded as UTF-8. Invalid bytes become U+FFFD.
  String get text => utf8.decode(bodyBytes, allowMalformed: true);

  /// The body decoded as JSON.
  ///
  /// Throws a [DeviceHttpException] with [DeviceHttpErrorCode.badResponse]
  /// when the body isn't valid JSON. Many devices report errors as plain
  /// text, so check [isSuccess] or use [tryJson] when unsure.
  Object? json() {
    try {
      return jsonDecode(text);
    } on FormatException {
      final preview = text.trim();
      throw DeviceHttpException(
        DeviceHttpErrorCode.badResponse,
        preview.isEmpty
            ? 'The device sent an empty response (HTTP $statusCode).'
            : 'The device sent a response that is not JSON (HTTP $statusCode): '
                  '${preview.length > 200 ? '${preview.substring(0, 200)}…' : preview}',
        statusCode: statusCode,
        details: text,
      );
    }
  }

  /// The body decoded as JSON, or `null` when it isn't valid JSON.
  Object? tryJson() {
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// The body decoded as a JSON object.
  ///
  /// Throws a [DeviceHttpException] with [DeviceHttpErrorCode.badResponse]
  /// when the body isn't a JSON object.
  Map<String, dynamic> jsonMap() {
    final value = json();
    if (value is Map<String, dynamic>) return value;
    throw DeviceHttpException(
      DeviceHttpErrorCode.badResponse,
      'Expected a JSON object from the device but got '
      '${value == null ? 'null' : value.runtimeType}.',
      statusCode: statusCode,
      details: text,
    );
  }

  @override
  String toString() =>
      'DeviceResponse($statusCode $reasonPhrase, ${bodyBytes.length} bytes)';
}
