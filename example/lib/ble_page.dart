import 'dart:async';

import 'package:flutter/material.dart';
import 'package:iot_link/iot_link.dart';

import 'ble_device_page.dart';
import 'section.dart';

/// Shows the phone's Bluetooth state, scans for devices, and connects to
/// one.
class BlePage extends StatefulWidget {
  /// Creates the page.
  const BlePage({super.key});

  @override
  State<BlePage> createState() => _BlePageState();
}

class _BlePageState extends State<BlePage> {
  final IotBle _ble = IotBle.instance;
  final _namePrefix = TextEditingController();
  final Map<String, BleScanResult> _results = {};
  StreamSubscription<BleAdapterState>? _adapterChanges;
  StreamSubscription<BleScanResult>? _scan;
  IotPermissionStatus? _permission;
  BleAdapterState? _adapter;
  bool _improvOnly = false;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _adapterChanges = _ble.adapterStateChanges.listen((state) {
      if (mounted) setState(() => _adapter = state);
    });
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _run('Loading', _refresh),
    );
  }

  @override
  void dispose() {
    unawaited(_adapterChanges?.cancel());
    unawaited(_scan?.cancel());
    _namePrefix.dispose();
    super.dispose();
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

  Future<void> _refresh() async {
    final permission = await _ble.checkPermission();
    // On iOS, asking for the Bluetooth state shows the permission prompt,
    // so wait until the user taps Request.
    final adapter = permission.isGranted ? await _ble.adapterState() : null;
    if (!mounted) return;
    setState(() {
      _permission = permission;
      _adapter = adapter ?? _adapter;
    });
  }

  Future<void> _requestPermission() async {
    final status = await _ble.requestPermission();
    if (status == IotPermissionStatus.permanentlyDenied) {
      _show('Bluetooth is turned off for this app. Allow it in Settings.');
    }
    await _refresh();
  }

  void _startScan() {
    unawaited(_scan?.cancel());
    final prefix = _namePrefix.text.trim();
    late final StreamSubscription<BleScanResult> subscription;
    subscription = _ble
        .scan(
          withServices: [if (_improvOnly) ImprovProvisioner.serviceUuid],
          namePrefix: prefix.isEmpty ? null : prefix,
        )
        .listen(
          (result) {
            if (mounted) setState(() => _results[result.deviceId] = result);
          },
          onError: (Object error) {
            _show(error is IotLinkException ? error.message : '$error');
          },
          onDone: () {
            if (mounted && identical(_scan, subscription)) {
              setState(() => _scan = null);
            }
          },
        );
    setState(() {
      _results.clear();
      _scan = subscription;
    });
  }

  Future<void> _stopScan() async {
    final scan = _scan;
    if (scan == null) return;
    setState(() => _scan = null);
    await scan.cancel();
  }

  Future<void> _open(BleScanResult result) async {
    BleConnection? connection;
    await _run('Connecting', () async {
      await _stopScan();
      connection = await _ble.connect(result.deviceId);
    });
    final opened = connection;
    if (opened == null) return;
    if (!mounted) {
      await opened.disconnect();
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BleDevicePage(connection: opened, name: result.name),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy != null;
    final scanning = _scan != null;
    final permission = _permission;
    final results = _results.values.toList()
      ..sort((a, b) => b.rssi.compareTo(a.rssi));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Bluetooth'),
        bottom: busy || scanning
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
            title: 'This phone',
            children: [
              ListTile(
                title: const Text('Bluetooth permission'),
                subtitle: Text(permission?.name ?? '…'),
                trailing: permission == null || permission.isGranted
                    ? null
                    : TextButton(
                        onPressed: busy
                            ? null
                            : () => _run('Asking', _requestPermission),
                        child: const Text('Request'),
                      ),
              ),
              ListTile(
                title: const Text('Bluetooth'),
                subtitle: Text(_adapter?.name ?? '…'),
                trailing: IconButton(
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh),
                  onPressed: busy ? null : () => _run('Refreshing', _refresh),
                ),
              ),
            ],
          ),
          Section(
            title: 'Nearby devices',
            action: scanning
                ? TextButton(
                    onPressed: () => unawaited(_stopScan()),
                    child: const Text('Stop'),
                  )
                : TextButton(
                    onPressed: busy ? null : _startScan,
                    child: const Text('Scan'),
                  ),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _namePrefix,
                  enabled: !scanning,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Name starts with (optional)',
                  ),
                ),
              ),
              SwitchListTile(
                title: const Text('Only Improv Wi-Fi devices'),
                value: _improvOnly,
                onChanged: scanning
                    ? null
                    : (value) => setState(() => _improvOnly = value),
              ),
              for (final result in results)
                ListTile(
                  dense: true,
                  title: Text(result.name ?? 'Unnamed device'),
                  subtitle: Text('${result.deviceId} · ${result.rssi} dBm'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: busy ? null : () => unawaited(_open(result)),
                ),
              if (!scanning && results.isEmpty)
                const ListTile(
                  dense: true,
                  title: Text('Tap Scan to look for devices.'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
