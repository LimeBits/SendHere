import Cocoa
import FlutterMacOS
import UserNotifications

/// Owns the menu bar item. A single strong static reference keeps both the
/// status item and its action target alive for the whole app lifetime; an
/// item created on a short-lived object silently disappears from the menu bar.
final class StatusBarController: NSObject {
  static let shared = StatusBarController()

  private var statusItem: NSStatusItem?
  private(set) weak var mainWindow: NSWindow?
  private var notificationAuthorizationRequested = false

  /// Live badge total, so the menu can offer "mark all read" only when there is
  /// something to clear.
  private var unreadCount = 0

  func remember(window: NSWindow) {
    mainWindow = window
  }

  func install() {
    guard statusItem == nil else { return }

    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    guard let button = item.button else { return }

    button.image = Self.makeIcon()
    button.imagePosition = .imageLeft
    button.target = self
    button.action = #selector(statusItemClicked)
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    button.toolTip = "SendHere · 传到这（左键打开窗口，右键菜单）"

    statusItem = item
    requestNotificationAuthorization()
  }

  func setUnreadCount(_ count: Int) {
    unreadCount = count
    guard let button = statusItem?.button else { return }
    button.title = count > 0 ? " \(min(count, 99))" : ""
    button.toolTip = count > 0
      ? "SendHere · \(count) 条未读消息（左键打开窗口，右键菜单）"
      : "SendHere · 传到这（左键打开窗口，右键菜单）"
  }

