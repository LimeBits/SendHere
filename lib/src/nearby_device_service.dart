import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_identity.dart';
import 'device_name.dart';

class NearbyDevice {
  const NearbyDevice({
    required this.id,
    required this.name,
    required this.address,
    required this.port,
    this.machineId,
  });

  final String id;
  final String name;
  final String address;
  final int port;

  /// Hardware fingerprint of the advertising machine (see [DeviceIdentity]).
  final String? machineId;
}

/// Publishes this desktop and maintains the list of nearby SendHere desktops.
/// Authentication tokens never appear in mDNS TXT records.
class NearbyDeviceService {
  static const serviceType = '_sendhere._tcp';
  final _devices = StreamController<List<NearbyDevice>>.broadcast();
  final _known = <String, NearbyDevice>{};

  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription? _subscription;
  String? deviceId;
  String? deviceName;
  String? machineId;

  Stream<List<NearbyDevice>> get devices => _devices.stream;

  /// The endpoint currently advertised for [deviceId], or null when the
  /// service is no longer visible. Lets callers redial a known device without
  /// waiting for the next change event on [devices].
  NearbyDevice? endpointFor(String deviceId) => _known[deviceId];

  Future<void> start({required int port}) async {
    await pause();
    final preferences = await SharedPreferences.getInstance();
    deviceId = preferences.getString('sendhere-device-id');
    if (deviceId == null) {
      deviceId = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      await preferences.setString('sendhere-device-id', deviceId!);
    }
    deviceName = await DeviceName.current();
    machineId = await DeviceIdentity.machineId();

    final service = BonsoirService(
      name: deviceName!,
      type: serviceType,
      port: port,
      attributes: {
        'v': '1',
        'id': deviceId!,
        'name': deviceName!,
        if (machineId != null) 'hw': machineId!,
      },
    );
    _broadcast = BonsoirBroadcast(service: service, printLogs: false);
    await _broadcast!.initialize();
    await _broadcast!.start();

    _discovery = BonsoirDiscovery(type: serviceType, printLogs: false);
    await _discovery!.initialize();
    _subscription = _discovery!.eventStream?.listen(_handleEvent);
    await _discovery!.start();
  }

  void _handleEvent(BonsoirDiscoveryEvent event) {
    final service = event.service;
    if (service == null) return;
    final id = service.attributes['id'];
    if (id == null || id == deviceId) return;

    if (event is BonsoirDiscoveryServiceFoundEvent) {
      service.resolve(_discovery!.serviceResolver);
      return;
    }
    if (event is BonsoirDiscoveryServiceResolvedEvent ||
        event is BonsoirDiscoveryServiceUpdatedEvent) {
      final address = service.hostAddresses.firstWhere(
          (address) =>
              InternetAddress.tryParse(address)?.type ==
              InternetAddressType.IPv4,
          orElse: () =>
              service.hostAddresses.isEmpty ? '' : service.hostAddresses.first);
      if (address.isEmpty) return;
      _known[id] = NearbyDevice(
        id: id,
        name: service.attributes['name'] ?? service.name,
        address: address,
        port: service.port,
        machineId: service.attributes['hw'],
      );
      _devices.add(
          _known.values.toList()..sort((a, b) => a.name.compareTo(b.name)));
    }
    if (event is BonsoirDiscoveryServiceLostEvent) {
      _known.remove(id);
      _devices.add(
          _known.values.toList()..sort((a, b) => a.name.compareTo(b.name)));
    }
  }

  Future<void> pause() async {
    await _subscription?.cancel();
    _subscription = null;
    await _discovery?.stop();
    _discovery = null;
    await _broadcast?.stop();
    _broadcast = null;
    machineId = null;
    _known.clear();
  }

  Future<void> dispose() async {
    await pause();
    await _devices.close();
  }
}
