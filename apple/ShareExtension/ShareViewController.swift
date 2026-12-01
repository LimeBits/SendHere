import Foundation
#if os(macOS)
import AppKit

@objc(ShareViewController)
final class ShareViewController: NSViewController {
  private let session = ShareSession()
  private let status = NSTextField(wrappingLabelWithString: "正在准备…")
  private let picker = NSPopUpButton()
  private let sendButton = NSButton(title: "发送", target: nil, action: nil)
  private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
  private var started = false
  private var selectedKey: String?

  override func loadView() {
    view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 270))
    preferredContentSize = view.frame.size
    let title = NSTextField(labelWithString: "发送到哪台设备")
    title.font = .systemFont(ofSize: 18, weight: .semibold)
    status.font = .systemFont(ofSize: 13)
    status.textColor = .secondaryLabelColor
    status.maximumNumberOfLines = 5
    picker.target = self
    picker.action = #selector(selectionChanged)
    sendButton.target = self
    sendButton.action = #selector(send)
    sendButton.bezelStyle = .rounded
    sendButton.keyEquivalent = "\r"
    cancelButton.target = self
    cancelButton.action = #selector(cancel)
    cancelButton.bezelStyle = .rounded
    let buttons = NSStackView(views: [cancelButton, sendButton])
    buttons.orientation = .horizontal
    buttons.spacing = 12
    let stack = NSStackView(views: [title, status, picker, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 18
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 24),
      picker.widthAnchor.constraint(equalTo: stack.widthAnchor),
      status.widthAnchor.constraint(equalTo: stack.widthAnchor)
    ])
    render()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    guard !started else { return }
    started = true
    session.onChange = { [weak self] in self?.render() }
    session.start(items: extensionContext?.inputItems as? [NSExtensionItem] ?? [])
  }

  private func render() {
    let selected = session.peers.firstIndex { $0.key == selectedKey }.map { $0 + 1 } ?? 0
    let titles = session.peers.map { $0.name }
    if picker.itemTitles != ["请选择设备"] + titles {
      picker.removeAllItems()
      picker.addItems(withTitles: ["请选择设备"] + titles)
      picker.selectItem(at: min(max(0, selected), titles.count))
    }
    status.stringValue = session.status + (session.peers.isEmpty && !session.sending ? "\n正在查找同一 Wi-Fi 下的设备。请在接收端打开 SendHere，并允许本地网络访问。" : "")
    picker.isEnabled = !session.sending && !session.finished
    sendButton.title = session.finished ? "完成" : "发送"
    sendButton.isEnabled = session.finished || (session.prepared && !session.sending && picker.indexOfSelectedItem > 0)
    cancelButton.isEnabled = !session.sending
  }

  @objc private func selectionChanged() {
    let index = picker.indexOfSelectedItem - 1
    selectedKey = session.peers.indices.contains(index) ? session.peers[index].key : nil
    render()
  }
  @objc private func send() {
    if session.finished {
      session.close()
      extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
      return
    }
    let index = picker.indexOfSelectedItem - 1
    guard session.peers.indices.contains(index) else { return }
    session.send(to: session.peers[index], senderName: Host.current().localizedName ?? "Mac")
  }
  @objc private func cancel() {
    session.close()
    extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
  }
  deinit { session.close() }
}
#else
import UIKit

@objc(ShareViewController)
final class ShareViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
  private let session = ShareSession()
  private let status = UILabel()
  private let table = UITableView(frame: .zero, style: .plain)
  private let sendButton = UIButton(type: .system)
  private let cancelButton = UIButton(type: .system)
  private var selectedKey: String?
  private var started = false

  override func loadView() {
    view = UIView()
    view.backgroundColor = .systemBackground
    preferredContentSize = CGSize(width: 400, height: 440)
    let title = UILabel()
    title.text = "发送到哪台设备"
    title.font = .preferredFont(forTextStyle: .headline)
    status.numberOfLines = 5
    status.font = .preferredFont(forTextStyle: .subheadline)
    status.textColor = .secondaryLabel
    table.dataSource = self
    table.delegate = self
    table.register(UITableViewCell.self, forCellReuseIdentifier: "peer")
    sendButton.setTitle("发送", for: .normal)
    sendButton.addTarget(self, action: #selector(send), for: .touchUpInside)
    cancelButton.setTitle("取消", for: .normal)
    cancelButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)
    let buttons = UIStackView(arrangedSubviews: [cancelButton, sendButton])
    buttons.distribution = .fillEqually
    let stack = UIStackView(arrangedSubviews: [title, status, table, buttons])
    stack.axis = .vertical
    stack.spacing = 16
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
      stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      table.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
      buttons.heightAnchor.constraint(equalToConstant: 44)
    ])
    render()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !started else { return }
    started = true
    session.onChange = { [weak self] in self?.render() }
    session.start(items: extensionContext?.inputItems as? [NSExtensionItem] ?? [])
  }

  private func render() {
    status.text = session.status + (session.peers.isEmpty && !session.sending ? "\n正在查找同一 Wi-Fi 下的设备。请在接收端打开 SendHere，并允许本地网络访问。" : "")
    table.reloadData()
    table.isUserInteractionEnabled = !session.sending && !session.finished
    sendButton.setTitle(session.finished ? "完成" : "发送", for: .normal)
    sendButton.isEnabled = session.finished || (session.prepared && !session.sending && session.peers.contains { $0.key == selectedKey })
    cancelButton.isEnabled = !session.sending
    isModalInPresentation = session.sending
  }
  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { session.peers.count }
  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "peer", for: indexPath)
    let peer = session.peers[indexPath.row]
    cell.textLabel?.text = peer.name
    cell.accessoryType = peer.key == selectedKey ? .checkmark : .none
    return cell
  }
  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    selectedKey = session.peers[indexPath.row].key
    render()
  }
  @objc private func send() {
    if session.finished {
      session.close()
      extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
      return
    }
    guard let peer = session.peers.first(where: { $0.key == selectedKey }) else { return }
    session.send(to: peer, senderName: UIDevice.current.name)
  }
  @objc private func cancel() {
    session.close()
    extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
  }
  deinit { session.close() }
}
#endif
