import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'tap_pay_models.dart';

class TapPayService {
  static final _peripheral = FlutterBlePeripheral();

  /// Signal strength a phone held against this one reaches; phones a step
  /// away are well below it.
  static const _nearRssi = -55;

  static bool get supported => Platform.isIOS || Platform.isAndroid;

  static Future<void> _waitForBluetooth() async {
    if (Platform.isAndroid) {
      try {
        await FlutterBluePlus.turnOn();
      } catch (_) {}
    }
    final state = await FlutterBluePlus.adapterState
        .where((s) => s != BluetoothAdapterState.unknown &&
            s != BluetoothAdapterState.turningOn)
        .first
        .timeout(const Duration(seconds: 6),
            onTimeout: () => BluetoothAdapterState.unknown);
    switch (state) {
      case BluetoothAdapterState.on:
        return;
      case BluetoothAdapterState.unauthorized:
        throw const TapPayException(
          'Allow Fareenn to use Bluetooth in Settings to tap phones.',
        );
      case BluetoothAdapterState.unavailable:
        throw const TapPayException('This phone has no Bluetooth.');
      default:
        throw const TapPayException('Turn on Bluetooth to tap phones.');
    }
  }

  // ── Merchant: advertise the session ──────────────────────────────

  static Future<void> advertise(String code) async {
    final perm = await _peripheral.requestPermission();
    if (perm == PeripheralBluetoothState.denied ||
        perm == PeripheralBluetoothState.permanentlyDenied ||
        perm == PeripheralBluetoothState.restricted) {
      throw const TapPayException(
        'Allow Fareenn to use Bluetooth in Settings to take phone payments.',
      );
    }
    await _waitForBluetooth();
    try {
      await _peripheral.stop();
    } catch (_) {}
    final state = await _peripheral.start(
      advertiseData: AdvertiseDataCore(serviceUuid: tapUuidFor(code)),
    );
    if (state == PeripheralBluetoothState.unsupported) {
      throw const TapPayException(
        "This phone can't take phone payments. Use the card reader instead.",
      );
    }
  }

  static Future<void> stopAdvertising() async {
    try {
      await _peripheral.stop();
    } catch (_) {}
  }

  // ── Customer: find the merchant phone held against this one ──────

  static StreamSubscription<List<ScanResult>>? _sub;

  /// The session code of the Fareenn merchant phone being touched: the
  /// strongest advertisement, seen at least twice above [_nearRssi].
  static Future<String> findMerchant({
    Duration timeout = const Duration(seconds: 60),
  }) async {
    await _waitForBluetooth();
    await stopScan();
    final done = Completer<String>();
    final hits = <String, int>{};
    _sub = FlutterBluePlus.onScanResults.listen((results) {
      ScanResult? best;
      String? bestCode;
      for (final r in results) {
        if (DateTime.now().difference(r.timeStamp).inSeconds > 2) continue;
        for (final g in r.advertisementData.serviceUuids) {
          final code = tapCodeFrom(g.str128);
          if (code == null) continue;
          if (best == null || r.rssi > best.rssi) {
            best = r;
            bestCode = code;
          }
        }
      }
      if (best == null || bestCode == null || best.rssi < _nearRssi) return;
      final n = (hits[bestCode] ?? 0) + 1;
      hits[bestCode] = n;
      if (n >= 2 && !done.isCompleted) done.complete(bestCode);
    }, onError: (Object e) {
      if (!done.isCompleted) {
        done.completeError(const TapPayException('Bluetooth scan failed. Try again.'));
      }
    });
    try {
      await FlutterBluePlus.startScan(
        continuousUpdates: true,
        androidScanMode: AndroidScanMode.lowLatency,
      );
    } catch (_) {
      await stopScan();
      throw const TapPayException(
        'Allow Fareenn to use Bluetooth (Nearby devices) in Settings to tap phones.',
      );
    }
    try {
      return await done.future.timeout(
        timeout,
        onTimeout: () => throw const TapPayException(
          'No merchant phone found. Hold the phones back to back and try again.',
        ),
      );
    } finally {
      await stopScan();
    }
  }

  static Future<void> stopScan() async {
    await _sub?.cancel();
    _sub = null;
    try {
      if (FlutterBluePlus.isScanningNow) await FlutterBluePlus.stopScan();
    } catch (_) {}
  }
}
