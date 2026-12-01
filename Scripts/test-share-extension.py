#!/usr/bin/env python3
"""Exercise native sharing against the actual Flutter LocalTransferServer."""
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent

DART = r'''
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:send_here/src/local_transfer_server.dart';
import 'package:send_here/src/transfer_event.dart';

void main() {
  test('native share registers a visible conversation before uploading', () async {
    final directory = Directory(Platform.environment['SHARE_TEST_RECEIVED']!);
    final registered = <String>{};
    final rows = <Map<String, dynamic>>[];
    final server = LocalTransferServer(downloadDirectory: directory, deviceName: 'Native share test receiver');
    final subscription = server.events.listen((event) {
      if (event.type == TransferEventType.clientConnected && event.deviceId != null) {
        registered.add(event.deviceId!);
      }
      if (event.type == TransferEventType.file) {
        rows.add({
          'name': event.fileName,
          'sender': event.clientName,
          'id': event.deviceId,
          'conversationRegistered': registered.contains(event.deviceId),
          'socketIdentified': event.deviceId != null && server.hasDevice(event.deviceId!),
          'content': File(event.localPath!).readAsStringSync(),
        });
      }
    });
    final client = HttpClient();
    try {
      await server.start();
      final base = 'http://127.0.0.1:${server.port}';
      // Build88's HTTP-only upload returned ok but did not create the device
      // row which the UI requires. Keep this negative control as a regression.
      final request = await client.getUrl(Uri.parse('$base/api/peer-session'));
      final response = await request.close();
      final token = (jsonDecode(await utf8.decoder.bind(response).join()) as Map)['token'];
      final upload = await client.postUrl(Uri.parse('$base/api/upload'));
      upload.headers.set('content-type', 'application/octet-stream');
      upload.headers.set('x-sendhere-token', token);
      upload.headers.set('x-sendhere-client-name', 'Orphan control');
      upload.headers.set('x-sendhere-device-id', 'orphan-control');
      upload.headers.set('x-sendhere-file-name', 'orphan.txt');
      upload.add(utf8.encode('orphan control'));
      final receipt = await upload.close();
      expect(receipt.statusCode, 200);
      expect((jsonDecode(await utf8.decoder.bind(receipt).join()) as Map)['ok'], true);
      expect(rows.length, 1);
      expect(rows.first['conversationRegistered'], false);
      print('PASS: reproduced HTTP-success-without-visible-conversation regression');
      final original = File(Platform.environment['SHARE_TEST_FIXTURE']!);
      final result = await Process.run(Platform.environment['SHARE_TEST_BINARY']!, [original.path, base]);
      print(result.stdout);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(rows.length, 2);
      final actual = rows[1];
      expect(actual['name'], 'hello.txt');
      expect(actual['content'], original.readAsStringSync());
      expect(actual['sender'], 'Test Mac · 共享');
      expect(actual['conversationRegistered'], true);
      expect(actual['socketIdentified'], true);
      print('PASS: real receiver registered conversation BEFORE the file event with matching sender ID and exact bytes');
    } finally {
      client.close(force: true);
      await subscription.cancel();
      await server.stop();
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
'''

SWIFT = r'''
import Foundation
import AppKit

@main
struct ShareSmokeTest {
  static func wait(_ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(20)
    while !predicate() && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(predicate(), "Timed out waiting for sharing engine")
  }
  static func main() throws {
    let original = URL(fileURLWithPath: CommandLine.arguments[1])
    let session = ShareSession()
    let item = NSExtensionItem()
    let provider = NSItemProvider(contentsOf: original)!
    provider.suggestedName = original.lastPathComponent
    item.attachments = [provider]
    session.start(items: [item])
    wait { session.prepared }
    precondition(session.files.count == 1)
    precondition(session.files[0] != original)
    let staged = session.files[0]
    let stagedData = try Data(contentsOf: staged)
    let originalData = try Data(contentsOf: original)
    precondition(stagedData == originalData)
    let peer = SharePeer(key: "receiver", name: "Test receiver", baseURL: URL(string: CommandLine.arguments[2])!)
    session.send(to: peer, senderName: "Test Mac")
    wait { session.finished }
    precondition(!session.sending)
    session.close()
    precondition(FileManager.default.fileExists(atPath: original.path))
    precondition(!FileManager.default.fileExists(atPath: staged.path))
    let cancelSession = ShareSession()
    cancelSession.start(items: [item])
    wait { cancelSession.prepared }
    cancelSession.close()
    precondition(!cancelSession.finished)
    precondition(FileManager.default.fileExists(atPath: original.path))
    print("PASS: staging, WebSocket identify, upload, completion, cancellation and cleanup")
  }
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix="sendhere-share-test-") as work:
        work = Path(work)
        source = work / "ShareSmokeTest.swift"
        source.write_text(SWIFT)
        dart = work / "native_share_test.dart"
        dart.write_text(DART)
        downloads = work / "received"
        downloads.mkdir()
        original = work / "hello.txt"
        original.write_bytes(b"SendHere native share engine test\n")
        binary = work / "test-share"
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "5",
            str(ROOT / "apple/ShareExtension/ShareSession.swift"),
            str(source), "-o", str(binary),
        ], check=True)
        env = dict(os.environ, SHARE_TEST_RECEIVED=str(downloads),
                   SHARE_TEST_FIXTURE=str(original), SHARE_TEST_BINARY=str(binary))
        subprocess.run(["flutter", "test", "--no-pub", "--reporter", "expanded", str(dart)],
                       cwd=ROOT, env=env, check=True, timeout=150)


if __name__ == "__main__":
    main()
