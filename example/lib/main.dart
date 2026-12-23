import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:iot_link/iot_link.dart';

import 'ble_page.dart';
import 'device_console.dart';
import 'section.dart';

void main() => runApp(const IotLinkExampleApp());

/// Demonstrates talking to IoT devices over Wi-Fi and Bluetooth.
class IotLinkExampleApp extends StatelessWidget {
  /// Creates the app.
  const IotLinkExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'iot_link example',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      home: const HomePage(),
    );
  }
}

/// Switches between the Wi-Fi and Bluetooth pages.
class HomePage extends StatefulWidget {
  /// Creates the page.
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: const [WifiPage(), BlePage()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (tab) => setState(() => _tab = tab),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.wifi), label: 'Wi-Fi'),
          NavigationDestination(
            icon: Icon(Icons.bluetooth),
            label: 'Bluetooth',
          ),
        ],
      ),
    );
  }
}

/// Shows the phone's Wi-Fi state, joins a device's network, and sends the
/// device HTTP requests.
class WifiPage extends StatefulWidget {
  /// Creates the page.
  const WifiPage({super.key});

  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  final IotWifi _wifi = IotWifi.instance;
  final _ssid = TextEditingController();
  final _password = TextEditingController();
  WifiSecurity _security = WifiSecurity.wpa2;
  bool _routeTraffic = true;

  IotPermissionStatus? _permission;
  WifiNetworkInfo? _network;
  List<WifiScanResult> _scanResults = const [];
  DeviceWifiSession? _session;
  String? _busy;

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _run('Loading', _refresh),
    );
  }

  @override
  void dispose() {
    unawaited(_session?.release());
    _ssid.dispose();
    _password.dispose();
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
    final permission = await _wifi.checkPermission();
    final network = await _wifi.currentNetwork();
    if (!mounted) return;
    setState(() {
      _permission = permission;
      _network = network;
    });
  }

  Future<void> _requestPermission() async {
    final status = await _wifi.requestPermission();
    if (status == IotPermissionStatus.permanentlyDenied) {
      _show('Location is turned off for this app. Allow it in Settings.');
    }
    await _refresh();
  }

  Future<void> _scan() async {
    if (!await _wifi.isLocationServiceEnabled()) {
      _show('Turn on location services to scan.');
      return;
    }
    final results = await _wifi.scan();
    if (!mounted) return;
    setState(() => _scanResults = results);
    if (results.isEmpty) _show('No networks found.');
  }

  void _pick(WifiScanResult result) {
    setState(() {
      _ssid.text = result.ssid;
      if (result.security.canConnect) _security = result.security;
    });
  }

  Future<void> _connect() async {
    final session = await _wifi.connectToDevice(
      ssid: _ssid.text,
      password: _security == WifiSecurity.open ? null : _password.text,
      security: _security,
      routeTraffic: _routeTraffic,
    );
    if (!mounted) {
      await session.release();
      return;
    }
    setState(() => _session = session);
    unawaited(session.ended.then((reason) => _onEnded(session, reason)));
    await _refresh();
  }

  void _onEnded(DeviceWifiSession session, WifiSessionEndReason reason) {
    if (!mounted || !identical(_session, session)) return;
    setState(() => _session = null);
    if (reason == WifiSessionEndReason.lost) {
      _show('Lost the connection to ${session.ssid}.');
    }
    unawaited(_run('Refreshing', _refresh));
  }

  Future<void> _release() async {
    final session = _session;
    if (session == null) return;
    setState(() => _session = null);
    await session.release();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy != null;
    final permission = _permission;
    final session = _session;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi'),
        actions: [
          IconButton(
            tooltip: 'Wi-Fi settings',
            icon: const Icon(Icons.settings),
            onPressed: () => _run('Opening settings', _wifi.openWifiSettings),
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
            title: 'This phone',
            children: [
              ListTile(
                title: const Text('Permission to read Wi-Fi details'),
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
                title: const Text('Current network'),
                subtitle: Text(_describe(_network)),
                trailing: IconButton(
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh),
                  onPressed: busy ? null : () => _run('Refreshing', _refresh),
                ),
              ),
            ],
          ),
          if (_wifi.canScan)
            Section(
              title: 'Nearby networks',
              action: TextButton(
                onPressed: busy ? null : () => _run('Scanning', _scan),
                child: const Text('Scan'),
              ),
              children: [
                for (final result in _scanResults.take(20))
                  ListTile(
                    dense: true,
                    title: Text(result.ssid),
                    subtitle: Text(
                      '${result.rssi} dBm · ${result.security.name} · '
                      '${result.is24GHz ? '2.4 GHz' : '${result.frequency} MHz'}',
                    ),
                    onTap: session == null ? () => _pick(result) : null,
                  ),
              ],
            ),
          Section(
            title: 'Join a device',
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    TextField(
                      controller: _ssid,
                      enabled: session == null,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Device network name (SSID)',
                      ),
                    ),
                    SegmentedButton<WifiSecurity>(
                      segments: const [
                        ButtonSegment(
                          value: WifiSecurity.open,
                          label: Text('Open'),
                        ),
                        ButtonSegment(
                          value: WifiSecurity.wpa2,
                          label: Text('WPA2'),
                        ),
                        ButtonSegment(
                          value: WifiSecurity.wpa3,
                          label: Text('WPA3'),
                        ),
                      ],
                      selected: {_security},
                      onSelectionChanged: session == null
                          ? (selected) =>
                                setState(() => _security = selected.first)
                          : null,
                    ),
                    if (_security != WifiSecurity.open)
                      TextField(
                        controller: _password,
                        enabled: session == null,
                        obscureText: true,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'Password',
                        ),
                      ),
                    if (_isAndroid)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Route app traffic to the device'),
                        subtitle: const Text(
                          'Needed on Android to reach the device',
                        ),
                        value: _routeTraffic,
                        onChanged: session == null
                            ? (value) => setState(() => _routeTraffic = value)
                            : null,
                      ),
                    if (session == null)
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () => _run('Connecting', _connect),
                        child: const Text('Connect'),
                      )
                    else ...[
                      Text(
                        'Connected to ${session.ssid}'
                        '${session.ipAddress == null ? '' : ' as ${session.ipAddress}'}'
                        '${session.gateway == null ? '' : ', gateway ${session.gateway}'}',
                      ),
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => _run('Disconnecting', _release),
                        child: const Text('Disconnect'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          DeviceConsole(suggestedHost: session?.gateway),
        ],
      ),
    );
  }
}

String _describe(WifiNetworkInfo? network) {
  if (network == null) return '…';
  if (!network.isConnected) return 'Not on Wi-Fi';
  return [
    network.ssid ?? 'Name hidden until permission is granted',
    if (network.ipAddress != null) 'IP ${network.ipAddress}',
    if (network.gateway != null) 'gateway ${network.gateway}',
  ].join(' · ');
}
