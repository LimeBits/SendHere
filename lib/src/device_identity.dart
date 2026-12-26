import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// Stable identity of the physical machine, independent of the app's
/// preferences store.
///
/// `sendhere-device-id` is random and lives in the sandbox container, so it
/// changes whenever that container is recreated (bundle-id change, reinstall,
/// wiped preferences). Peers then keep the old id as an offline conversation
/// next to the new one. The hardware UUID never moves, so advertising it lets
/// peers recognise the machine and merge the two conversations.
class DeviceIdentity {
  DeviceIdentity._();

  static const _channel = MethodChannel('sendhere/device_name');
  static String? _cached;
  static bool _resolved = false;

  /// A short, stable fingerprint for this machine, or null when it cannot be
  /// read (mobile platforms, or a sandbox that blocks the lookup). Peers fall
  /// back to name matching when this is null.
  static Future<String?> machineId() async {
    if (_resolved) return _cached;
    _resolved = true;
    final raw = await _readHardwareUuid();
    if (raw == null || raw.trim().isEmpty) return null;
    _cached = sha256
        .convert(utf8.encode(raw.trim().toLowerCase()))
        .toString()
        .substring(0, 16);
    return _cached;
  }

  static Future<String?> _readHardwareUuid() async {
    if (Platform.isMacOS || Platform.isIOS) {
      try {
        final value = await _channel.invokeMethod<String>('machineId');
        if (value != null && value.trim().isNotEmpty) return value.trim();
      } on PlatformException {
        // Fall through to the command-line probe below.
      } on MissingPluginException {
        // Same.
      }
    }
    try {
      if (Platform.isMacOS) {
        final result = await Process.run(
            '/usr/sbin/ioreg', ['-rd1', '-c', 'IOPlatformExpertDevice']);
        return RegExp(r'"IOPlatformUUID"\s*=\s*"([^"]+)"')
            .firstMatch(result.stdout.toString())
            ?.group(1);
      }
      if (Platform.isLinux) {
        final file = File('/etc/machine-id');
        if (await file.exists()) return (await file.readAsString()).trim();
      }
      if (Platform.isWindows) {
        final result = await Process.run('reg', [
          'query',
          r'HKLM\SOFTWARE\Microsoft\Cryptography',
          '/v',
          'MachineGuid',
        ]);
        return RegExp(r'MachineGuid\s+REG_SZ\s+([0-9a-fA-F-]+)')
            .firstMatch(result.stdout.toString())
            ?.group(1);
      }
    } catch (_) {
      // Best effort: a missing machine id must never block startup.
    }
    return null;
  }
}
