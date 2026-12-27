import UIKit
import ImageIO

// 本地文稿保留每一次图片出现的位置。文件名和内容均不使用登录凭据。
private struct TiebaLocalDraft: Codable, Sendable {
  enum Part: Codable, Sendable { case text(String), image(Data) }
  var parts: [Part] = []
}

actor TiebaLocalDraftFiles {
  static let shared = TiebaLocalDraftFiles()

  private func folder(_ owner: String) throws -> URL {
    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
    return base.appendingPathComponent("LocalDrafts", isDirectory: true)
      .appendingPathComponent(Self.component(owner), isDirectory: true)
  }

  private static func component(_ value: String) -> String {
    Data(value.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
  }

  func removeAccount(_ owner: String) throws {
    guard !owner.isEmpty else { return }
    let url = try folder(owner)
    if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
  }

  fileprivate func load(_ owner: String, _ key: String) throws -> TiebaLocalDraft {
    let url = try folder(owner).appendingPathComponent(Self.component(key))
    guard FileManager.default.fileExists(atPath: url.path) else { return TiebaLocalDraft() }
    return try PropertyListDecoder().decode(TiebaLocalDraft.self, from: Data(contentsOf: url))
  }

  fileprivate func save(_ draft: TiebaLocalDraft, owner: String, key: String) throws {
    try Task.checkCancellation()
    var dir = try folder(owner)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try dir.setResourceValues(values)
    let url = dir.appendingPathComponent(Self.component(key))
    if draft.parts.isEmpty {
      if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
      return
    }
    let data = try PropertyListEncoder().encode(draft)
    try Task.checkCancellation()
    try data.write(to: url, options: [.atomic, .completeFileProtection])
  }
}

@MainActor
final class TiebaLocalDraftEditor: UIViewController, UITextViewDelegate {
  private let owner = TiebaSession.activeUid
  private var key = ""
  private let editor = UITextView()
  private let hint = UILabel()
  private var dirty = false
  private var operation: Task<Void, Never>?
  private var saved = false
  private var busy = true {
    didSet {
      editor.isEditable = !busy
      navigationItem.rightBarButtonItems?.forEach { $0.isEnabled = !busy }
    }
  }

  static func open(from host: UIViewController, forum: String = "", thread: String = "", post: TiebaThreadPost? = nil) {
    guard !TiebaSession.activeUid.isEmpty, !TiebaBackgroundSnapshot.shared.bduss.isEmpty else {
      TiebaNavigator.shared.navigate(.login)
      return
    }
    let page = TiebaLocalDraftEditor()
    if let post {
      guard !thread.isEmpty, !post.id.isEmpty, post.id != "0" else { return }
      page.key = "reply/\(thread)/\(post.id)"
      page.title = "回复 " + (post.displayName.isEmpty ? "该楼层" : post.displayName)
    } else {
      guard !forum.isEmpty else { return }
      page.key = "forum/\(forum)"
      page.title = forum.hasSuffix("吧") ? forum : forum + "吧"
    }
    let nav = UINavigationController(rootViewController: page)
    nav.isModalInPresentation = true
    host.present(nav, animated: true)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
    navigationItem.rightBarButtonItems = [
      UIBarButtonItem(title: "存草稿", primaryAction: UIAction { [weak self] _ in self?.save() }),
      UIBarButtonItem(title: "插图", primaryAction: UIAction { [weak self] _ in self?.insertPhoto() }),
    ]
    hint.text = "仅保存在本机，暂不支持上传或发布。"
    hint.font = .preferredFont(forTextStyle: .footnote)
    hint.adjustsFontForContentSizeCategory = true
    hint.numberOfLines = 0
    hint.textColor = .secondaryLabel
    editor.font = .preferredFont(forTextStyle: .body)
    editor.adjustsFontForContentSizeCategory = true
    editor.accessibilityLabel = "图文草稿"
    editor.keyboardDismissMode = .interactive
    editor.delegate = self
    for child in [hint, editor] { child.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(child) }
    let margins = view.layoutMarginsGuide
    NSLayoutConstraint.activate([
      hint.leadingAnchor.constraint(equalTo: margins.leadingAnchor), hint.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
      hint.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      editor.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 8),
      editor.leadingAnchor.constraint(equalTo: margins.leadingAnchor), editor.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
      editor.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
    ])
    NotificationCenter.default.addObserver(self, selector: #selector(ownerChanged), name: TiebaSession.didChangeNotification, object: nil)
    busy = true
    operation = Task { [weak self, owner, key] in
      do {
        let draft = try await TiebaLocalDraftFiles.shared.load(owner, key)
        guard let self, !Task.isCancelled, owner == TiebaSession.activeUid else { return }
        self.saved = !draft.parts.isEmpty
        for part in draft.parts {
          switch part {
          case .text(let string): self.editor.textStorage.append(NSAttributedString(string: string, attributes: self.style))
          case .image(let data):
            if let photo = try? self.attachment(data) {
              self.editor.textStorage.append(photo)
            } else {
              // 保留原字节与位置，单张坏图不能锁住整篇文稿。
              let failed = NSTextAttachment()
              failed.image = UIImage(systemName: "exclamationmark.triangle.fill")
              failed.accessibilityLabel = "图片无法读取，可替换或删除"
              let placeholder = NSMutableAttributedString(attachment: failed)
              placeholder.addAttribute(Self.failedKey, value: true, range: NSRange(location: 0, length: 1))
              placeholder.addAttribute(Self.photoKey, value: data, range: NSRange(location: 0, length: 1))
              self.editor.textStorage.append(placeholder)
            }
          }
        }
        self.editor.typingAttributes = self.style
        self.busy = false
        self.dirty = false
        self.refreshFailedPhoto()
      } catch {
        self?.hint.text = "无法读取原草稿，已停止编辑以保护原文件。请取消后重试。"
      }
    }
  }

  private var style: [NSAttributedString.Key: Any] { [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label] }

  private func attachment(_ data: Data) throws -> NSAttributedString {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
          ] as CFDictionary) else { throw TiebaPhotoPickerError.loadFailed }
    let item = NSTextAttachment()
    item.image = UIImage(cgImage: cg)
    let scale = min(180 / CGFloat(cg.width), 180 / CGFloat(cg.height))
    item.bounds = CGRect(x: 0, y: 0, width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
    item.accessibilityLabel = "草稿图片"
    let result = NSMutableAttributedString(attachment: item)
    result.addAttribute(Self.photoKey, value: data, range: NSRange(location: 0, length: 1))
    return result
  }

  private static let photoKey = NSAttributedString.Key("TiebaLocalDraftJPEG")

  private static let failedKey = NSAttributedString.Key("TiebaLocalDraftUnreadable")
  private var failedPhoto: NSTextAttachment?

  private func refreshFailedPhoto() {
    let storage = editor.textStorage
    failedPhoto = nil
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
      guard let photo = value as? NSTextAttachment,
        storage.attribute(Self.failedKey, at: range.location, effectiveRange: nil) != nil else { return }
      failedPhoto = photo
      stop.pointee = true
    }
    navigationItem.rightBarButtonItems?.last?.title = failedPhoto == nil ? "插图" : "处理坏图"
    hint.text = failedPhoto == nil ? "仅保存在本机，暂不支持上传或发布。" : "有图片无法读取。可逐张处理，保存时保留未处理的原图。"
  }

  func textViewDidChange(_ textView: UITextView) {
    dirty = true
    if failedPhoto != nil { refreshFailedPhoto() }
  }

  private func insertPhoto() {
    guard !busy, editor.markedTextRange == nil else { return }
    let storage = editor.textStorage
    if let failedPhoto {
      var position: Int?
      storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
        guard (value as? NSTextAttachment) === failedPhoto else { return }
        position = range.location
        stop.pointee = true
      }
      guard let position else { refreshFailedPhoto(); return }
      let range = NSRange(location: position, length: 1)
      editor.scrollRangeToVisible(range)
      let alert = UIAlertController(title: "图片无法读取", message: "仅处理当前图片，其他图文位置不变。", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "重新选择", style: .default) { [weak self] _ in
        self?.pickPhoto(replacing: range)
      })
      alert.addAction(UIAlertAction(title: "删除这张图片", style: .destructive) { [weak self] _ in
        guard let self, self.owner == TiebaSession.activeUid else { return }
        self.editor.textStorage.deleteCharacters(in: range)
        self.dirty = true
        self.refreshFailedPhoto()
      })
      alert.addAction(UIAlertAction(title: "取消", style: .cancel))
      present(alert, animated: true)
      return
    }
    pickPhoto(replacing: NSRange(location: editor.selectedRange.location, length: 0))
  }

  private func pickPhoto(replacing range: NSRange) {
    guard !busy, owner == TiebaSession.activeUid, range.location <= editor.textStorage.length,
      NSMaxRange(range) <= editor.textStorage.length else { return }
    busy = true
    TiebaPhotoPicker.presentSingleImage { [weak self] result in
      let url = (try? result.get()).flatMap { URL(string: $0) }.flatMap { $0.isFileURL ? $0 : nil }
      defer { if let url { try? FileManager.default.removeItem(at: url) } }
      guard let self, self.owner == TiebaSession.activeUid else { return }
      self.busy = false
      do {
        guard !(try result.get()).isEmpty else { return }
        guard let url else { throw TiebaPhotoPickerError.loadFailed }
        let photo = try self.attachment(Data(contentsOf: url))
        guard NSMaxRange(range) <= self.editor.textStorage.length else { return }
        self.editor.textStorage.replaceCharacters(in: range, with: photo)
        self.editor.selectedRange = NSRange(location: range.location + 1, length: 0)
        self.refreshFailedPhoto()
        self.editor.typingAttributes = self.style
        self.dirty = true
        self.editor.becomeFirstResponder()
      } catch { self.report("插图失败，其他内容已保留。可再次选择插图。") }
    }
  }

  private func report(_ text: String) {
    hint.text = text
    UIAccessibility.post(notification: .announcement, argument: text)
  }

  private func save() {
    guard !busy, owner == TiebaSession.activeUid else { return }
    guard editor.markedTextRange == nil else {
      report("请先确认正在输入的文字。")
      return
    }
    if saved && editor.textStorage.length == 0 {
      confirm("删除草稿", message: "删除后无法恢复。") { [weak self] in self?.write(TiebaLocalDraft()) }
      return
    }
    var draft = TiebaLocalDraft()
    let text = editor.textStorage
    var invalid = false
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
      if let image = value as? NSTextAttachment {
        guard let data = (text.attribute(Self.photoKey, at: range.location, effectiveRange: nil) as? Data)
          ?? image.contents ?? image.fileWrapper?.regularFileContents else { invalid = true; return }
        for _ in 0..<range.length { draft.parts.append(.image(data)) }
      } else { draft.parts.append(.text((text.string as NSString).substring(with: range))) }
    }
    guard !invalid else {
      report("有图片无法读取，请重新插入后再保存。")
      return
    }
    write(draft)
  }

  private func write(_ draft: TiebaLocalDraft) {
    busy = true
    navigationItem.leftBarButtonItem?.isEnabled = false
    operation = Task { [weak self, owner, key] in
      do {
        try await TiebaLocalDraftFiles.shared.save(draft, owner: owner, key: key)
        guard !Task.isCancelled, owner == TiebaSession.activeUid else { return }
        self?.dismiss(animated: true)
      } catch {
        self?.busy = false
        self?.navigationItem.leftBarButtonItem?.isEnabled = true
        self?.report("保存失败，内容仍在编辑器中。请重试。")
      }
    }
  }

  private func confirm(_ title: String, message: String, action: @escaping @MainActor () -> Void) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "继续编辑", style: .cancel))
    alert.addAction(UIAlertAction(title: title, style: .destructive) { _ in action() })
    present(alert, animated: true)
  }

  private func cancel() {
    guard navigationItem.leftBarButtonItem?.isEnabled == true else { return }
    if dirty {
      confirm("放弃本次修改", message: "已保存的草稿仍会保留。") { [weak self] in self?.dismiss(animated: true) }
    } else { operation?.cancel(); dismiss(animated: true) }
  }

  override func accessibilityPerformEscape() -> Bool { cancel(); return true }

  override var keyCommands: [UIKeyCommand]? {
    [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeDraft))]
  }

  @objc private func escapeDraft() {
    guard editor.markedTextRange == nil else { return }
    cancel()
  }

  @objc private func ownerChanged() {
    guard owner != TiebaSession.activeUid else { return }
    operation?.cancel()
    editor.text = ""
    navigationController?.presentingViewController?.dismiss(animated: false)
  }
}
