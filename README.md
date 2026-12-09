# BLE MQTT Relay

A Flutter mobile application that acts as a wireless gateway between Bluetooth Low Energy (BLE) sensor hardware and an MQTT broker. Part of the broader [SIoT Project](https://github.com/YOUR_USERNAME/SIoT) ecosystem.

The app scans for and connects to nearby BLE peripherals, subscribes to incoming GATT characteristic notifications, and relays sensor payloads to specified MQTT topics in real time (and forwards downlink commands from MQTT back to the BLE device).

## System Role

[Edge Hardware / BLE Sensor]  <-- BLE -->  [ble_mqtt_relay (Flutter App)]  <-- Wi-Fi/Cellular -->  [MQTT Broker & SIoT Backend]

## Prerequisites

- Flutter SDK: [e.g., Flutter 3.x+]
- Dart SDK: [e.g., Dart 3.x+]
- IDE: VS Code or Android Studio with Flutter/Dart extensions
- Physical Mobile Device: Android or iOS device (BLE scanning and peripheral connections do not work on standard emulators/simulators)
- Hardware & Broker: Powered-on BLE peripheral from the SIoT repository and a reachable MQTT broker

## Setup & Configuration

1. Clone the repository:
   git clone https://github.com/YOUR_USERNAME/ble_mqtt_relay.git
   cd ble_mqtt_relay

2. Install dependencies:
   flutter pub get

3. Configure BLE & MQTT parameters:
   Open [lib/main.dart or lib/config.dart] and update the connection constants to match your broker and firmware:
   - Broker Host / IP: [e.g., broker.hivemq.com or 192.168.1.X]
   - Broker Port: [e.g., 1883 / 8883]
   - MQTT Publish Topic (Uplink): [e.g., siot/sensors/telemetry]
   - MQTT Subscribe Topic (Downlink): [e.g., siot/sensors/command]
   - Target BLE Device Name / Prefix: [e.g., SIoT_Node]
   - BLE Service UUID: [e.g., 4fafc201-1fb5-459e-8fcc-c5c9c331914b]
   - BLE Characteristic UUID(s): [e.g., beb5483e-36e1-4688-b7f5-ea07361b26a8]

## Platform Permissions

- Android (android/app/src/main/AndroidManifest.xml): Requires BLUETOOTH_SCAN, BLUETOOTH_CONNECT, ACCESS_FINE_LOCATION, and INTERNET.
- iOS (ios/Runner/Info.plist): Requires NSBluetoothAlwaysUsageDescription and NSBluetoothPeripheralUsageDescription.

## Running the App

1. Enable Bluetooth and Location Services on your physical phone.
2. Connect via USB with USB Debugging enabled and run:
   flutter run
3. Scan for your BLE peripheral in the app, connect, and verify incoming payloads appear on your MQTT broker.

## Related Repositories

- [SIoT](https://github.com/YOUR_USERNAME/SIoT) — Main project repository containing embedded firmware, MQTT broker configuration, backend/cloud scripts, data analysis notebooks, and system documentation.
