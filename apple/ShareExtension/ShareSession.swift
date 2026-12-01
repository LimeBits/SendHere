import Foundation
import UniformTypeIdentifiers
import Darwin

struct SharePeer {
  let key: String
  let name: String
  let baseURL: URL
}

/// A share extension owns its own network session. It does not rely on the
/// containing Flutter application being alive or on an App Group entitlement.
/// All files are staged inside the extension sandbox before provider callbacks
/// return, since provider URLs cease to be valid when those callbacks return.
final class ShareSession: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  var onChange: (() -> Void)?
  private(set) var peers: [SharePeer] = []
  private(set) var files: [URL] = []
  private(set) var status = "正在读取共享文件…"
  private(set) var prepared = false
  private(set) var sending = false
  private(set) var finished = false
  private var services: [NetService] = []
  private let browser = NetServiceBrowser()
  private var workspace: URL?
  private var closed = false
  private var failures: [String] = []
  private var identitySocket: URLSessionWebSocketTask?
  private lazy var senderID: String = {
    let key = "share-sender-id"
    let defaults = UserDefaults.standard
    let id = defaults.string(forKey: key) ?? UUID().uuidString
    defaults.set(id, forKey: key)
    return id
  }()
  private lazy var network: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 600
    return URLSession(configuration: config)
  }()

  func start(items: [NSExtensionItem]) {
    browser.delegate = self
    browser.searchForServices(ofType: "_sendhere._tcp.", inDomain: "local.")
    let providers = items.flatMap { $0.attachments ?? [] }
    guard !providers.isEmpty else {
      status = "没有可发送的文件。请从照片或文件中重新分享。"
      onChange?()
      return
    }
    do {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("share-" + UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      workspace = folder
      prepare(providers, index: 0, folder: folder)
    } catch { fail(error.localizedDescription) }
  }

  private func prepare(_ providers: [NSItemProvider], index: Int, folder: URL) {
    guard !closed else { return }
    guard index < providers.count else {
      prepared = !files.isEmpty && failures.isEmpty
      status = failures.isEmpty
        ? "已选择 \(files.count) 个文件，请选择设备后发送。"
        : "以下文件读取失败，请取消后重新选择：\(failures.joined(separator: "、"))"
      onChange?()
      return
    }
    let provider = providers[index]
    // Finder supplies the original file URL as well as converted content.
    // Prefer that URL to avoid receiving generic names like "text.txt".
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, error in
        guard let self = self else { return }
        var source = item as? URL
        if source == nil, let data = item as? Data { source = URL(dataRepresentation: data, relativeTo: nil) }
        self.stage(source: source, error: error, label: provider.suggestedName, providers: providers, index: index, folder: folder)
      }
      return
    }
    let candidates = provider.registeredTypeIdentifiers
    guard let type = candidates.first(where: {
      guard let uti = UTType($0) else { return false }
      return uti.conforms(to: .data) && !uti.conforms(to: .url)
    }) else {
      failures.append(provider.suggestedName ?? "第 \(index + 1) 项（不支持的类型）")
      prepare(providers, index: index + 1, folder: folder)
      return
    }
    provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, error in
      self?.stage(source: url, error: error, label: provider.suggestedName, providers: providers, index: index, folder: folder)
    }
  }

  private func stage(source: URL?, error: Error?, label: String?, providers: [NSItemProvider], index: Int, folder: URL) {
    // Do the copy synchronously within the provider's callback lifetime.
    var result: Result<URL, Error>
    do {
      guard let source = source, source.isFileURL else {
        throw error ?? NSError(domain: "SendHere.Share", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法读取文件"])
      }
      let scoped = source.startAccessingSecurityScopedResource()
      defer { if scoped { source.stopAccessingSecurityScopedResource() } }
      let values = try source.resourceValues(forKeys: [.isRegularFileKey])
      guard values.isRegularFile == true else {
        throw NSError(domain: "SendHere.Share", code: 2, userInfo: [NSLocalizedDescriptionKey: "暂不支持文件夹，请先压缩为 zip"])
      }
      let subfolder = folder.appendingPathComponent(String(index), isDirectory: true)
      try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
      var filename = (label?.isEmpty == false ? label! : source.lastPathComponent) as NSString
      filename = filename.lastPathComponent as NSString
      if filename.length == 0 || filename == "." || filename == ".." {
        filename = source.lastPathComponent as NSString
      }
      if filename.pathExtension.isEmpty, !source.pathExtension.isEmpty {
        filename = (filename.appendingPathExtension(source.pathExtension) ?? filename as String) as NSString
      }
      let destination = subfolder.appendingPathComponent(filename as String)
      try FileManager.default.copyItem(at: source, to: destination)
      result = .success(destination)
    } catch { result = .failure(error) }
    DispatchQueue.main.async { [weak self] in
      guard let self = self, !self.closed else { return }
      switch result {
      case .success(let url): self.files.append(url)
      case .failure(let error): self.failures.append("\(label ?? "第 \(index + 1) 项")：\(error.localizedDescription)")
      }
      self.prepare(providers, index: index + 1, folder: folder)
    }
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
    guard !closed else { return }
    services.append(service)
    service.delegate = self
    service.resolve(withTimeout: 8)
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
    peers.removeAll { $0.key == service.name }
    services.removeAll { $0.name == service.name }
    onChange?()
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    status = "无法发现设备（\(errorDict)）。请检查本地网络权限和 Wi-Fi。"
    onChange?()
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard !closed, sender.port > 0 else { return }
    // Only advertise remote hosts; sharing back to this computer is not useful.
    let own = Self.localIPv4Addresses()
    for address in sender.addresses ?? [] {
      var ip = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let resolved = address.withUnsafeBytes { buffer -> Bool in
        guard let base = buffer.baseAddress else { return false }
        let socket = base.assumingMemoryBound(to: sockaddr.self)
        guard socket.pointee.sa_family == sa_family_t(AF_INET) else { return false }
        return getnameinfo(socket, socklen_t(address.count), &ip, socklen_t(ip.count), nil, 0, NI_NUMERICHOST) == 0
      }
      guard resolved else { continue }
      let host = String(cString: ip)
      guard !own.contains(host), let url = URL(string: "http://\(host):\(sender.port)") else { continue }
      peers.removeAll { $0.key == sender.name }
      peers.append(SharePeer(key: sender.name, name: sender.name, baseURL: url))
      peers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      onChange?()
      break
    }
  }

  private static func localIPv4Addresses() -> Set<String> {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    var values = Set<String>()
    var entry = head
    while let item = entry {
      defer { entry = item.pointee.ifa_next }
      guard let address = item.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
        values.insert(String(cString: host))
      }
    }
    return values
  }

  func send(to peer: SharePeer, senderName: String) {
    guard prepared, !sending, !finished else { return }
    sending = true
    status = "正在连接 \(peer.name)…"
    onChange?()
    network.dataTask(with: peer.baseURL.appendingPathComponent("api/peer-session")) { [weak self] data, response, error in
      DispatchQueue.main.async {
        guard let self = self, !self.closed else { return }
        guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
              let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["token"] as? String, !token.isEmpty else {
          self.fail("连接失败：\(error?.localizedDescription ?? "对方未返回有效会话")。请确认对方 App 在前台。")
          return
        }
        self.registerIdentity(peer: peer, token: token, senderName: senderName)
      }
    }.resume()
  }

  /// Uploading with an arbitrary device ID alone stores a file but does not
  /// create a visible conversation in existing receivers. Register via the
  /// same WebSocket identify message as a browser before starting uploads.
  /// Keep this socket alive until the share sheet closes, so its conversation
  /// stays available while the receiver processes incoming file events.
  private func registerIdentity(peer: SharePeer, token: String, senderName: String) {
    var components = URLComponents(url: peer.baseURL, resolvingAgainstBaseURL: false)!
    components.scheme = "ws"
    components.path = "/ws"
    components.queryItems = [URLQueryItem(name: "token", value: token)]
    guard let url = components.url else {
      fail("无法建立共享会话，请重新选择设备。")
      return
    }
    identitySocket?.cancel(with: .normalClosure, reason: nil)
    let socket = network.webSocketTask(with: url)
    identitySocket = socket
    socket.resume()
    let payload: [String: Any] = [
      "type": "identify", "id": senderID,
      "name": senderName + " · 共享", "agent": "系统共享"
    ]
    let message = String(data: try! JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!
    socket.send(.string(message)) { [weak self] error in
      DispatchQueue.main.async {
        guard let self = self, !self.closed else { return }
        guard error == nil else {
          self.fail("建立共享会话失败：\(error!.localizedDescription)。文件尚未发送。")
          return
        }
        // A round trip verifies the socket is live after identify has been
        // written. Do not treat obtaining an upload token as a connection.
        socket.sendPing { [weak self] error in
          DispatchQueue.main.async {
            guard let self = self, !self.closed else { return }
            guard error == nil else {
              self.fail("共享会话已断开，文件尚未发送。请重试。")
              return
            }
            self.receiveIdentityMessages(socket)
            self.upload(index: 0, peer: peer, token: token, senderName: senderName)
          }
        }
      }
    }
  }

  private func receiveIdentityMessages(_ socket: URLSessionWebSocketTask) {
    socket.receive { [weak self] result in
      DispatchQueue.main.async {
        guard let self = self, !self.closed else { return }
        if case .success = result { self.receiveIdentityMessages(socket) }
        // A failure is handled by the upload's HTTP error path. Never replace
        // an already-confirmed transfer result with a late socket close.
      }
    }
  }

  private func upload(index: Int, peer: SharePeer, token: String, senderName: String) {
    guard !closed else { return }
    guard index < files.count else {
      sending = false
      finished = true
      status = "已发送 \(files.count) 个文件到 \(peer.name)。"
      onChange?()
      return
    }
    status = "正在发送 \(index + 1)/\(files.count)：\(files[index].lastPathComponent)\n请保持此窗口打开。"
    onChange?()
    var request = URLRequest(url: peer.baseURL.appendingPathComponent("api/upload"))
    request.httpMethod = "POST"
    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    request.setValue(token, forHTTPHeaderField: "x-sendhere-token")
    request.setValue(Self.encode(senderName + " · 共享"), forHTTPHeaderField: "x-sendhere-client-name")
    request.setValue(senderID, forHTTPHeaderField: "x-sendhere-device-id")
    request.setValue(Self.encode(files[index].lastPathComponent), forHTTPHeaderField: "x-sendhere-file-name")
    network.uploadTask(with: request, fromFile: files[index]) { [weak self] data, response, error in
      DispatchQueue.main.async {
        guard let self = self, !self.closed else { return }
        guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
              let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["ok"] as? Bool == true else {
          self.fail("发送中断：已确认成功 \(index)/\(self.files.count) 个。\(error?.localizedDescription ?? "对方拒绝接收")。请到接收端核对后重新分享剩余文件。")
          self.prepared = false // Do not retry a whole batch and duplicate earlier files.
          self.onChange?()
          return
        }
        self.upload(index: index + 1, peer: peer, token: token, senderName: senderName)
      }
    }.resume()
  }

  private static func encode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()")) ?? "file"
  }

  private func fail(_ message: String) {
    status = message
    sending = false
    onChange?()
  }

  func close() {
    closed = true
    browser.stop()
    services.forEach { $0.stop() }
    identitySocket?.cancel(with: .normalClosure, reason: nil)
    network.invalidateAndCancel()
    // Only remove files owned by this invocation, never provider originals.
    if let workspace = workspace { try? FileManager.default.removeItem(at: workspace) }
  }
}
