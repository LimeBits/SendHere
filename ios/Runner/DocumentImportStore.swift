import Foundation

/// A durable inbox for files handed to the containing app by iOS document
/// import. It owns copies only: source files and security-scoped URLs are never
/// removed. A batch is acknowledged only after Flutter has archived its files
/// in the ordinary outbox, or the user explicitly cancels.
final class DocumentImportStore {
  struct Batch: Codable {
    let id: String
    var relativeFiles: [String]
  }

  let root: URL
  private(set) var batches: [Batch] = []
  private var manifest: URL { root.appendingPathComponent("inbox.json") }

  init(root: URL) throws {
    self.root = root
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: manifest.path) {
      // Never silently discard a damaged manifest: surface it to the user.
      batches = try JSONDecoder().decode([Batch].self, from: Data(contentsOf: manifest))
      for batch in batches {
        guard UUID(uuidString: batch.id) != nil,
              batch.relativeFiles.allSatisfy({ path in
                !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
              }) else {
          throw NSError(domain: "SendHere.Import", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "导入队列格式错误，原文件未被修改。"])
        }
      }
    }
  }

  @discardableResult
  func stage(_ urls: [URL]) throws -> Batch {
    guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else {
      throw NSError(domain: "SendHere.Import", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "没有收到有效的文件地址。"])
    }
    let id = UUID().uuidString
    let folder = root.appendingPathComponent(id, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var names: [String] = []
    do {
      for (index, source) in urls.enumerated() {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var copyError: Error?
        let relative = "\(index)/\(source.lastPathComponent)"
        let destination = folder.appendingPathComponent(relative)
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
          do {
            let values = try readableURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else {
              throw NSError(domain: "SendHere.Import", code: 3,
                            userInfo: [NSLocalizedDescriptionKey: "暂不支持文件夹，请先压缩为 zip。"])
            }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: readableURL, to: destination)
          } catch { copyError = error }
        }
        if let error = coordinationError { throw error }
        if let error = copyError { throw error }
        names.append(relative)
      }
      let batch = Batch(id: id, relativeFiles: names)
      batches.append(batch)
      do { try save() } catch { batches.removeLast(); throw error }
      return batch
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }

  func paths(for batch: Batch) -> [String] {
    batch.relativeFiles.map { root.appendingPathComponent(batch.id).appendingPathComponent($0).path }
  }

  /// Only copies whose exact paths were acknowledged are retired. Failed
  /// files remain in the manifest for the next app launch.
  func acknowledge(id: String, archivedPaths: [String], cancelled: Bool) throws {
    guard let index = batches.firstIndex(where: { $0.id == id }) else { return }
    let previous = batches
    let current = batches[index]
    let acknowledged = Set(archivedPaths)
    let currentPaths = paths(for: current)
    let remaining = cancelled ? [] : zip(current.relativeFiles, currentPaths)
      .filter { !acknowledged.contains($0.1) }.map { $0.0 }
    if remaining.isEmpty { batches.remove(at: index) }
    else { batches[index].relativeFiles = remaining }
    do { try save() } catch { batches = previous; throw error }
    if remaining.isEmpty {
      try? FileManager.default.removeItem(at: root.appendingPathComponent(id))
    } else {
      for path in currentPaths where acknowledged.contains(path) {
        try? FileManager.default.removeItem(atPath: path)
      }
    }
  }

  private func save() throws {
    try JSONEncoder().encode(batches).write(to: manifest, options: .atomic)
  }
}