  func showNotification(title: String, body: String) {
    // Flutter stays in the resumed lifecycle state when a macOS window loses
    // focus. Use AppKit window state so notifications still work after the
    // user switches apps, minimizes, or hides SendHere.
    guard shouldPresentIncomingNotification else { return }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    let request = UNNotificationRequest(
      identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }

  var shouldPresentIncomingNotification: Bool {
    guard let window = mainWindow else { return true }
    return !NSApp.isActive || !window.isVisible || window.isMiniaturized || !window.isKeyWindow
  }

  private func requestNotificationAuthorization() {
    guard !notificationAuthorizationRequested else { return }
    notificationAuthorizationRequested = true
    UNUserNotificationCenter.current().requestAuthorization(
      options: [.alert, .sound]) { _, _ in }
  }

  @objc private func statusItemClicked() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      presentMenu()
    } else {
      showMainWindow()
    }
  }

  private func presentMenu() {
    guard let statusItem else { return }
    let menu = NSMenu()
    let open = NSMenuItem(
      title: "打开 SendHere", action: #selector(showMainWindow), keyEquivalent: "")
    let update = NSMenuItem(
      title: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "")
    let quit = NSMenuItem(title: "退出 SendHere", action: #selector(quitApp), keyEquivalent: "q")
    // Offered only when a badge is lit: it is the one action that can clear a
    // counter left behind by a device that no longer has a sidebar row.
    let markRead = NSMenuItem(
      title: "清除未读标记（\(unreadCount)）", action: #selector(markAllRead), keyEquivalent: "")
    let items = unreadCount > 0 ? [open, markRead, update, quit] : [open, update, quit]
    for menuItem in items {
      menuItem.target = self
      menu.addItem(menuItem)
      if menuItem !== quit { menu.addItem(NSMenuItem.separator()) }
    }

    // Attaching the menu only for this click keeps left-click as a direct
    // window activation rather than a menu toggle.
    statusItem.menu = menu
    statusItem.button?.performClick(nil)
    statusItem.menu = nil
  }

  @objc func showMainWindow() {
    // A menu-bar launch restores the regular app policy, which makes the
    // reopened window behave like a normal foreground application again.
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    let window = mainWindow ?? NSApp.windows.first
    window?.makeKeyAndOrderFront(nil)
    window?.deminiaturize(nil)
  }

  @objc private func quitApp() {
    NSApp.terminate(nil)
  }

  @objc private func checkForUpdates() {
    showMainWindow()
    UpdateMenuBridge.shared.requestCheck()
  }

  /// Dart owns the counters; it clears them and reports the new total back via
  /// `setUnreadCount`, so the status item title updates from that callback.
  @objc private func markAllRead() {
    UpdateMenuBridge.shared.requestMarkAllRead()
  }

  private static func makeIcon() -> NSImage? {
    // Like VoxHere, use a monochrome template rather than a fixed light-grey
    // mark. AppKit then supplies the correct contrast for both light and dark
    // menu bars, including the older macOS 12 status-bar appearance.
    let size = NSSize(width: 16, height: 16)
    let image = NSImage(size: size)
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let context = NSGraphicsContext.current else { return nil }
    context.shouldAntialias = true

    NSColor.black.setFill()
    NSBezierPath(
      roundedRect: NSRect(x: 0.6, y: 0.6, width: 14.8, height: 14.8),
      xRadius: 4.1,
      yRadius: 4.1).fill()

    let arrow = NSBezierPath()
    arrow.lineWidth = 1.55
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round

    // A bidirectional transfer mark cut out from the template silhouette.
    arrow.move(to: NSPoint(x: 3.5, y: 8.0))
    arrow.line(to: NSPoint(x: 12.5, y: 8.0))
    arrow.move(to: NSPoint(x: 5.6, y: 9.9))
    arrow.line(to: NSPoint(x: 3.5, y: 8.0))
    arrow.line(to: NSPoint(x: 5.6, y: 6.1))
    arrow.move(to: NSPoint(x: 10.4, y: 9.9))
    arrow.line(to: NSPoint(x: 12.5, y: 8.0))
    arrow.line(to: NSPoint(x: 10.4, y: 6.1))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current?.compositingOperation = .clear
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()

    image.isTemplate = true
    return image
  }
}

/// Files handed to SendHere from outside the app: Finder's 服务 menu, the
/// 「打开方式」 item, and a drop onto the Dock icon all end up here.
///
/// Paths are held rather than forwarded immediately. None of those entry
/// points waits for Flutter to start, so on a cold launch the event arrives
/// before the engine has built the channel and anything sent then would be
/// dropped on the floor. The queue is flushed once Dart reports it is ready.
final class ShareIntake {
  static let shared = ShareIntake()

  private var channel: FlutterMethodChannel?
  private var pending: [String] = []
  private var dartReady = false

  func attach(_ channel: FlutterMethodChannel) {
    self.channel = channel
  }

  func accept(paths: [String]) {
    guard !paths.isEmpty else { return }
    pending.append(contentsOf: paths)
    flushIfReady()
  }

  func markReady() {
    dartReady = true
    flushIfReady()
  }

  private func flushIfReady() {
    guard dartReady, let channel = channel, !pending.isEmpty else { return }
    let paths = pending
    pending = []
    // Sharing from Finder is an explicit "show me this in SendHere", so the
    // window comes forward before the device picker appears.
    StatusBarController.shared.showMainWindow()
    channel.invokeMethod("intake", arguments: paths)
  }
}

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    StatusBarController.shared.install()
    addCheckForUpdatesMenuItem()
    // Registers this object as the handler for the 服务 menu item declared in
    // Info.plist. Without the provider the item appears in Finder and does
    // nothing when chosen.
    NSApp.servicesProvider = self
    NSUpdateDynamicServices()
  }

  /// Picked from Finder's 服务 menu (右键 → 服务 → 发送到 SendHere).
  ///
  /// The signature is fixed by AppKit: the menu item names this selector in
  /// Info.plist, and the pasteboard carries the selected files. Failures are
  /// reported back through `error` so Finder shows them, rather than the item
  /// silently doing nothing.
  @objc func shareFilesToSendHere(
    _ pboard: NSPasteboard,
    userData: String,
    error: AutoreleasingUnsafeMutablePointer<NSString>
  ) {
    let urls = pboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    let paths = urls.filter(\.isFileURL).map(\.path)
    guard !paths.isEmpty else {
      error.pointee = "没有找到可以发送的文件" as NSString
      return
    }
    ShareIntake.shared.accept(paths: paths)
  }

  /// A drop on the Dock icon, or 「打开方式 → SendHere」. Both arrive as open
  /// requests; App Sandbox already grants read access to files the user opened
  /// this way, so the paths are passed straight through.
  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    guard !paths.isEmpty else { return }
    ShareIntake.shared.accept(paths: paths)
  }

  /// Adds "检查更新…" under the app menu, just after "关于 SendHere".
  private func addCheckForUpdatesMenuItem() {
    guard let appMenu = NSApp.mainMenu?.item(at: 0)?.submenu else { return }
    let item = NSMenuItem(
      title: "检查更新…", action: #selector(checkForUpdatesFromMenu), keyEquivalent: "")
    item.target = self
    let insertAt = min(1, appMenu.items.count)
    appMenu.insertItem(item, at: insertAt)
  }

  @objc private func checkForUpdatesFromMenu() {
    NSApp.activate(ignoringOtherApps: true)
    UpdateMenuBridge.shared.requestCheck()
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // This callback is invoked only after the final app window genuinely
    // closed. Retain the process for transfers and the menu-bar item, then
    // switch to accessory mode so macOS removes SendHere from the Dock.
    NSApp.setActivationPolicy(.accessory)
    return false
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    StatusBarController.shared.showMainWindow()
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
