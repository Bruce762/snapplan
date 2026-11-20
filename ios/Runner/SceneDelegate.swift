import Flutter
import ImageIO
import UIKit
import UniformTypeIdentifiers

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    for context in connectionOptions.urlContexts {
      ImageInbox.shared.receive(context.url)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: contexts)
    for context in contexts {
      ImageInbox.shared.receive(context.url)
    }
  }
}

// Dart may attach after the OS delivers a file during a cold launch.
final class ImageInbox {
  static let shared = ImageInbox()
  private let copies = DispatchQueue(label: "snapplan.import-image")
  private var pending = [[String: String]]()
  private var channel: FlutterMethodChannel?

  func connect(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "snapplan/shared_images", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "takePending" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self else { return result([]) }
      self.copies.async {
        let sharedImage = self.takeSharedImage()
        DispatchQueue.main.async {
          var files = self.pending
          self.pending.removeAll()
          if let sharedImage { files.append(sharedImage) }
          result(files)
        }
      }
    }
  }

  func receive(_ url: URL) {
    guard url.isFileURL else {
      if let bundleID = Bundle.main.bundleIdentifier,
         url.scheme?.caseInsensitiveCompare("ShareMedia-\(bundleID)") == .orderedSame,
         url.absoluteString.hasSuffix(":share") {
        channel?.invokeMethod("available", arguments: nil)
      }
      return
    }
    copies.async {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      let message: [String: String]
      do {
        let type = try url.resourceValues(forKeys: [.contentTypeKey]).contentType
        guard type?.conforms(to: .image) == true else { throw CocoaError(.fileReadUnknown) }
        let copy = FileManager.default.temporaryDirectory
          .appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
        try FileManager.default.copyItem(at: url, to: copy)
        message = ["path": copy.path]
      } catch {
        message = ["error": "無法讀取分享的圖片，請從相簿重新選取。"]
      }
      DispatchQueue.main.async {
        self.pending.append(message)
        self.channel?.invokeMethod("available", arguments: nil)
      }
    }
  }

  // The extension saves its handoff before attempting the URL. Reading it here
  // also works after a normal launch, when the plugin has not received that URL.
  private func takeSharedImage() -> [String: String]? {
    guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
    let appGroup = "group.\(bundleID)"
    let manager = FileManager.default
    guard let container = manager.containerURL(forSecurityApplicationGroupIdentifier: appGroup),
          let data = UserDefaults(suiteName: appGroup)?.data(forKey: "ShareKey"),
          let entries = try? JSONDecoder().decode([SharedAttachment].self, from: data),
          let entry = entries.first, entry.type == "image",
          entry.path.hasPrefix("file:///") else { return nil }

    // The plugin stores a decoded file URL string. Treat it as a path so any
    // percent signs or spaces in the original filename remain unchanged.
    let file = URL(fileURLWithPath: String(entry.path.dropFirst("file://".count)))
      .standardizedFileURL
    guard file.deletingLastPathComponent().resolvingSymlinksInPath().path ==
            container.resolvingSymlinksInPath().path,
          let resource = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
          resource.isRegularFile == true, resource.isSymbolicLink != true else { return nil }

    do {
      guard let image = CGImageSourceCreateWithURL(file as CFURL, nil),
            let identifier = CGImageSourceGetType(image),
            let ext = UTType(identifier as String)?.preferredFilenameExtension else {
        try manager.removeItem(at: file)
        return ["error": "無法讀取分享的圖片，請重新分享。"]
      }
      let destination = manager.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(ext)
      // Claim the actual file. Requests from both the URL and the app lifecycle
      // run serially and only the first can move it into the import flow.
      try manager.moveItem(at: file, to: destination)
      return ["path": destination.path]
    } catch {
      return ["error": "無法讀取分享的圖片，請重新分享。"]
    }
  }

  private struct SharedAttachment: Decodable {
    let path: String
    let type: String
  }
}
