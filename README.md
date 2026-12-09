# ESP32 Pointer Relay (Flutter)

A phone app that bridges the [ESP32 LoRa Pointer](../esp32-lora-pointer) device to the internet. The
pointer talks to its twin over LoRa. When the two are out of LoRa range, this app picks up the
pointer's position over **Bluetooth LE**, publishes it to an **MQTT broker**, and feeds the twin's
latest position back to the pointer, so the arrow keeps working over mobile data.

```
 Pointer A ──BLE──> Phone A ──MQTT──> Broker <──MQTT── Phone B <──BLE── Pointer B
     ^                                                                     ^
     └──────────────────────────── LoRa (when in range) ───────────────────┘
```

> **Note on this README:** it was written from the pointer firmware's BLE protocol, not from this app's
> source. Items marked **TODO** are things I could not know (package choices, topic names, screens).
> Fill those in or delete them before publishing.

## Features

- Scans for and connects to a device advertising as `ESP32-Pointer`
- Subscribes to the pointer's position notifications and publishes them to MQTT
- Subscribes to the twin's MQTT topic and writes each new position to the pointer
- Replays the twin's last-known position to the pointer after (re)connecting, marked as possibly old
- Reconnects automatically to BLE and MQTT after a drop
- TODO: background operation (foreground service on Android), connection status screen, log view

## How it works

### BLE side

The pointer exposes a Nordic-UART-style service:

| Role | UUID |
|------|------|
| Service | `6e400001-b5a3-f393-e0a9-e50e24dcca9e` |
| RX (app writes to pointer) | `6e400002-b5a3-f393-e0a9-e50e24dcca9e` |
| TX (pointer notifies app) | `6e400003-b5a3-f393-e0a9-e50e24dcca9e` |

The firmware requires **both** characteristics to exist, so the app should look for the service UUID
rather than the device name alone.

| Direction | Payload | Meaning |
|-----------|---------|---------|
| Pointer to app (notify) | `lat,lon,seq` | The pointer's own position. Sent when you subscribe, then every 120 s (if the firmware's `BLE_SEND_OWN_POSITION` is on) |
| App to pointer (write) | `lat,lon` or `lat,lon,seq` | A **live** twin position. Becomes the target |
| App to pointer (write) | `L:lat,lon[,seq]` | A **replayed last-known** twin position, which may be old |

Rules the app must respect, because the firmware enforces them:

- Messages are limited to **63 characters**. Longer writes are truncated.
- The firmware ignores a write while the previous one is still being processed, so don't write in
  bursts. Space writes out by a second or more.
- `0,0` is rejected as a position.
- Always prefix replayed or retained broker values with `L:`. The firmware accepts an `L:` value only
  until the first live packet (LoRa or BLE) arrives after boot, so old broker data can never overwrite
  live data. Send values that arrive live without the prefix.

### MQTT side

TODO: confirm against the app's code. The firmware comments mention an Adafruit IO free tier limit of
30 messages/min, which is why the pointer's BLE send interval is 120 s.

