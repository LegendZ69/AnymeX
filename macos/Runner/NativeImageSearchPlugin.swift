import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers
import Vision

/// Native macOS helper plugin for Image Search:
/// - On-device multi-script OCR via Apple Vision (`VNRecognizeTextRequest`)
///   for Japanese, Korean, Chinese, and English manga covers & title pages.
/// - System clipboard image read/write (`NSPasteboard`) so users can paste
///   screenshots with Cmd+V or copy a cover to paste into external browsers.
/// - Window-level drag-and-drop image upload (local image files from Finder,
///   raw image data, browser image URLs, and promised files from Photos/Safari).
final class NativeImageSearchPlugin: NSObject, FlutterPlugin {
  private static let directImageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "webp", "gif", "jfif",
  ]

  private static let convertibleImageExtensions: Set<String> = [
    "bmp", "tif", "tiff", "heic", "heif", "avif", "jxl", "icns",
  ]

  private static let allImageExtensions: Set<String> =
    directImageExtensions.union(convertibleImageExtensions)

  private static let jpegPasteboardType = NSPasteboard.PasteboardType("public.jpeg")
  private static let webpPasteboardType = NSPasteboard.PasteboardType("org.webmproject.webp")
  private static let heicPasteboardType = NSPasteboard.PasteboardType("public.heic")
  private static let avifPasteboardType = NSPasteboard.PasteboardType("public.avif")
  private static let genericImagePasteboardType = NSPasteboard.PasteboardType("public.image")

  static var supportedDraggedTypes: [NSPasteboard.PasteboardType] {
    var types: [NSPasteboard.PasteboardType] = [
      .fileURL,
      .png,
      .tiff,
      jpegPasteboardType,
      webpPasteboardType,
      heicPasteboardType,
      avifPasteboardType,
      genericImagePasteboardType,
      .URL,
      .string,
    ]
    for promiseType in NSFilePromiseReceiver.readableDraggedTypes {
      types.append(NSPasteboard.PasteboardType(promiseType))
    }
    return types
  }

  private let channel: FlutterMethodChannel
  private weak var hostWindow: NSWindow?
  private var dropEnabled: Bool = false
  private var isDragHovering: Bool = false
  private lazy var filePromiseQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "anymex.image_search.file_promise"
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
    return queue
  }()

  init(channel: FlutterMethodChannel, window: NSWindow?) {
    self.channel = channel
    self.hostWindow = window
    super.init()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    _ = register(with: registrar, window: nil)
  }

  @discardableResult
  static func register(
    with registrar: FlutterPluginRegistrar,
    window: NSWindow?
  ) -> NativeImageSearchPlugin {
    let channel = FlutterMethodChannel(
      name: "anymex/image_search",
      binaryMessenger: registrar.messenger
    )
    let instance = NativeImageSearchPlugin(channel: channel, window: window)
    registrar.addMethodCallDelegate(instance, channel: channel)
    return instance
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "recognizeText":
      guard let args = call.arguments as? [String: Any],
            let typedData = args["bytes"] as? FlutterStandardTypedData else {
        result(FlutterError(code: "INVALID_ARGS", message: "Missing image bytes", details: nil))
        return
      }
      recognizeText(data: typedData.data, result: result)

    case "readClipboardImage":
      DispatchQueue.main.async {
        if let pngData = self.readPasteboardPngData() {
          result(FlutterStandardTypedData(bytes: pngData))
        } else {
          result(nil)
        }
      }

    case "writeClipboardImage":
      guard let args = call.arguments as? [String: Any],
            let typedData = args["bytes"] as? FlutterStandardTypedData else {
        result(false)
        return
      }
      DispatchQueue.main.async {
        result(self.writePasteboardImage(data: typedData.data))
      }

    case "setDropEnabled":
      let args = call.arguments as? [String: Any] ?? [:]
      let enabled = args["enabled"] as? Bool ?? false
      DispatchQueue.main.async {
        self.setDropEnabled(enabled)
        result(true)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Drag & Drop Support

  private func setDropEnabled(_ enabled: Bool) {
    dropEnabled = enabled
    guard let window = hostWindow ?? NSApp.mainWindow else { return }
    if enabled {
      window.registerForDraggedTypes(Self.supportedDraggedTypes)
    } else {
      window.unregisterDraggedTypes()
      setDragHovering(false)
    }
  }

  private func setDragHovering(_ hovering: Bool) {
    guard isDragHovering != hovering else { return }
    isDragHovering = hovering
    channel.invokeMethod("onDragStateChanged", arguments: ["dragging": hovering])
  }

  func draggingEntered(_ sender: NSDraggingInfo, in window: NSWindow) -> NSDragOperation {
    guard dropEnabled else { return [] }
    guard canAcceptDrag(from: sender.draggingPasteboard) else {
      setDragHovering(false)
      return []
    }
    setDragHovering(true)
    return .copy
  }

  func draggingUpdated(_ sender: NSDraggingInfo, in window: NSWindow) -> NSDragOperation {
    guard dropEnabled else {
      setDragHovering(false)
      return []
    }
    guard canAcceptDrag(from: sender.draggingPasteboard) else {
      setDragHovering(false)
      return []
    }
    setDragHovering(true)
    return .copy
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    setDragHovering(false)
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    setDragHovering(false)
  }

  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    return dropEnabled && canAcceptDrag(from: sender.draggingPasteboard)
  }

  func concludeDragOperation(_ sender: NSDraggingInfo?) {
    setDragHovering(false)
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    setDragHovering(false)
    guard dropEnabled else { return false }

    let pb = sender.draggingPasteboard
    let remoteUrl = extractRemoteImageUrl(from: pb)

    // 1. Local image file dragged from Finder / Desktop / Preview / Downloads.
    if let fileUrl = firstLocalImageFileUrl(from: pb) {
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        guard let self = self else { return }
        if let payload = self.loadNormalizedImageFile(at: fileUrl) {
          DispatchQueue.main.async {
            self.emitDroppedImage(
              bytes: payload.data,
              filename: payload.filename,
              url: nil,
              path: fileUrl.path
            )
          }
        }
      }
      return true
    }

    // 2. Raw image bytes on pasteboard (dragged from browsers, screenshots, Preview).
    if let rawPayload = extractPasteboardImageBytes(from: pb) {
      emitDroppedImage(
        bytes: rawPayload.data,
        filename: rawPayload.filename,
        url: remoteUrl,
        path: nil
      )
      return true
    }

    // 3. Promised files (Apple Photos, Safari, Mail, Chrome image drags).
    if let receivers = pb.readObjects(
      forClasses: [NSFilePromiseReceiver.self],
      options: nil
    ) as? [NSFilePromiseReceiver],
       let receiver = receivers.first(where: { isImagePromise($0) }) {
      let destDir = FileManager.default.temporaryDirectory.appendingPathComponent(
        "anymex_drop_\(UUID().uuidString)",
        isDirectory: true
      )
      do {
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
      } catch {
        if let remoteUrl = remoteUrl {
          emitDroppedImage(bytes: nil, filename: nil, url: remoteUrl, path: nil)
          return true
        }
        return false
      }

      var handled = false
      receiver.receivePromisedFiles(
        atDestination: destDir,
        options: [:],
        operationQueue: filePromiseQueue
      ) { [weak self] fileURL, error in
        defer {
          try? FileManager.default.removeItem(at: fileURL)
          try? FileManager.default.removeItem(at: destDir)
        }
        guard let self = self, !handled else { return }
        if error == nil, let payload = self.loadNormalizedImageFile(at: fileURL) {
          handled = true
          DispatchQueue.main.async {
            self.emitDroppedImage(
              bytes: payload.data,
              filename: payload.filename,
              url: remoteUrl,
              path: nil
            )
          }
        } else if let remoteUrl = remoteUrl {
          handled = true
          DispatchQueue.main.async {
            self.emitDroppedImage(bytes: nil, filename: nil, url: remoteUrl, path: nil)
          }
        }
      }
      return true
    }

    // 4. Remote HTTP(S) image URL dragged from a browser.
    if let remoteUrl = remoteUrl {
      emitDroppedImage(bytes: nil, filename: nil, url: remoteUrl, path: nil)
      return true
    }

    return false
  }

  private func emitDroppedImage(
    bytes: Data?,
    filename: String?,
    url: String?,
    path: String?
  ) {
    var args: [String: Any] = [:]
    if let bytes = bytes, !bytes.isEmpty {
      args["bytes"] = FlutterStandardTypedData(bytes: bytes)
    }
    if let filename = filename, !filename.isEmpty {
      args["filename"] = filename
    }
    if let url = url, !url.isEmpty {
      args["url"] = url
    }
    if let path = path, !path.isEmpty {
      args["path"] = path
    }
    guard !args.isEmpty else { return }
    channel.invokeMethod("onImageDropped", arguments: args)
  }

  private func canAcceptDrag(from pb: NSPasteboard) -> Bool {
    if firstLocalImageFileUrl(from: pb) != nil {
      return true
    }
    if hasRawImageData(on: pb) {
      return true
    }
    if let receivers = pb.readObjects(
      forClasses: [NSFilePromiseReceiver.self],
      options: nil
    ) as? [NSFilePromiseReceiver],
       receivers.contains(where: { isImagePromise($0) }) {
      return true
    }
    if extractRemoteImageUrl(from: pb) != nil {
      return true
    }
    return false
  }

  private func isImageFileUrl(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    if let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
       values.isDirectory == true {
      return false
    }
    let ext = url.pathExtension.lowercased()
    if Self.allImageExtensions.contains(ext) {
      return true
    }
    if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
      if utType.conforms(to: .svg) || utType.conforms(to: .pdf) {
        return false
      }
      return utType.conforms(to: .image)
    }
    return false
  }

  private func firstLocalImageFileUrl(from pb: NSPasteboard) -> URL? {
    if let urls = pb.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] {
      for url in urls where isImageFileUrl(url) {
        return url
      }
    }
    if let raw = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !raw.isEmpty {
      if raw.hasPrefix("file://"), let url = URL(string: raw), isImageFileUrl(url) {
        return url
      }
      if raw.hasPrefix("/") {
        let url = URL(fileURLWithPath: raw)
        if FileManager.default.fileExists(atPath: url.path), isImageFileUrl(url) {
          return url
        }
      }
    }
    return nil
  }

  private func hasRawImageData(on pb: NSPasteboard) -> Bool {
    let rawTypes: [NSPasteboard.PasteboardType] = [
      .png,
      Self.jpegPasteboardType,
      Self.webpPasteboardType,
      .tiff,
      Self.heicPasteboardType,
      Self.avifPasteboardType,
      Self.genericImagePasteboardType,
    ]
    if pb.availableType(from: rawTypes) != nil {
      return true
    }
    return false
  }

  private func isImagePromise(_ receiver: NSFilePromiseReceiver) -> Bool {
    for rawType in receiver.fileTypes {
      if let utType = UTType(rawType), utType.conforms(to: .image) {
        return true
      }
      let lower = rawType.lowercased()
      if lower.contains("image") || lower.contains("png") || lower.contains("jpeg") ||
         lower.contains("jpg") || lower.contains("webp") || lower.contains("heic") {
        return true
      }
    }
    return false
  }

  private func extractRemoteImageUrl(from pb: NSPasteboard) -> String? {
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
      for url in urls {
        let scheme = url.scheme?.lowercased() ?? ""
        if (scheme == "http" || scheme == "https"),
           !(url.host ?? "").isEmpty {
          return url.absoluteString
        }
      }
    }
    if let raw = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
       let url = URL(string: raw),
       let scheme = url.scheme?.lowercased(),
       (scheme == "http" || scheme == "https"),
       !(url.host ?? "").isEmpty {
      return url.absoluteString
    }
    return nil
  }

  private func loadNormalizedImageFile(at url: URL) -> (data: Data, filename: String)? {
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed {
        url.stopAccessingSecurityScopedResource()
      }
    }

    let ext = url.pathExtension.lowercased()
    let originalName = url.lastPathComponent.isEmpty ? "dropped_image.png" : url.lastPathComponent

    if Self.directImageExtensions.contains(ext),
       let data = try? Data(contentsOf: url),
       !data.isEmpty {
      return (data: data, filename: originalName)
    }

    if let image = NSImage(contentsOf: url),
       let pngData = encodeImageAsPng(image) {
      let baseName = url.deletingPathExtension().lastPathComponent
      let safeName = (baseName.isEmpty ? "dropped_image" : baseName) + ".png"
      return (data: pngData, filename: safeName)
    }

    if let data = try? Data(contentsOf: url), !data.isEmpty {
      return (data: data, filename: originalName)
    }
    return nil
  }

  private func extractPasteboardImageBytes(from pb: NSPasteboard) -> (data: Data, filename: String)? {
    if let png = pb.data(forType: .png), !png.isEmpty {
      return (data: png, filename: "dropped_image.png")
    }
    if let jpeg = pb.data(forType: Self.jpegPasteboardType), !jpeg.isEmpty {
      return (data: jpeg, filename: "dropped_image.jpg")
    }
    if let webp = pb.data(forType: Self.webpPasteboardType), !webp.isEmpty {
      return (data: webp, filename: "dropped_image.webp")
    }
    if let tiff = pb.data(forType: .tiff),
       let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]),
       !png.isEmpty {
      return (data: png, filename: "dropped_image.png")
    }
    for type in [Self.heicPasteboardType, Self.avifPasteboardType, Self.genericImagePasteboardType] {
      if let raw = pb.data(forType: type),
         let image = NSImage(data: raw),
         let png = encodeImageAsPng(image) {
        return (data: png, filename: "dropped_image.png")
      }
    }
    return nil
  }

  private func encodeImageAsPng(_ image: NSImage) -> Data? {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]),
          !png.isEmpty else {
      return nil
    }
    return png
  }

  // MARK: - Vision OCR & Pasteboard

  private func recognizeText(data: Data, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      request.recognitionLanguages = ["ja-JP", "en-US", "ko-KR", "zh-Hans", "zh-Hant"]
      if #available(macOS 13.0, *) {
        request.automaticallyDetectsLanguage = true
      }

      let handler = VNImageRequestHandler(data: data, options: [:])
      do {
        try handler.perform([request])
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "OCR_FAILED", message: error.localizedDescription, details: nil))
        }
        return
      }

      let observations = request.results ?? []
      var blocks: [[String: Any]] = []
      blocks.reserveCapacity(observations.count)

      for obs in observations {
        guard let top = obs.topCandidates(1).first else { continue }
        let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { continue }
        let box = obs.boundingBox
        let area = Double(box.width * box.height)
        let height = Double(box.height)
        let prominence = height * 0.65 + sqrt(max(0.0, area)) * 0.35
        blocks.append([
          "text": trimmed,
          "confidence": Double(top.confidence),
          "area": area,
          "height": height,
          "prominence": prominence,
        ])
      }

      blocks.sort { a, b in
        let pa = a["prominence"] as? Double ?? 0.0
        let pb = b["prominence"] as? Double ?? 0.0
        return pa > pb
      }

      DispatchQueue.main.async {
        result(blocks)
      }
    }
  }

  private func readPasteboardPngData() -> Data? {
    let pb = NSPasteboard.general

    if let png = pb.data(forType: .png), !png.isEmpty {
      return png
    }

    if let tiff = pb.data(forType: .tiff),
       let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
      return png
    }

    if let jpeg = pb.data(forType: Self.jpegPasteboardType), !jpeg.isEmpty {
      return jpeg
    }

    // Handle copied image files from Finder or browsers.
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [
      .urlReadingFileURLsOnly: true
    ]) as? [URL] {
      for url in urls {
        if let image = NSImage(contentsOf: url),
           let png = encodeImageAsPng(image) {
          return png
        }
      }
    }

    return nil
  }

  private func writePasteboardImage(data: Data) -> Bool {
    guard let image = NSImage(data: data) else { return false }
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setData(data, forType: .png)
    if let tiff = image.tiffRepresentation {
      pb.setData(tiff, forType: .tiff)
    }
    return true
  }
}
