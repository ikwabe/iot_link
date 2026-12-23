import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:iot_link/iot_link.dart';

import 'section.dart';

/// Shows a connected device's services, reads, writes and follows its
/// characteristics, and sends Wi-Fi details to Improv devices.
class BleDevicePage extends StatefulWidget {
  /// Creates the page for [connection]. Leaving the page disconnects.
  const BleDevicePage({super.key, required this.connection, this.name});

  /// The open connection.
  final BleConnection connection;

  /// The name the device advertised, if any.
  final String? name;

  @override
  State<BleDevicePage> createState() => _BleDevicePageState();
}

class _BleDevicePageState extends State<BleDevicePage> {
  late final ImprovProvisioner _improv = ImprovProvisioner(_connection);
  final _ssid = TextEditingController();
  final _password = TextEditingController();
  final Map<String, Uint8List> _values = {};
  final Map<String, StreamSubscription<Uint8List>> _subscriptions = {};
  int? _rssi;
  String? _busy;

  BleConnection get _connection => widget.connection;

  @override
  void initState() {
    super.initState();
    unawaited(_connection.disconnected.then(_onDisconnected));
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions.values) {
      unawaited(subscription.cancel());
    }
    unawaited(_connection.disconnect());
    _ssid.dispose();
    _password.dispose();
    super.dispose();
  }

  void _onDisconnected(BleDisconnectReason reason) {
    if (!mounted) return;
    if (reason == BleDisconnectReason.lost) _show('The device disconnected.');
    setState(_subscriptions.clear);
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop();
  }

  /// Runs [action], showing progress and any error.
  Future<void> _run(String label, Future<void> Function() action) async {
    if (_busy != null || !mounted) return;
    setState(() => _busy = label);
    try {
      await action();
    } on IotLinkException catch (error) {
      _show(error.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  static String _key(BleCharacteristic characteristic) =>
      '${characteristic.serviceUuid}|${characteristic.uuid}';

  Future<void> _readRssi() async {
    final rssi = await _connection.readRssi();
    if (mounted) setState(() => _rssi = rssi);
  }

  Future<void> _requestMtu() async {
    final mtu = await _connection.requestMtu(517);
    _show('The MTU is now $mtu bytes.');
  }

  Future<void> _read(BleCharacteristic characteristic) async {
    final value = await _connection.read(
      characteristic.serviceUuid,
      characteristic.uuid,
    );
    if (mounted) setState(() => _values[_key(characteristic)] = value);
  }

  Future<void> _write(BleCharacteristic characteristic) async {
    final request = await showDialog<_WriteRequest>(
      context: context,
      builder: (_) => _WriteDialog(properties: characteristic.properties),
    );
    if (request == null) return;
    await _run('Writing', () async {
      final limit = request.withResponse ? 512 : _connection.maxWriteLength;
      if (request.value.length > limit) {
        await _connection.writeInChunks(
          characteristic.serviceUuid,
          characteristic.uuid,
          request.value,
          withResponse: request.withResponse,
        );
      } else {
        await _connection.write(
          characteristic.serviceUuid,
          characteristic.uuid,
          request.value,
          withResponse: request.withResponse,
        );
      }
      _show('Sent ${request.value.length} bytes.');
    });
  }

  void _toggleNotifications(BleCharacteristic characteristic) {
    final key = _key(characteristic);
    final existing = _subscriptions.remove(key);
    if (existing != null) {
      unawaited(existing.cancel());
      setState(() {});
      return;
    }
    late final StreamSubscription<Uint8List> subscription;
    subscription = _connection
        .subscribe(characteristic.serviceUuid, characteristic.uuid)
        .listen(
          (value) {
            if (mounted) setState(() => _values[key] = value);
          },
          onError: (Object error) {
            _show(error is IotLinkException ? error.message : '$error');
          },
          onDone: () {
            if (mounted && identical(_subscriptions[key], subscription)) {
              setState(() => _subscriptions.remove(key));
            }
          },
        );
    setState(() => _subscriptions[key] = subscription);
  }

  Future<void> _provision() async {
    final ssid = _ssid.text;
    final result = await _improv.provision(
      ssid: ssid,
      password: _password.text,
    );
    _show(
      result.urls.isEmpty
          ? 'The device joined $ssid.'
          : 'The device joined $ssid. Next: ${result.urls.first}',
    );
  }

  Future<void> _identify() async {
    if (!await _improv.supportsIdentify()) {
      _show("This device can't identify itself.");
      return;
    }
    await _improv.identify();
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy != null;
    final enabled = _connection.isConnected && !busy;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.name ?? _connection.deviceId),
        actions: [
          TextButton(
            onPressed: enabled
                ? () => _run('Disconnecting', _connection.disconnect)
                : null,
            child: const Text('Disconnect'),
          ),
        ],
        bottom: busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Section(
            title: 'Connection',
            children: [
              ListTile(
                title: Text(_connection.deviceId),
                subtitle: Text(
                  'MTU ${_connection.mtu} bytes · signal '
                  '${_rssi == null ? 'not read' : '$_rssi dBm'}',
                ),
                trailing: IconButton(
                  tooltip: 'Read signal strength',
                  icon: const Icon(Icons.network_cell),
                  onPressed: enabled
                      ? () => _run('Reading signal', _readRssi)
                      : null,
                ),
              ),
              // iOS negotiates the MTU itself.
              if (defaultTargetPlatform == TargetPlatform.android)
                ListTile(
                  title: const Text('Larger packets'),
                  subtitle: const Text('Android starts at 23 bytes'),
                  trailing: TextButton(
                    onPressed: enabled
                        ? () => _run('Requesting MTU', _requestMtu)
                        : null,
                    child: const Text('Request 517'),
                  ),
                ),
            ],
          ),
          if (_improv.isSupported) _improvSection(enabled),
          for (final service in _connection.services)
            Section(
              title: _describeUuid(service.uuid),
              children: [
                for (final characteristic in service.characteristics)
                  _characteristicTile(characteristic, enabled),
              ],
            ),
        ],
      ),
    );
  }

  Widget _improvSection(bool enabled) {
    return Section(
      title: 'Set up Wi-Fi (Improv)',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              const Text(
                'Send a Wi-Fi network to the device. It joins the network '
                'and confirms.',
              ),
              TextField(
                controller: _ssid,
                enabled: enabled,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Wi-Fi network name',
                ),
              ),
              TextField(
                controller: _password,
                enabled: enabled,
                obscureText: true,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Password'),
              ),
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: enabled
                          ? () => _run('Sending Wi-Fi details', _provision)
                          : null,
                      child: const Text('Send'),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: enabled
                        ? () => _run('Identifying', _identify)
                        : null,
                    child: const Text('Identify'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _characteristicTile(BleCharacteristic characteristic, bool enabled) {
    final key = _key(characteristic);
    final properties = characteristic.properties;
    final value = _values[key];
    final subscribed = _subscriptions.containsKey(key);

    return ListTile(
      dense: true,
      title: Text(_describeUuid(characteristic.uuid)),
      subtitle: Text(
        [
          '$properties',
          if (value != null) _describeValue(value),
        ].join('\n'),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (properties.read)
            IconButton(
              tooltip: 'Read',
              icon: const Icon(Icons.download),
              onPressed: enabled
                  ? () => _run('Reading', () => _read(characteristic))
                  : null,
            ),
          if (properties.write || properties.writeWithoutResponse)
            IconButton(
              tooltip: 'Write',
              icon: const Icon(Icons.edit),
              onPressed: enabled
                  ? () => unawaited(_write(characteristic))
                  : null,
            ),
          if (properties.canSubscribe)
            IconButton(
              tooltip: subscribed ? 'Stop notifications' : 'Notify',
              isSelected: subscribed,
              icon: const Icon(Icons.notifications_none),
              selectedIcon: const Icon(Icons.notifications_active),
              onPressed: _connection.isConnected
                  ? () => _toggleNotifications(characteristic)
                  : null,
            ),
        ],
      ),
    );
  }
}

