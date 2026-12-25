import Cocoa
import FlutterMacOS
import Vision

/// Native macOS helper plugin for Image Search:
/// - On-device multi-script OCR via Apple Vision (`VNRecognizeTextRequest`)
///   for Japanese, Korean, Chinese, and English manga covers & title pages.
/// - System clipboard image read/write (`NSPasteboard`) so users can paste
///   screenshots with Cmd+V or copy a cover to paste into external browsers.
final class NativeImageSearchPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anymex/image_search",
      binaryMessenger: registrar.messenger
    )
    let instance = NativeImageSearchPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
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

    default:
      result(FlutterMethodNotImplemented)
    }
  }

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

    let jpegType = NSPasteboard.PasteboardType("public.jpeg")
    if let jpeg = pb.data(forType: jpegType), !jpeg.isEmpty {
      return jpeg
    }

    // Handle copied image files from Finder or browsers.
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [
      .urlReadingFileURLsOnly: true
    ]) as? [URL] {
      for url in urls {
        if let image = NSImage(contentsOf: url),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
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
