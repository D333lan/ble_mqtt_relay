import 'dart:async';
import 'dart:math';
import 'package:typed_data/typed_data.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Nordic UART Service UUIDs. Your ESP32 firmware must advertise/use the same.
final Guid kServiceUuid = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
final Guid kRxUuid =
    Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e'); // phone -> ESP32 (write)
final Guid kTxUuid =
    Guid('6e400003-b5a3-f393-e0a9-e50e24dcca9e'); // ESP32 -> phone (notify)

class RelaySettings {
  String host = '';
  int port = 8883;
  bool useTls = true;
  String username = '';
  String password = '';
  String pairId = ''; // long random string, shared by both phones
  String role = 'A'; // 'A' or 'B'
  String? lastDeviceId;

  String get _other => role == 'A' ? 'B' : 'A';
  String get base => 'myapp/$pairId';
  String get pubTopic => '$base/${role}to$_other';
  String get subTopic => '$base/${_other}to$role';
  String get statusTopic => '$base/status/$role';
  String get peerStatusTopic => '$base/status/$_other';

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    host = p.getString('host') ?? host;
    port = p.getInt('port') ?? port;
    useTls = p.getBool('tls') ?? useTls;
    username = p.getString('user') ?? username;
    password = p.getString('pass') ?? password;
    pairId = p.getString('pair') ?? pairId;
    role = p.getString('role') ?? role;
    lastDeviceId = p.getString('lastDevice');
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('host', host);
    await p.setInt('port', port);
    await p.setBool('tls', useTls);
    await p.setString('user', username);
    await p.setString('pass', password);
    await p.setString('pair', pairId);
    await p.setString('role', role);
    if (lastDeviceId != null) await p.setString('lastDevice', lastDeviceId!);
  }
}

class RelayService extends ChangeNotifier {
  final RelaySettings settings = RelaySettings();

  // ---- state exposed to UI ----
  bool running = false;
  BluetoothConnectionState bleState = BluetoothConnectionState.disconnected;
  bool mqttUp = false;
  String peerStatus = 'unknown';
  List<ScanResult> scanResults = [];
  bool scanning = false;
  int bleRx = 0, bleTx = 0, mqttRx = 0, mqttTx = 0;
  String lastPayload = '-';
  String lastPosition = '-';
  final List<String> logLines = [];

  // ---- internals ----
  MqttServerClient? _mqtt;
  BluetoothDevice? _device;
  BluetoothCharacteristic? _rxChar;
  StreamSubscription? _bleConnSub, _scanSub, _mqttSub;
  Timer? _bleRetry, _mqttRetry;

  // Newest position message from the twin's MQTT topic (live or retained). It is replayed to the ESP32,
  // marked as possibly old, every time BLE becomes ready, so the ESP32 starts with the twin's last known
  // position instead of waiting for the twin's next publish.
  Uint8List? _lastPeerPayload;

  Future<void> init() => settings.load();

  void _log(String m) {
    final t = DateTime.now().toIso8601String().substring(11, 19);
    logLines.insert(0, '$t  $m');
    if (logLines.length > 200) logLines.removeLast();
    notifyListeners();
  }

  // ================= public control =================

  Future<void> start() async {
    await settings.save();
    running = true;
    _log('Relay starting (role ${settings.role})');
    notifyListeners();
    await _connectMqtt();
    final id = settings.lastDeviceId;
    if (id != null && _device == null) {
      await connectBle(BluetoothDevice.fromId(id));
    } else if (_device != null) {
      await connectBle(_device!);
    }
  }

  Future<void> stop() async {
    running = false;
    _bleRetry?.cancel();
    _mqttRetry?.cancel();
    await _bleConnSub?.cancel();
    _bleConnSub = null;
    try {
      await _device?.disconnect();
    } catch (_) {}
    _rxChar = null;
    await _mqttSub?.cancel();
    if (_mqtt != null) {
      try {
        _publish(settings.statusTopic, 'offline'.codeUnits, retain: true);
      } catch (_) {}
      _mqtt!.disconnect();
      _mqtt = null;
    }
    mqttUp = false;
    bleState = BluetoothConnectionState.disconnected;
    _log('Relay stopped');
    notifyListeners();
  }

