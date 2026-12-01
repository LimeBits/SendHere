#!/usr/bin/env python3
"""Exercise the containing app's durable document import inbox with real files."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
SWIFT = r'''
import Foundation

@main
struct ImportStoreTests {
  static func main() throws {
    let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let original = work.appendingPathComponent("照片.jpg")
    let second = work.appendingPathComponent("附件.txt")
    try Data([1, 2, 3, 4]).write(to: original)
    try Data("second".utf8).write(to: second)
    let root = work.appendingPathComponent("app-support/DocumentImports", isDirectory: true)
    let store = try DocumentImportStore(root: root)
    let batch = try store.stage([original, second])
    let paths = store.paths(for: batch)
    precondition(paths.count == 2 && paths[0] != original.path)
    let staged = try Data(contentsOf: URL(fileURLWithPath: paths[0]))
    precondition(staged == Data([1, 2, 3, 4]))
    let restarted = try DocumentImportStore(root: root)
    precondition(restarted.batches.count == 1)
    precondition(restarted.paths(for: restarted.batches[0]) == paths)
    // Only files successfully archived by the normal outbox are acknowledged.
    try restarted.acknowledge(id: batch.id, archivedPaths: [paths[0]], cancelled: false)
    precondition(restarted.batches[0].relativeFiles.count == 1)
    precondition(!FileManager.default.fileExists(atPath: paths[0]))
    precondition(FileManager.default.fileExists(atPath: paths[1]))
    precondition(FileManager.default.fileExists(atPath: original.path))
    let retry = try DocumentImportStore(root: root)
    precondition(retry.paths(for: retry.batches[0]) == [paths[1]])
    try retry.acknowledge(id: batch.id, archivedPaths: ["/not-an-import"], cancelled: false)
    precondition(retry.batches.count == 1)
    try retry.acknowledge(id: batch.id, archivedPaths: [], cancelled: true)
    precondition(retry.batches.isEmpty)
    precondition(!FileManager.default.fileExists(atPath: paths[1]))
    precondition(FileManager.default.fileExists(atPath: second.path))
    let empty = try DocumentImportStore(root: root)
    precondition(empty.batches.isEmpty)
    // Missing/unsupported input must fail without adding a phantom import.
    do {
      _ = try empty.stage([work])
      fatalError("A folder was accepted as a file")
    } catch { precondition(empty.batches.isEmpty) }
    print("PASS: cold-start persistence, exact bytes, partial outbox acknowledgement, retry, cancellation and original-file safety")
  }
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix="sendhere-main-import-test-") as folder:
        work = Path(folder)
        source = work / "ImportStoreTests.swift"
        source.write_text(SWIFT)
        binary = work / "test-import"
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "5",
            str(ROOT / "ios/Runner/DocumentImportStore.swift"),
            str(source), "-o", str(binary),
        ], check=True)
        subprocess.run([str(binary), str(work)], check=True, timeout=30)


if __name__ == "__main__":
    main()