| Setting | Value |
|---------|-------|
| Broker | TODO (e.g. `io.adafruit.com`, or your own Mosquitto / HiveMQ / EMQX) |
| Port | TODO (8883 for TLS is strongly recommended) |
| Publish topic | TODO (this device's position) |
| Subscribe topic | TODO (the twin's position) |
| Payload | `lat,lon,seq` (same text format as BLE) |
| Retained | The twin's last position needs to be **retained** on the broker for the `L:` replay to work |

Each phone publishes to its own topic and subscribes to the other's, so the two apps need
mirrored topic settings.

## Requirements

- Flutter SDK TODO (version, e.g. 3.x) and Dart to match
- A phone with Bluetooth LE: Android 6+ or iOS TODO
- An ESP32 Pointer flashed with `USE_BLE` set to 1
- An MQTT broker account you control

## Packages

TODO: confirm from `pubspec.yaml`. Typical choices for this job:

| Purpose | Package |
|---------|---------|
| BLE | `flutter_blue_plus` |
| MQTT | `mqtt_client` |
| Permissions | `permission_handler` |
| Background work | `flutter_foreground_task` or `flutter_background_service` |
| Settings storage | `shared_preferences` (and `flutter_secure_storage` for credentials) |

## Setup

```bash
git clone <your-repo-url>
cd <repo>
flutter pub get
```

### Configuration

Keep broker credentials out of git. TODO: describe how the app takes them. Two common options:

1. **Entered in the app's settings screen** and stored with `flutter_secure_storage`. Nothing is committed.
2. **A local config file** that is git-ignored:

   ```dart
   // lib/config.dart  (listed in .gitignore, copy from lib/config.example.dart)
   const mqttHost = 'broker.example.com';
   const mqttPort = 8883;
   const mqttUser = '...';
   const mqttKey  = '...';
   const publishTopic   = '...';
   const subscribeTopic = '...';
   ```

### Android

Permissions in `android/app/src/main/AndroidManifest.xml`:

```xml
<!-- Android 12+ -->
<uses-permission android:name="android.permission.BLUETOOTH_SCAN"
    android:usesPermissionFlags="neverForLocation" />
<uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
<!-- Android 11 and older need location to scan -->
<uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
<uses-permission android:name="android.permission.INTERNET" />
<!-- Only if you relay in the background with a foreground service -->
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
```

Also turn off battery optimisation for the app on aggressive vendors (Xiaomi, Huawei, Samsung and similar),
or the OS will kill the relay when the screen is off.

### iOS

In `ios/Runner/Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Connects to your ESP32 Pointer to relay its position.</string>
<key>UIBackgroundModes</key>
<array>
  <string>bluetooth-central</string>
</array>
```

iOS limits what an app can do in the background. Expect the relay to be less reliable with the
screen locked than on Android.

## Run

```bash
flutter run
```

1. Power the pointer. Check that its BT dot in the top-right of the OLED is hollow (no phone).
2. Open the app, allow Bluetooth permissions, and enter your broker settings.
3. Tap scan, pick `ESP32-Pointer`. The BT dot on the OLED turns solid.
4. The pointer sends its position straight away once you subscribe. You should see it published to your broker.
5. Do the same with the twin's phone. Each pointer's target should then update from the other's position.

## Testing without a second device

- Publish a test position to the subscribe topic from any MQTT client:
  `mosquitto_pub -h <host> -p 8883 --cafile <ca> -u <user> -P <key> -t <topic> -m "51.507351,-0.127758,1"`
- Use a BLE tool such as nRF Connect to write `51.507351,-0.127758` to the RX characteristic. The
  pointer's serial output shows `BLE rx -> twin position ...`.
- On the pointer's serial monitor, `p` prints the BLE state and the target source.

## Troubleshooting

- **Pointer not found when scanning:** check that it was flashed with `USE_BLE 1`, that it isn't
  already connected to another phone, and that Bluetooth and the scan permission are granted.
  Scan by service UUID.
- **Connects but nothing is published:** the app must **subscribe to notifications** on the TX
  characteristic. The pointer only sends once subscribed. It also only sends with a **fresh GPS fix**
  and only if `BLE_SEND_OWN_POSITION` is true.
- **Pointer ignores positions from the app:** check the payload is plain `lat,lon[,seq]` with a dot
  decimal separator, and not `0,0`. Check the pointer's serial output for `rx ignored (not lat,lon)`.
  Make sure the phone's locale isn't turning `.` into `,` when formatting numbers.
- **Old broker value never applies:** the `L:` replay is ignored once a live packet has arrived
  since the pointer's last boot. That is intended.
- **Relay stops with the screen off:** background restrictions. See the Android and iOS notes above.
- **Broker rate-limits or disconnects you:** the free Adafruit IO tier allows about 30 messages/min.
  Keep publish intervals long and don't republish on every notification.

## Privacy and security

- The app handles **precise location** for you and your twin, and sends it to a broker. Use a broker
  you trust, with **TLS** and per-user credentials.
- Topics are effectively shared secrets on many brokers. Pick non-guessable topic names, or use
  per-user ACLs.
- Don't commit credentials, and don't ship them inside a published APK or IPA.
- Retained messages keep a user's last location on the broker until they are overwritten or deleted.

## Project structure

TODO: replace with your real layout, for example:

```
lib/
├── main.dart
├── ble/        # scanning, connection, characteristic read/write
├── mqtt/       # broker connection, publish/subscribe
├── relay/      # glue: BLE notify -> MQTT publish, MQTT message -> BLE write
└── ui/         # screens
```

## Related

- Firmware: [esp32-lora-pointer](../esp32-lora-pointer), BLE protocol in its README

## License

TODO: MIT, matching the firmware repo.
