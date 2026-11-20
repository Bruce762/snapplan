import Flutter
import Foundation
import ImageIO

enum PaddleOCRChannel {
  static func connect(_ messenger: FlutterBinaryMessenger) {
    let worker = PaddleOCRWorker()
    let channel = FlutterMethodChannel(name: "snapplan/paddle_ocr", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let path = call.arguments as? String, !path.isEmpty else {
        result(FlutterError(code: "invalid_arguments", message: "Expected an image path", details: nil))
        return
      }
      Task { @MainActor in
        do {
          let report = try await worker.recognize(path: path)
          result([
            "loadMs": report.loadMs,
            "ocrMs": report.ocrMs,
            "cropMs": report.cropMs,
            "overheadMs": report.overheadMs,
            "detection": report.detection,
            "recognition": report.recognition,
            "detectorSize": report.detectorSize,
            "lines": report.lines.map { line -> [String: Any] in
              ["text": line.text, "bounds": line.bounds]
            },
          ])
        } catch {
          result(FlutterError(code: "paddle_ocr_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }
}

private typealias PaddleOCRLine = (text: String, bounds: [Int])
private typealias PaddleOCRReport = (
  loadMs: Int, ocrMs: Int, cropMs: Int, overheadMs: Int,
  detection: [String: Int], recognition: [String: Int],
  detectorSize: String, lines: [PaddleOCRLine]
)

private actor PaddleOCRWorker {
  private var engine: OCREngine?
  private var previousRun: Task<PaddleOCRReport, Error>?

  func recognize(path: String) async throws -> PaddleOCRReport {
    // A later import can arrive while the shared OCR sessions are running.
    let previous = previousRun
    let run = Task {
      if let previous { _ = try? await previous.value }
      return try await measure(path: path)
    }
    previousRun = run
    return try await run.value
  }

  private func measure(path: String) async throws -> PaddleOCRReport {
    let imageURL = URL(fileURLWithPath: path)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 4000,
    ]
    guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else {
      throw CocoaError(.fileReadCorruptFile)
    }

    var loadMs = 0
    if engine == nil {
      let started = ProcessInfo.processInfo.systemUptime
      let sessions = try ORTSessionManager(
        detectionPath: assetPath("det/inference.onnx"),
        recognitionPath: assetPath("rec/inference.onnx")
      )
      engine = try OCREngine(
        sessionManager: sessions,
        detectionConfigPath: assetPath("det/inference.yml"),
        recognitionConfigPath: assetPath("rec/inference.yml")
      )
      loadMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
    }
    guard let engine else { throw CocoaError(.fileReadUnknown) }
    let run = try await engine.run(image)
    let lines = run.results.compactMap { line -> PaddleOCRLine? in
      guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      let x = line.polygon.compactMap(\.first).map(Int.init)
      let y = line.polygon.compactMap(\.last).map(Int.init)
      guard let left = x.min(), let top = y.min(), let right = x.max(), let bottom = y.max() else {
        return nil
      }
      return (text: line.text, bounds: [left, top, right, bottom])
    }
    return (
      loadMs: loadMs,
      ocrMs: Int(run.totalTime * 1000),
      cropMs: Int(run.cropTime * 1000),
      overheadMs: Int(run.pipelineOverheadTime * 1000),
      detection: [
        "totalMs": Int(run.detectionTime * 1000),
        "preprocessMs": Int(run.detectionPreprocessTime * 1000),
        "inferenceMs": Int(run.detectionInferenceTime * 1000),
        "postprocessMs": Int(run.detectionPostprocessTime * 1000),
      ],
      recognition: [
        "totalMs": Int(run.recognitionTime * 1000),
        "preprocessMs": Int(run.recognitionPreprocessTime * 1000),
        "inferenceMs": Int(run.recognitionInferenceTime * 1000),
        "postprocessMs": Int(run.recognitionPostprocessTime * 1000),
      ],
      detectorSize: run.detectionInputTensorShape.suffix(2).reversed().map { String($0) }.joined(separator: "×"),
      lines: lines
    )
  }

  private func assetPath(_ name: String) throws -> String {
    let key = FlutterDartProject.lookupKey(forAsset: "assets/paddle_ocr/small/\(name)")
    guard let path = Bundle.main.path(forResource: key, ofType: nil) else {
      throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: key])
    }
    return path
  }
}
