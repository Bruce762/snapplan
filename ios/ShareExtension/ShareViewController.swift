import UIKit
import UniformTypeIdentifiers
import receive_sharing_intent

final class ShareViewController: RSIShareViewController {
  override func shouldAutoRedirect() -> Bool { true }

  override func viewDidAppear(_ animated: Bool) {
    guard let bundleID = Bundle.main.bundleIdentifier,
          let separator = bundleID.lastIndex(of: "."),
          FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.\(bundleID[..<separator])"
          ) != nil else {
      reportError("無法使用共用容器。請檢查 SnapPlan 的 App Groups 簽署設定。")
      return
    }

    guard let items = extensionContext?.inputItems, items.count == 1,
          let item = items.first as? NSExtensionItem,
          let attachments = item.attachments, attachments.count == 1,
          attachments[0].hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
      reportError("請選擇一張圖片再分享給 SnapPlan。")
      return
    }
    super.viewDidAppear(animated)
  }

  private func reportError(_ message: String) {
    let alert = UIAlertController(title: "無法匯入圖片", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "關閉", style: .default) { [weak self] _ in
      self?.extensionContext?.completeRequest(returningItems: nil)
    })
    present(alert, animated: true)
  }
}