  // ================= BLE =================

  Future<void> startScan() async {
    scanResults = [];
    scanning = true;
    notifyListeners();
    await _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((r) {
      scanResults = r;
      notifyListeners();
    });
    try {
      await FlutterBluePlus.startScan(
        withServices: [kServiceUuid],
        timeout: const Duration(seconds: 8),
      );
      await FlutterBluePlus.isScanning.where((s) => s == false).first;
    } catch (e) {
      _log('Scan error: $e');
    }
    scanning = false;
    notifyListeners();
  }

  Future<void> connectBle(BluetoothDevice d) async {
    _device = d;
    settings.lastDeviceId = d.remoteId.str;
    await settings.save();
    await _bleConnSub?.cancel();
    _bleConnSub = d.connectionState.listen((s) async {
      bleState = s;
      notifyListeners();
      if (s == BluetoothConnectionState.connected) {
        _log('BLE connected');
        await _setupGatt(d);
      } else if (running) {
        _log('BLE disconnected');
        _scheduleBleRetry();
      }
    });
    await _tryBleConnect();
  }

  Future<void> _tryBleConnect() async {
    final d = _device;
    if (d == null || !running) return;
    try {
      await d.connect(timeout: const Duration(seconds: 15));
    } catch (e) {
      _log('BLE connect failed: $e');
      _scheduleBleRetry();
    }
  }

  void _scheduleBleRetry() {
    if (!running || (_bleRetry?.isActive ?? false)) return;
    _bleRetry = Timer(const Duration(seconds: 3), () {
      if (running && bleState != BluetoothConnectionState.connected) {
        _tryBleConnect();
      }
    });
  }

  Future<void> _setupGatt(BluetoothDevice d) async {
    try {
      final services = await d.discoverServices();
      final svc = services.firstWhere((s) => s.uuid == kServiceUuid);
      _rxChar = svc.characteristics.firstWhere((c) => c.uuid == kRxUuid);
      final tx = svc.characteristics.firstWhere((c) => c.uuid == kTxUuid);
      await tx.setNotifyValue(true);
      final sub = tx.onValueReceived.listen(_onBleData);
      d.cancelWhenDisconnected(sub);
      _log('BLE ready (notifications on)');
      await _sendLastKnown();
    } catch (e) {
      _log('GATT setup failed: $e');
      try {
        await d.disconnect();
      } catch (_) {}
    }
  }

  // ESP32 -> phone -> MQTT
  void _onBleData(List<int> data) {
    if (data.isEmpty) return;
    bleRx++;
    _remember(data);
    if (mqttUp && _mqtt != null) {
      _publish(settings.pubTopic, data, retain: true);
      mqttTx++;
    }
    notifyListeners();
  }

  // MQTT -> phone -> ESP32. Returns true if the bytes were written.
  Future<bool> _writeBle(List<int> bytes) async {
    final c = _rxChar;
    if (c == null || bleState != BluetoothConnectionState.connected) return false;
    var ok = false;
    try {
      await c.write(bytes, withoutResponse: c.properties.writeWithoutResponse);
      bleTx++;
      ok = true;
    } catch (e) {
      _log('BLE write failed: $e');
    }
    notifyListeners();
    return ok;
  }

  // Sends the twin's last known position to the ESP32 with an "L:" prefix. The prefix tells the firmware
  // this value may be old: it uses it only until a live twin packet (LoRa or BLE) has arrived since it
  // booted, and ignores it afterwards. Does nothing if there is no position yet or BLE isn't ready;
  // _setupGatt() calls this again once BLE is up.
  Future<void> _sendLastKnown() async {
    final p = _lastPeerPayload;
    if (p == null) return;
    if (await _writeBle([...'L:'.codeUnits, ...p])) {
      _log('Sent last-known twin position to ESP32 (marked old)');
    }
  }

  // ================= MQTT =================

