import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:send_here/src/message_history.dart';
import 'package:send_here/src/outbox.dart';
import 'package:send_here/src/peer_dedupe.dart';
import 'package:send_here/src/transfer_event.dart';
import 'package:shared_preferences/shared_preferences.dart';

PeerFingerprint peer(
  String id, {
  String name = 'Bruce的MacBook Pro 16',
  bool online = false,
  bool computer = true,
  String? machineId,
  String? tailscale,
}) =>
    PeerFingerprint(
      id: id,
      name: name,
      online: online,
      isComputer: computer,
      machineId: machineId,
      tailscaleAddress: tailscale,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('isLikelySameMachine', () {
    test('merges records that share a hardware fingerprint', () {
      expect(
        isLikelySameMachine(
          peer('old', name: '旧名字', machineId: 'hw1'),
          peer('new', name: '新名字', machineId: 'hw1', online: true),
        ),
        isTrue,
      );
    });

    test('keeps records with different hardware fingerprints apart', () {
      expect(
        isLikelySameMachine(
          peer('old', name: 'MacBook Pro', machineId: 'hw1'),
          peer('new', name: 'MacBook Pro', machineId: 'hw2', online: true),
        ),
        isFalse,
      );
    });

    test('merges records that remember the same Tailscale address', () {
      expect(
        isLikelySameMachine(
          peer('old', name: "Bruce's Mac mini", tailscale: '100.101.220.98'),
          peer('new',
              name: 'Bruce’s Mac mini', tailscale: '100.101.220.98'),
        ),
        isTrue,
      );
    });

    test('refuses to merge when Tailscale addresses disagree', () {
      expect(
        isLikelySameMachine(
          peer('old', name: 'MacBook Pro', tailscale: '100.1.1.1'),
          peer('new', name: 'MacBook Pro', tailscale: '100.2.2.2'),
        ),
        isFalse,
      );
    });

    test('merges the same name across quote and spacing differences', () {
      expect(
        isLikelySameMachine(
          peer('old', name: 'Bruce’s Mac mini'),
          peer('new', name: "Bruce's  Mac mini", online: true),
        ),
        isTrue,
      );
    });

    test('merges a renamed machine with a short suffix', () {
      expect(
        isLikelySameMachine(
          peer('old', name: 'Bruce的MacBook Pro'),
          peer('new', name: 'Bruce的MacBook Pro i9', online: true),
        ),
        isTrue,
      );
    });

    test('does not merge different machines whose names only share a stem',
        () {
      expect(
        isLikelySameMachine(
          peer('old', name: 'Bruce的MacBook Pro 16'),
          peer('new', name: 'Bruce的MacBook Pro i9', online: true),
        ),
        isFalse,
      );
    });

    test('never merges online, browser or identical records', () {
      expect(
        isLikelySameMachine(
          peer('old', online: true),
          peer('new', online: true),
        ),
        isFalse,
      );
      expect(
        isLikelySameMachine(
          peer('old', name: 'iPhone', computer: false),
          peer('new', name: 'iPhone', online: true),
        ),
        isFalse,
      );
      expect(
        isLikelySameMachine(
          peer('same'),
          peer('same', online: true),
        ),
        isFalse,
      );
    });

    test('normalises punctuation and case', () {
      expect(normalizePeerName('Bruce’s  Mac-mini!'), 'brucesmacmini');
    });
  });

  test('outbox moves queued sends onto the surviving peer id', () async {
    final outbox = Outbox();
    await outbox.add(OutboxItem(
      id: 'queued',
      deviceId: 'stale-id',
      deviceName: 'Bruce的MacBook Pro',
      createdAt: DateTime(2026, 12, 26),
      type: TransferEventType.text,
      text: '还在排队',
    ));
    await outbox.add(OutboxItem(
      id: 'other',
      deviceId: 'other-device',
      deviceName: 'Other',
      createdAt: DateTime(2026, 12, 26),
      type: TransferEventType.text,
      text: '不相关',
    ));

    await outbox.rekeyDevice('stale-id', 'live-id');

    final restored = Outbox();
    await restored.load();
    expect(restored.items.map((item) => item.deviceId),
        containsAll(<String>['live-id', 'other-device']));
    expect(restored.items.any((item) => item.deviceId == 'stale-id'), isFalse);
  });

  test('history moves stored messages onto the surviving peer id', () async {
    final directory = await Directory.systemTemp.createTemp('sendhere-merge');
    addTearDown(() => directory.delete(recursive: true));
    final history = MessageHistory();
    await history.load(directory);
    await history.record(TransferEvent(
      type: TransferEventType.text,
      createdAt: DateTime(2026, 12, 26),
      text: '旧会话的消息',
      deviceId: 'stale-id',
      clientName: 'Bruce的MacBook Pro',
    ));
    await history.record(TransferEvent(
      type: TransferEventType.text,
      createdAt: DateTime(2026, 12, 26),
      text: '另一个设备',
      deviceId: 'other-device',
      clientName: 'Other',
    ));

    await history.rekeyDevice('stale-id', 'live-id');

    final restored = MessageHistory();
    await restored.load(directory);
    expect(restored.items.where((item) => item.deviceId == 'live-id'),
        hasLength(1));
    expect(restored.items.where((item) => item.deviceId == 'other-device'),
        hasLength(1));
    expect(restored.items.any((item) => item.deviceId == 'stale-id'), isFalse);
  });
}
