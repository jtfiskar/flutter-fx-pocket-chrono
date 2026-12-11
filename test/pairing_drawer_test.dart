import 'package:chrono_lite/models/chronograph_device.dart';
import 'package:chrono_lite/widgets/pairing_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';

/// The pairing drawer's lists, for the device in its card: a Pocket Pro
/// whose link is down can be connected again by hand.
void main() {
  const id = 'AA:BB:CC:DD:EE:FF';

  ScanResult advert() => ScanResult(
        device: BluetoothDevice.fromId(id),
        advertisementData: AdvertisementData(
          advName: 'FX Pocket Pro',
          txPowerLevel: null,
          appearance: null,
          connectable: true,
          manufacturerData: const <int, List<int>>{},
          serviceData: const <Guid, List<int>>{},
          serviceUuids: const <Guid>[],
        ),
        rssi: -60,
        timeStamp: DateTime.now(),
      );

  ChronographDevice pocketPro() => ChronographDevice(
        remoteId: id,
        name: 'FX Pocket Pro',
        deviceType: ChronographDeviceType.pocketPro,
        rssi: 0,
        batteryPercent: 0,
        lastSeen: DateTime.now(),
      );

  Future<List<String>> pickedOn(
    WidgetTester tester, {
    required bool lost,
    required String tab,
    bool connecting = false,
  }) async {
    final picked = <String>[];
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: PairingDrawer(
            scanResults: <ScanResult>[advert()],
            isScanning: true,
            selectedDeviceId: id,
            savedDeviceId: id,
            connectedDevice: pocketPro(),
            isDeviceLost: lost,
            connectingDeviceId: connecting ? id : null,
            onStartScan: () {},
            onStopScan: () {},
            onSelectDevice: picked.add,
            onDisconnect: () {},
            onForget: () {},
          ),
        ),
      ),
    ));
    await tester.tap(find.text(tab));
    await tester.pump();
    final connect = find.text('CONNECT');
    if (connect.evaluate().isNotEmpty) await tester.tap(connect);
    await tester.pump();
    return picked;
  }

  testWidgets('saved: a live link is ACTIVE, with nothing to connect',
      (tester) async {
    expect(await pickedOn(tester, lost: false, tab: 'Saved'), isEmpty);
    expect(find.text('ACTIVE'), findsOneWidget);
  });

  testWidgets('saved: its link down and in range, it offers CONNECT',
      (tester) async {
    expect(await pickedOn(tester, lost: true, tab: 'Saved'), <String>[id]);
    expect(find.text('ACTIVE'), findsNothing);
    expect(find.text('IN RANGE'), findsOneWidget);
  });

  testWidgets('saved: being connected, it is not offered again',
      (tester) async {
    // The platform's connection state starts at disconnected, so the link
    // reads as down while an attempt is under way: picking it then would
    // call off the attempt.
    expect(
      await pickedOn(tester, lost: true, connecting: true, tab: 'Saved'),
      isEmpty,
    );
    expect(find.text('ACTIVE'), findsOneWidget);
  });

  testWidgets('nearby: a live link is in the card, not the list',
      (tester) async {
    expect(await pickedOn(tester, lost: false, tab: 'Nearby'), isEmpty);
    expect(find.text('Scanning · found 0'), findsOneWidget);
  });

  testWidgets('nearby: its link down, it is listed to CONNECT, not ACTIVE',
      (tester) async {
    expect(await pickedOn(tester, lost: true, tab: 'Nearby'), <String>[id]);
    expect(find.text('Scanning · found 1'), findsOneWidget);
    expect(find.text('ACTIVE'), findsNothing);
  });

  testWidgets('nearby: being connected, it is not listed', (tester) async {
    expect(
      await pickedOn(tester, lost: true, connecting: true, tab: 'Nearby'),
      isEmpty,
    );
    expect(find.text('Scanning · found 0'), findsOneWidget);
  });
}
