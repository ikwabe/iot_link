import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:iot_link/iot_link.dart';

import 'section.dart';

/// Sends HTTP requests to a device with [DeviceHttpClient] and shows the
/// responses.
class DeviceConsole extends StatefulWidget {
  /// Creates the console.
  const DeviceConsole({super.key, this.suggestedHost});

  /// A host to fill in, such as the gateway of the device's network.
  final String? suggestedHost;

  @override
  State<DeviceConsole> createState() => _DeviceConsoleState();
}

class _DeviceConsoleState extends State<DeviceConsole> {
  static const _methods = ['GET', 'POST', 'PUT', 'DELETE'];

  final _host = TextEditingController(text: '192.168.4.1');
  final _path = TextEditingController(text: '/');
  final _body = TextEditingController();
  String _method = 'GET';
  bool _sending = false;
  String? _output;

  bool get _hasBody => _method == 'POST' || _method == 'PUT';

  @override
  void initState() {
    super.initState();
    final host = widget.suggestedHost;
    if (host != null) _host.text = host;
  }

  @override
  void didUpdateWidget(DeviceConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    final host = widget.suggestedHost;
    if (host != null && host != oldWidget.suggestedHost) _host.text = host;
  }

  @override
  void dispose() {
    _host.dispose();
    _path.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    Object? json;
    final bodyText = _body.text.trim();
    if (_hasBody && bodyText.isNotEmpty) {
      try {
        json = jsonDecode(bodyText);
      } on FormatException catch (error) {
        setState(
          () => _output = 'The body is not valid JSON: ${error.message}',
        );
        return;
      }
    }

    final (host, port) = _hostAndPort(_host.text.trim());
    final path = _path.text.trim().isEmpty ? '/' : _path.text.trim();
    final client = DeviceHttpClient(host: host, port: port);
    setState(() {
      _sending = true;
      _output = null;
    });

    String output;
    try {
      final response = await client.send(_method, path, json: json);
      output =
          '${response.statusCode} ${response.reasonPhrase}\n\n'
          '${_pretty(response)}';
    } on Exception catch (error) {
      output = '$error';
    } finally {
      client.close();
    }

    if (!mounted) return;
    setState(() {
      _sending = false;
      _output = output;
    });
  }

  @override
  Widget build(BuildContext context) {
    final output = _output;
    return Section(
      title: 'Talk to the device',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              TextField(
                controller: _host,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Host',
                  helperText: 'An IP address, optionally with :port',
                ),
              ),
              Row(
                spacing: 12,
                children: [
                  DropdownButton<String>(
                    value: _method,
                    items: [
                      for (final method in _methods)
                        DropdownMenuItem(value: method, child: Text(method)),
                    ],
                    onChanged: (method) => setState(() => _method = method!),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _path,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: 'Path'),
                    ),
                  ),
                ],
              ),
              if (_hasBody)
                TextField(
                  controller: _body,
                  minLines: 2,
                  maxLines: 6,
                  autocorrect: false,
                  style: const TextStyle(fontFamily: 'monospace'),
                  decoration: const InputDecoration(
                    labelText: 'JSON body (optional)',
                    hintText: '{"key": "value"}',
                  ),
                ),
              FilledButton.icon(
                onPressed: _sending ? null : _send,
                icon: const Icon(Icons.send),
                label: Text(_sending ? 'Sending…' : 'Send'),
              ),
              if (output != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SelectableText(
                    output,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Splits `host` or `host:port` (port 80 when absent).
(String, int) _hostAndPort(String text) {
  final colon = text.lastIndexOf(':');
  if (colon > 0) {
    final port = int.tryParse(text.substring(colon + 1));
    if (port != null) return (text.substring(0, colon), port);
  }
  return (text, 80);
}

/// The body as indented JSON when it is JSON, otherwise as text.
String _pretty(DeviceResponse response) {
  final json = response.tryJson();
  if (json == null) return response.text;
  return const JsonEncoder.withIndent('  ').convert(json);
}