/// A UUID in short form for standard ones, with a name for a few common
/// ones.
String _describeUuid(String uuid) {
  const base = '-0000-1000-8000-00805f9b34fb';
  final short = uuid.startsWith('0000') && uuid.endsWith(base)
      ? uuid.substring(4, 8)
      : null;
  final name = switch (short) {
    '1800' => 'Generic Access',
    '1801' => 'Generic Attribute',
    '180a' => 'Device Information',
    '180f' => 'Battery',
    '2a00' => 'Device Name',
    '2a19' => 'Battery Level',
    _ => uuid == ImprovProvisioner.serviceUuid ? 'Improv Wi-Fi' : null,
  };
  final label = short ?? uuid;
  return name == null ? label : '$name ($label)';
}

/// The bytes in hex, plus the text when they are printable UTF-8.
String _describeValue(Uint8List value) {
  if (value.isEmpty) return '(empty)';
  final hex = [
    for (final byte in value) byte.toRadixString(16).padLeft(2, '0'),
  ].join(' ');
  try {
    final text = utf8.decode(value);
    final printable = text.runes.every((rune) => rune >= 0x20 && rune != 0x7f);
    return printable ? '$hex  "$text"' : hex;
  } on FormatException {
    return hex;
  }
}

/// A value the user wants to write.
class _WriteRequest {
  const _WriteRequest(this.value, {required this.withResponse});

  final Uint8List value;
  final bool withResponse;
}

class _WriteDialog extends StatefulWidget {
  const _WriteDialog({required this.properties});

  final BleCharacteristicProperties properties;

  @override
  State<_WriteDialog> createState() => _WriteDialogState();
}

class _WriteDialogState extends State<_WriteDialog> {
  final _input = TextEditingController();
  late bool _withResponse = widget.properties.write;
  bool _hex = true;
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    final Uint8List value;
    if (_hex) {
      final digits = _input.text.replaceAll(
        RegExp(r'0x|[\s:,]', caseSensitive: false),
        '',
      );
      if (digits.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(digits)) {
        setState(() => _error = 'Enter pairs of hex digits, like 01 a0 ff.');
        return;
      }
      value = Uint8List.fromList([
        for (var i = 0; i < digits.length; i += 2)
          int.parse(digits.substring(i, i + 2), radix: 16),
      ]);
    } else {
      value = utf8.encode(_input.text);
    }
    Navigator.of(
      context,
    ).pop(_WriteRequest(value, withResponse: _withResponse));
  }

  @override
  Widget build(BuildContext context) {
    final properties = widget.properties;
    return AlertDialog(
      title: const Text('Write a value'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Hex')),
              ButtonSegment(value: false, label: Text('Text')),
            ],
            selected: {_hex},
            onSelectionChanged: (selected) => setState(() {
              _hex = selected.first;
              _error = null;
            }),
          ),
          TextField(
            controller: _input,
            autofocus: true,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: _hex ? 'Bytes, like 01 a0 ff' : 'Text, sent as UTF-8',
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (properties.write && properties.writeWithoutResponse)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Wait for the device to confirm'),
              value: _withResponse,
              onChanged: (value) =>
                  setState(() => _withResponse = value ?? true),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Write')),
      ],
    );
  }
}
