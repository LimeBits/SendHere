import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:send_here/src/local_transfer_server.dart';
import 'package:send_here/src/message_history.dart';
import 'package:send_here/src/outbox.dart';
import 'package:send_here/src/transfer_event.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('imported photos use main app identity, owned outbox and sent history',
      () async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('sendhere-main-import-');
    final senderFiles = await Directory('${root.path}/sender').create();
    final receiverFiles = await Directory('${root.path}/receiver').create();
    final sender = LocalTransferServer(
      downloadDirectory: senderFiles,
      deviceName: '我的 iPhone',
      loadAsset: (asset) => File(asset).readAsBytes(),
    );
    final receiver = LocalTransferServer(
      downloadDirectory: receiverFiles,
      deviceName: '接收设备',
      loadAsset: (asset) => File(asset).readAsBytes(),
    );
    addTearDown(() async {
      await sender.stop();
      await receiver.stop();
      await root.delete(recursive: true);
    });
    await sender.start();
    await receiver.start();
    const normalIdentity = 'existing-main-iphone-id';
    sender.setLocalEndpoint(address: '127.0.0.1', deviceId: normalIdentity);
    receiver.setLocalEndpoint(address: '127.0.0.1', deviceId: 'receiver');
    final connection = receiver.events.firstWhere((event) =>
        event.type == TransferEventType.clientConnected &&
        event.deviceId == normalIdentity);
    await sender.connectToPeer(
      deviceId: 'receiver',
      deviceName: '接收设备',
      address: '127.0.0.1',
      peerPort: receiver.port,
      localDeviceId: normalIdentity,
    );
    final online = await connection.timeout(const Duration(seconds: 10));
    expect(online.clientName, '我的 iPhone');
    expect(receiver.hasDevice(normalIdentity), isTrue);

    final imported = File('${root.path}/导入照片.jpg');
    const bytes = [255, 216, 1, 2, 3, 4, 255, 217];
    await imported.writeAsBytes(bytes);
    final outbox = Outbox();
    final owned = await outbox.archiveFile(imported, senderFiles);
    final item = OutboxItem(
      id: Outbox.newId(),
      deviceId: 'receiver',
      deviceName: '接收设备',
      createdAt: DateTime.now(),
      type: TransferEventType.file,
      filePath: owned.path,
      fileName: '导入照片.jpg',
      fileSize: bytes.length,
    );
    await outbox.add(item);
    final restored = Outbox();
    await restored.load();
    expect(restored.items.single.id, item.id);
    // The importer can retire its own temporary copy once outbox.add returns.
    await imported.delete();
    expect(await owned.readAsBytes(), bytes);

    final received = receiver.events.firstWhere((event) =>
        event.type == TransferEventType.file &&
        event.direction == TransferDirection.received &&
        event.deviceId == normalIdentity);
    final completed = sender.events.firstWhere((event) =>
        event.type == TransferEventType.file &&
        event.direction == TransferDirection.sent &&
        event.transferId == item.id &&
        event.fileStatus == FileTransferStatus.completed);
    await outbox.updateStatus(item.id, FileTransferStatus.uploading);
    await sender.offerFileToDevice('receiver', owned,
        transferId: item.id, fileName: item.fileName);
    final incoming = await received.timeout(const Duration(seconds: 10));
    final sent = await completed.timeout(const Duration(seconds: 10));
    expect(incoming.clientName, '我的 iPhone');
    expect(incoming.deviceId, normalIdentity);
    expect(await File(incoming.localPath!).readAsBytes(), bytes);
    expect(sent.deviceId, 'receiver');
    expect(sent.fileName, item.fileName);
    final history = MessageHistory();
    await history.load(senderFiles);
    await history.record(sent);
    final reloaded = MessageHistory();
    await reloaded.load(senderFiles);
    expect(reloaded.items.single.transferId, item.id);
    expect(reloaded.items.single.fileStatus, FileTransferStatus.completed);
    await outbox.remove(item.id);
    expect(outbox.items, isEmpty);
  });
}
