# SnapPlan

把繁中課程公告或筆記整理成行程和備忘，儲存在手機的 SQLite。設定個人 OpenAI API 金鑰後，App 會將手機辨識出的文字交給 GPT 整理。在確認頁補日期或改存備忘，按「確認加入」才會寫入。未設定金鑰時仍可使用本機中文 OCR、手動整理與搜尋。

## 用 Xcode 安裝到自己的 iPhone

1. 用傳輸線將 iPhone 連接 Mac，解鎖並點「信任」。若手機要求開發者模式，在「設定 → 隱私權與安全性 → 開發者模式」啟用，依系統指示重新開機。[Flutter 實機設定](https://docs.flutter.dev/platform-integration/ios/setup#set-up-an-ios-device)
2. 用 Xcode 開啟 [Runner.xcworkspace](ios/Runner.xcworkspace)。選左側的 **Runner** 專案，再選 **TARGETS → Runner → Signing & Capabilities**，確認 Team 是自己的開發團隊或 Personal Team。若 Xcode 回報 Bundle Identifier 已被使用，改成自己的唯一識別碼。[Apple 實機執行說明](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)
3. 在 Xcode 上方選 **Runner** 與自己的 iPhone，按 **⌘R**。要測從桌面重開、背景分享或離線使用，可在 **Product → Scheme → Edit Scheme → Run → Info** 將 Build Configuration 設為 **Release**，安裝後直接從手機桌面開啟。此專案的最低 iOS 版本是 **15.5**。
4. 若是剛複製專案，先在 `snapplan/` 執行以下指令，產生 Flutter 與 CocoaPods 的 Xcode 設定，再開 workspace。Small 模型檔隨專案一起打包。首次安裝需要網路，CocoaPods 會依 [Podspecs](ios/Podspecs) 從 GitHub 鏡像下載 ONNX Runtime 1.24.3，並驗證 SHA-256。

   ```sh
   flutter pub get
   flutter build ios --debug --config-only --no-codesign
   ```

## 一支手機的驗收順序

| 操作 | 預期結果 |
| --- | --- |
| **離線行程**　開飛航模式，在今天新增兩筆同名行程，將其中一筆改到明天並重開 App。 | 今天及明天各一筆。標示完成或刪除其中一筆只影響該筆。 |
| **多選刪除**　在行程或備忘清單長按一筆，再點另一筆。點右上垃圾桶，確認要刪除的筆數。 | 上方會顯示已選筆數。確認後一次移除勾選的項目。 |
| **離線 OCR**　準備一張本機可讀的繁中公告截圖，在「拍照」分頁從相簿選取。先不設金鑰。 | 看見原圖與辨識文字，可修正錯字、手動新增草稿並確認。選擇備忘可編修完整內文。 |
| **同圖多事項**　設定個人金鑰後，從相簿匯入下方三行文字的截圖，直接確認整批。 | 只有「下週」那筆提示補日期。12/18 的行程顯示「時間未定」。另外兩筆在備忘，助教那筆保留原文與 14:00。 |
| **作業截止時間**　重新匯入原本歸類成備忘的 Assignment #3 截圖。 | 確認卡預填 2026/11/26 23:59 的行程。確認後在首頁查 11/26，開放日期 2026/11/11 13:00 保留在原文。 |
| **確認頁補日期**　再從拍照匯入同樣的內容，只勾選助教那一筆，當場選一天，點「確認加入（1）」。 | 該日新增一筆 14:00 的行程。若取消整批，首頁與備忘的筆數都維持原值。 |
| **只有時刻**　分開截圖匯入「下午兩點找助教討論」，確認後到備忘開啟。 | 卡片顯示「將存為備忘」，不顯示「補日期」。備忘保留原文與 14:00。 |
| **系統分享**　從 iPhone「照片 → 分享」點 SnapPlan。App 完全關閉和已在背景各試一次。Android 也從相簿分享同一張圖。 | 記下 iOS 版本、是否立刻開啟主 App、收到的圖是否正確、OCR 是否只跑一次。若 iPhone 留在「照片」，再開主 App 確認是否能復原剛才的圖片，另行記錄直接跳轉結果。 |
| **離線搜尋**　另存有日期的行程「向助教借轉接頭」。切飛航模式，從行程與備忘右上角各搜尋一次「轉接頭」。 | 搜尋可找到行程和含有該詞的備忘。選「備忘」只顯示備忘，返回時保留先前分頁與日期。 |
| **通知**　在設定選擇準時提醒並允許通知。為行程指定今天及幾分鐘後的時刻，將 App 切到背景、鎖定手機。另建一筆改期、一筆改存備忘。 | 第一筆在設定時間收到通知，改期的只在新時間收到，改存備忘的通知已取消。 |
| **金鑰與字級**　將字級調大，重開確認卡檢查操作；刪除金鑰並重開 App。 | 大字級可捲動到確認按鈕。舊事項仍可查閱，下次匯入可手動整理或重新設定金鑰。 |

三行範例可以直接貼到手機備忘錄再截圖：

```text
2026/12/18 交作業系統報告。
下週找助教討論，下午兩點。
教室的投影機轉接頭放在器材櫃裡。
```

## 本機自動測試

在 `snapplan/` 執行以下指令。SQLite 測試使用暫存資料庫，GPT 測試使用固定回應，不需要手機或個人金鑰。

```sh
flutter analyze
flutter test
```

本輪驗收使用自己的手機。APK／TestFlight 分發與雙人試用留待後續。[原計畫](PLAN.md)｜[實作工作清單](IMPLEMENTATION.md)

## 查看 OCR 與 GPT 日誌

在 `snapplan/` 執行 `flutter run` 並選自己的 iPhone，或在 Xcode 的 Run 設定選 **Debug**，按 **⌘R** 後開啟除錯主控台。目前預設每次匯入只執行 PP-OCRv6 Small，GPT 使用該模型辨識出的文字與位置整理草稿。

`[SnapPlan][OCR]` 日誌會列出模型載入、原生 OCR、文字裁切和偵測輸入尺寸。找文字位置與文字辨識各自列出前處理、ONNX 推論和後處理時間。用同一張圖重複測量，可比較首次載入與已載入模型的耗時。

- `flutter run --profile` 在實機上用 Profile 模式測預設的 Small。匯入同一張圖三次，可用後兩次的原生 OCR 時間比較。
- 文字偵測採用 PaddleOCR 預設的 4000 像素長邊上限。

Debug 和 Profile 版本會以模型名稱和批次編號印出 OCR 的辨識全文。Debug 版也會印出 `[SnapPlan][GPT]` 的請求 JSON、HTTP 狀態、模型草稿與 App 核對結果。HTTP 200 後若解析失敗，會另印失敗原因。日誌包含截圖辨識出的文字，分享前請先確認內容。請求的授權標頭與 HTTP 錯誤本文不列入日誌。

驗收 iPhone 的分享擴充功能時，在 `snapplan/` 使用 `flutter run --release --dart-define=SNAPPLAN_LOG_IMPORTS=true` 安裝並開啟實機測試版。若關閉 App 做冷啟動測試後終端停止收訊息，可重新執行 `flutter logs`。OCR 和 GPT 日誌可用同一個批次編號對照，GPT 日誌也會標出系統收圖、拍照或相簿選圖。一般 Release 版預設關閉辨識全文和請求 JSON。
