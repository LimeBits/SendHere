#!/usr/bin/env python3
"""Compile the native sharing engine and exercise it against a local receiver."""
import json
from pathlib import Path
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parent.parent
received = []


class Receiver(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        assert self.path == "/api/peer-session"
        body = json.dumps({"token": "test-share-token"}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        assert self.path == "/api/upload"
        assert self.headers["x-sendhere-token"] == "test-share-token"
        assert self.headers["x-sendhere-device-id"]
        data = self.rfile.read(int(self.headers["Content-Length"]))
        received.append((self.headers["x-sendhere-file-name"], data))
        body = b'{"ok":true}'
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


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
    print("PASS: provider staging, session handshake, file upload, completion, cancellation and cleanup")
  }
}
'''


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), Receiver)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        with tempfile.TemporaryDirectory(prefix="sendhere-share-test-") as work:
            work = Path(work)
            source = work / "ShareSmokeTest.swift"
            source.write_text(SWIFT)
            original = work / "hello.txt"
            original.write_bytes(b"SendHere native share engine test\n")
            binary = work / "test-share"
            subprocess.run([
                "xcrun", "swiftc", "-swift-version", "5",
                str(ROOT / "apple/ShareExtension/ShareSession.swift"),
                str(source), "-o", str(binary),
            ], check=True)
            subprocess.run([str(binary), str(original), f"http://127.0.0.1:{server.server_port}"], check=True, timeout=45)
            assert len(received) == 1, received
            assert received[0] == ("hello.txt", original.read_bytes()), received
            print("PASS: receiver verified exact file bytes and authenticated upload headers")
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    main()
