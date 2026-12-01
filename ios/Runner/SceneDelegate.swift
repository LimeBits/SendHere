import Flutter
import UIKit
import UserNotifications

class SceneDelegate: FlutterSceneDelegate {
  private var documentController: UIDocumentInteractionController?
  private var notificationAuthorizationRequested = false
  private var importStore: DocumentImportStore?
  private var importChannel: FlutterMethodChannel?
  private var dartImportReady = false
  private var inFlightImportID: String?
  private var pausedImportID: String?
  private var pendingImportError: String?

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    sendHereLaunchBreadcrumb("native: scene willConnect")
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    // A cold document import arrives here, not in openURLContexts.
    acceptImportedFiles(connectionOptions.urlContexts.map(\.url).filter(\.isFileURL))

    DispatchQueue.main.async { [weak self] in
      self?.configureChannels()
      sendHereLaunchBreadcrumb("native: channels ready")
    }
  }

  private func configureChannels() {
    guard let controller = window?.rootViewController as? FlutterViewController else { return }

    let channel = FlutterMethodChannel(
      name: "sendhere/share_intake", binaryMessenger: controller.binaryMessenger)
    importChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "ready" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.dartImportReady = true
      result(nil)
      DispatchQueue.main.async { self?.flushImportedFiles() }
    }
    presentImportErrorIfNeeded()

    let deviceNameChannel = FlutterMethodChannel(
      name: "sendhere/device_name", binaryMessenger: controller.binaryMessenger)
    deviceNameChannel.setMethodCallHandler { call, result in
      guard call.method == "get" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
      result(name.isEmpty ? UIDevice.current.model : name)
    }

    // Showing a QR code that another phone is about to scan must survive the
    // auto-lock timer: a locked iPhone suspends SendHere, its sockets go away,
    // and the scan lands on a port nothing is listening on.
    let screenChannel = FlutterMethodChannel(
      name: "sendhere/screen", binaryMessenger: controller.binaryMessenger)
    screenChannel.setMethodCallHandler { call, result in
      guard call.method == "keepAwake" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let arguments = call.arguments as? [String: Any]
      UIApplication.shared.isIdleTimerDisabled = arguments?["enabled"] as? Bool ?? false
      result(nil)
    }

    let notificationChannel = FlutterMethodChannel(
      name: "sendhere/notifications", binaryMessenger: controller.binaryMessenger)
    notificationChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "setUnreadCount":
        let arguments = call.arguments as? [String: Any]
        UIApplication.shared.applicationIconBadgeNumber = arguments?["count"] as? Int ?? 0
        result(nil)
      case "show":
        let arguments = call.arguments as? [String: Any]
        self?.showNotification(
          title: arguments?["title"] as? String ?? "SendHere",
          body: arguments?["body"] as? String ?? "你收到了新消息")
        result(nil)
      case "getPermission":
        self?.notificationPermissionStatus { result($0) }
      case "requestPermission":
        self?.requestNotificationPermission { result($0) }
      case "openSettings":
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else {
          result(FlutterError(code: "settings_unavailable", message: "无法打开系统设置", details: nil))
          return
        }
        UIApplication.shared.open(settingsURL)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let fileChannel = FlutterMethodChannel(
      name: "sendhere/mobile_file", binaryMessenger: controller.binaryMessenger)
    fileChannel.setMethodCallHandler { [weak self, weak controller] call, result in
      guard let arguments = call.arguments as? [String: Any],
            let path = arguments["path"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard FileManager.default.fileExists(atPath: path) else {
        result(FlutterError(code: "file_missing", message: "文件已不存在", details: path))
        return
      }

      if call.method == "saveImage" {
        guard let image = UIImage(contentsOfFile: path) else {
          result(FlutterError(code: "image_unavailable", message: "无法读取图片文件", details: path))
          return
        }
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        result(nil)
        return
      }
      guard call.method == "open" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let documentController = UIDocumentInteractionController(url: URL(fileURLWithPath: path))
      self?.documentController = documentController
      guard let view = controller?.view else {
        result(FlutterError(code: "view_unavailable", message: "无法显示文件", details: nil))
        return
      }
      documentController.presentOptionsMenu(
        from: view.bounds, in: view, animated: true)
      result(nil)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let files = URLContexts.map(\.url).filter(\.isFileURL)
    if files.isEmpty {
      super.scene(scene, openURLContexts: URLContexts)
      return
    }
    acceptImportedFiles(files)
  }

  private func documentImportStore() throws -> DocumentImportStore {
    if let store = importStore { return store }
    let support = try FileManager.default.url(for: .applicationSupportDirectory,
      in: .userDomainMask, appropriateFor: nil, create: true)
    let store = try DocumentImportStore(root: support.appendingPathComponent("DocumentImports", isDirectory: true))
    importStore = store
    return store
  }

  private func acceptImportedFiles(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    do {
      let store = try documentImportStore()
      let batch = try store.stage(urls.sorted { $0.path < $1.path })
      sendHereLaunchBreadcrumb("import: staged \(batch.relativeFiles.count) file(s), batch=\(batch.id)")
      flushImportedFiles()
    } catch {
      sendHereLaunchBreadcrumb("import: failed \(error.localizedDescription)")
      pendingImportError = error.localizedDescription
      presentImportErrorIfNeeded()
    }
  }

  private func flushImportedFiles() {
    guard dartImportReady, inFlightImportID == nil, let channel = importChannel else { return }
    do {
      let store = try documentImportStore()
      guard let batch = store.batches.first(where: { $0.id != pausedImportID }) else { return }
      inFlightImportID = batch.id
      sendHereLaunchBreadcrumb("import: handoff \(batch.relativeFiles.count) file(s) to main app")
      channel.invokeMethod("intake", arguments: store.paths(for: batch)) { [weak self] reply in
        guard let self = self else { return }
        self.inFlightImportID = nil
        guard let receipt = reply as? [String: Any] else {
          self.pausedImportID = batch.id
          sendHereLaunchBreadcrumb("import: no outbox acknowledgement; preserving batch")
          return
        }
        let paths = receipt["queuedPaths"] as? [String] ?? []
        let cancelled = receipt["cancelled"] as? Bool ?? false
        do {
          try store.acknowledge(id: batch.id, archivedPaths: paths, cancelled: cancelled)
          sendHereLaunchBreadcrumb("import: queued=\(paths.count), cancelled=\(cancelled)")
          if store.batches.contains(where: { $0.id == batch.id }) {
            self.pausedImportID = batch.id
          }
          self.flushImportedFiles()
        } catch {
          self.pausedImportID = batch.id
          self.pendingImportError = error.localizedDescription
          self.presentImportErrorIfNeeded()
        }
      }
    } catch {
      pendingImportError = error.localizedDescription
      presentImportErrorIfNeeded()
    }
  }

  private func presentImportErrorIfNeeded() {
    guard let message = pendingImportError, let controller = window?.rootViewController,
          controller.presentedViewController == nil else { return }
    pendingImportError = nil
    let alert = UIAlertController(title: "无法导入文件", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "知道了", style: .default))
    controller.present(alert, animated: true)
  }

  private func notificationPermissionStatus(completion: @escaping (String) -> Void) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      completion(Self.permissionLabel(settings.authorizationStatus))
    }
  }

  private func requestNotificationPermission(completion: @escaping (String) -> Void) {
    notificationAuthorizationRequested = true
    UNUserNotificationCenter.current().requestAuthorization(
      options: [.alert, .badge, .sound]
    ) { _, _ in
      self.notificationPermissionStatus(completion: completion)
    }
  }

  private static func permissionLabel(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized:
      return "authorized"
    case .provisional:
      return "provisional"
    case .denied:
      return "denied"
    case .ephemeral:
      return "ephemeral"
    case .notDetermined:
      return "notDetermined"
    @unknown default:
      return "notDetermined"
    }
  }

  private func showNotification(title: String, body: String) {
    let scheduleNotification = {
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = .default
      let request = UNNotificationRequest(
        identifier: UUID().uuidString,
        content: content,
        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false))
      UNUserNotificationCenter.current().add(request)
    }

    guard !notificationAuthorizationRequested else {
      scheduleNotification()
      return
    }
    requestNotificationPermission { permission in
      if permission == "authorized" || permission == "provisional" {
        scheduleNotification()
      }
    }
  }
}
