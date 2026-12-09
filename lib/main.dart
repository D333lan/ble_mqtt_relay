import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';

import 'relay_service.dart';

final relay = RelayService();

// The foreground service only exists to keep the app process alive on Android.
// All relay logic runs in the main isolate, so this handler does nothing.
@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveHandler());
}

class _KeepAliveHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp) async {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'relay_channel',
        channelName: 'BLE-MQTT relay',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }
  await relay.init();
  runApp(const RelayApp());
}

class RelayApp extends StatelessWidget {
  const RelayApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'BLE-MQTT Relay',
        theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
        home: const HomePage(),
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _host = TextEditingController(text: relay.settings.host);
  final _port = TextEditingController(text: relay.settings.port.toString());
  final _user = TextEditingController(text: relay.settings.username);
  final _pass = TextEditingController(text: relay.settings.password);
  final _pair = TextEditingController(text: relay.settings.pairId);
  final _pubT = TextEditingController(text: relay.settings.pubTopicSetting);
  final _subT = TextEditingController(text: relay.settings.subTopicSetting);

  void _applyFields() {
    final s = relay.settings;
    s.host = _host.text.trim();
    s.port = int.tryParse(_port.text.trim()) ?? 8883;
    s.username = _user.text.trim();
    s.password = _pass.text;
    s.pairId = _pair.text.trim();
    s.pubTopicSetting = _pubT.text.trim();
    s.subTopicSetting = _subT.text.trim();
  }

  Future<bool> _ensurePermissions() async {
    if (!Platform.isAndroid)
      return true; // iOS prompts automatically on first BLE use
    final res = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission
          .locationWhenInUse, // needed for scanning on Android 11 and below
      Permission.notification,
    ].request();
    final ok = (res[Permission.bluetoothScan]?.isGranted ?? false) ||
        (res[Permission.locationWhenInUse]?.isGranted ?? false);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Bluetooth permission required')),
      );
    }
    return ok;
  }

  Future<void> _toggle() async {
    if (relay.running) {
      await relay.stop();
      if (Platform.isAndroid) await FlutterForegroundTask.stopService();
      return;
    }
    _applyFields();
    final st = relay.settings;
    if (st.host.isEmpty || (!st.customTopics && st.pairId.isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content:
                Text('Set broker host and a pair ID (or both custom topics)')),
      );
      return;
    }
    if (!await _ensurePermissions()) return;
    if (Platform.isAndroid) {
      if (!await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
        await FlutterForegroundTask.requestIgnoreBatteryOptimization();
      }
      await FlutterForegroundTask.startService(
        serviceId: 256,
        notificationTitle: 'BLE-MQTT relay running',
        notificationText: 'Forwarding data between ESP32 and broker',
        callback: startCallback,
      );
    }
    await relay.start();
  }

  Future<void> _scan() async {
    if (!await _ensurePermissions()) return;
    await relay.startScan();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: relay,
      builder: (context, _) {
        final bleOk = relay.bleState == BluetoothConnectionState.connected;
        return Scaffold(
          appBar: AppBar(title: const Text('BLE ↔ MQTT Relay')),
          body: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Wrap(spacing: 8, children: [
                _chip('BLE', bleOk),
                _chip('MQTT', relay.mqttUp),
                Chip(label: Text('Peer: ${relay.peerStatus}')),
              ]),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _toggle,
                icon: Icon(relay.running ? Icons.stop : Icons.play_arrow),
                label: Text(relay.running ? 'Stop relay' : 'Start relay'),
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            'BLE → MQTT: ${relay.bleRx} in / ${relay.mqttTx} published'),
                        Text(
                            'MQTT → BLE: ${relay.mqttRx} in / ${relay.bleTx} written'),
                        Text('Last bytes: ${relay.lastPayload}'),
                        Text('Last lat,lon: ${relay.lastPosition}'),
                      ]),
                ),
              ),
              ExpansionTile(
                title: const Text('Broker settings'),
                initiallyExpanded: relay.settings.host.isEmpty,
                children: [
                  _field(_host, 'Host'),
                  _field(_port, 'Port', number: true),
                  SwitchListTile(
                    title: const Text('Use TLS'),
                    value: relay.settings.useTls,
                    onChanged: relay.running
                        ? null
                        : (v) => setState(() => relay.settings.useTls = v),
                  ),
                  _field(_user, 'Username'),
                  _field(_pass, 'Password', obscure: true),
                  _field(_pair, 'Pair ID (same on both phones, long & random)'),
                  _field(_pubT,
                      'Custom publish topic (optional, e.g. user/feeds/atob)'),
                  _field(_subT,
                      'Custom subscribe topic (optional, e.g. user/feeds/btoa)'),
                  DropdownButtonFormField<String>(
                    initialValue: relay.settings.role,
                    decoration:
                        const InputDecoration(labelText: 'This phone is'),
                    items: const [
                      DropdownMenuItem(value: 'A', child: Text('Side A')),
                      DropdownMenuItem(value: 'B', child: Text('Side B')),
                    ],
                    onChanged: relay.running
                        ? null
                        : (v) => setState(() => relay.settings.role = v ?? 'A'),
                  ),
                ],
              ),
              ExpansionTile(
                title: const Text('ESP32 device'),
                initiallyExpanded: true,
                children: [
                  ListTile(
                    title: Text(relay.settings.lastDeviceId == null
                        ? 'No device saved'
                        : 'Saved: ${relay.settings.lastDeviceId}'),
                    trailing: TextButton(
                      onPressed: relay.scanning ? null : _scan,
                      child: Text(relay.scanning ? 'Scanning…' : 'Scan'),
                    ),
                  ),
                  for (final r in relay.scanResults)
                    ListTile(
                      dense: true,
                      title: Text(r.device.platformName.isEmpty
                          ? '(unnamed)'
                          : r.device.platformName),
                      subtitle:
                          Text('${r.device.remoteId.str}  RSSI ${r.rssi}'),
                      onTap: () async {
                        _applyFields();
                        relay.running
                            ? await relay.connectBle(r.device)
                            : relay.settings.lastDeviceId =
                                r.device.remoteId.str;
                        setState(() {});
                      },
                    ),
                ],
              ),
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child:
                    Text('Log', style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              for (final l in relay.logLines.take(40))
                Text(l,
                    style:
                        const TextStyle(fontFamily: 'monospace', fontSize: 11)),
            ],
          ),
        );
      },
    );
  }

  Widget _chip(String label, bool ok) => Chip(
        avatar: Icon(ok ? Icons.check_circle : Icons.cancel,
            color: ok ? Colors.green : Colors.red, size: 18),
        label: Text(label),
      );

  Widget _field(TextEditingController c, String label,
          {bool number = false, bool obscure = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: TextField(
          controller: c,
          enabled: !relay.running,
          obscureText: obscure,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          decoration: InputDecoration(
              labelText: label, border: const OutlineInputBorder()),
        ),
      );
}