  Future<void> _connectMqtt() async {
    if (!running) return;
    final s = settings;
    final id = 'relay_${s.role}_${Random().nextInt(1 << 31)}';

    final c = MqttServerClient.withPort(s.host, id, s.port)
      ..secure = s.useTls
      ..keepAlivePeriod = 30
      ..autoReconnect = true
      ..resubscribeOnAutoReconnect = true
      ..logging(on: false);

    c.onConnected = () {
      mqttUp = true;
      _log('MQTT connected');
      notifyListeners();
    };
    c.onAutoReconnect = () {
      mqttUp = false;
      _log('MQTT reconnecting...');
      notifyListeners();
    };
    c.onAutoReconnected = () {
      mqttUp = true;
      _log('MQTT reconnected');
      _publish(s.statusTopic, 'online'.codeUnits, retain: true);
      notifyListeners();
    };
    c.onDisconnected = () {
      mqttUp = false;
      notifyListeners();
      if (running) _scheduleMqttRetry();
    };

    c.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(id)
        .withWillTopic(s.statusTopic)
        .withWillMessage('offline')
        .withWillQos(MqttQos.atLeastOnce)
        .withWillRetain()
        .startClean();

    _mqtt = c;
    try {
      final u = s.username.isEmpty ? null : s.username;
      final p = s.username.isEmpty ? null : s.password;
      await c.connect(u, p);
    } catch (e) {
      _log('MQTT connect failed: $e');
      c.disconnect();
      return; // onDisconnected schedules the retry
    }

    if (c.connectionStatus?.state != MqttConnectionState.connected) {
      _log('MQTT not connected: ${c.connectionStatus}');
      c.disconnect();
      return;
    }

    c.subscribe(s.subTopic, MqttQos.atMostOnce);
    c.subscribe(s.peerStatusTopic, MqttQos.atLeastOnce);
    await _mqttSub?.cancel();
    _mqttSub = c.updates!.listen(_onMqtt);
    _publish(s.statusTopic, 'online'.codeUnits, retain: true);
  }

  void _scheduleMqttRetry() {
    if (!running || (_mqttRetry?.isActive ?? false)) return;
    _mqttRetry = Timer(const Duration(seconds: 5), () {
      if (running && !mqttUp) _connectMqtt();
    });
  }

  void _publish(String topic, List<int> data,
      {bool retain = false, MqttQos qos = MqttQos.atMostOnce}) {
    final b = MqttClientPayloadBuilder()
      ..addBuffer(Uint8Buffer()..addAll(data));
    _mqtt?.publishMessage(topic, qos, b.payload!, retain: retain);
  }

  void _onMqtt(List<MqttReceivedMessage<MqttMessage?>> events) {
    for (final e in events) {
      final m = e.payload as MqttPublishMessage;
      final bytes = Uint8List.fromList(m.payload.message);
      if (e.topic == settings.subTopic) {
        mqttRx++;
        _remember(bytes);
        _lastPeerPayload = bytes;
        // MQTT 3.1.1: the broker sets the retain flag only on a retained message delivered because we just
        // subscribed. Messages the twin publishes while we are subscribed arrive with it cleared. So a
        // retained delivery is the twin's last known position (possibly old), anything else is live.
        if (m.header?.retain ?? false) {
          _log('Retained (last-known) twin position received');
          _sendLastKnown();
        } else {
          _writeBle(bytes);
        }
      } else if (e.topic == settings.peerStatusTopic) {
        peerStatus = String.fromCharCodes(bytes);
      }
    }
    notifyListeners();
  }

  // ================= debug helpers (relay itself never needs these) =================

  void _remember(List<int> data) {
    lastPayload =
        data.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    if (data.length >= 8) {
      final bd = ByteData.sublistView(Uint8List.fromList(data));
      final lat = bd.getInt32(0, Endian.little) / 1e7;
      final lon = bd.getInt32(4, Endian.little) / 1e7;
      lastPosition = '${lat.toStringAsFixed(6)}, ${lon.toStringAsFixed(6)}';
    }
  }
}
