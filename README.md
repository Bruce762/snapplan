# SnapPlan

SnapPlan 是一款 Android 和 iOS App，把課程公告、群組對話和課堂筆記的照片或截圖整理成行程與備忘。有明確日期的作業、考試或約定可以排行程，參考資料可以存成備忘，之後再用關鍵字找回。

## 匯入一張圖片

1. 在「拍照」分頁拍攝或從相簿選圖，也可以從手機的分享選單把一張圖片傳給 SnapPlan。iPhone 若停留在原本的 App，打開 SnapPlan 即可繼續匯入。
2. App 會在手機上辨識文字。已設定個人 OpenAI API 金鑰且有網路時，匯入後會用 GPT 產生草稿。你也可以校正辨識文字，再按「用 GPT 整理文字」或「手動新增草稿」。
3. 在「核對事項」對照原圖，編輯內容、拆成兩筆或補上日期。勾選要保留的草稿，再按「確認加入」儲存。

可以把下列三行貼進手機備忘錄，截圖後匯入，試試看怎麼整理同一張公告裡的不同事項。

```text
12/18 交作業系統報告。
下週找助教討論，下午兩點。
投影機轉接頭放在器材櫃。
```

| 公告內容 | 核對時怎麼處理 |
| --- | --- |
| 12/18 交報告 | 確認日期後加入行程，時刻可留空。 |
| 下週找助教 | 補上確切日期可加入下午兩點的行程。日期留空會存成備忘。 |
| 轉接頭的位置 | 存成備忘，日後搜尋「轉接頭」即可找到。 |

## 查閱與提醒

- 「行程」按日期顯示事項。切到今天可一併查看未來三天尚未完成的行程。可手動新增、改期或標記完成，也可為行程設定本機通知。
- 「備忘」可手動新增與編輯。兩個分頁都能長按事項，選取多筆後一次刪除。
- 從「行程」或「備忘」右上角搜尋事項標題與備忘內文，並依類別篩選結果。
- 在「設定」調整顏色主題、字級和新行程的預設提醒。

## 離線使用與 OpenAI 金鑰

PP-OCRv6 Small 模型隨 App 打包，繁體中文辨識在手機上執行，原圖留在手機供核對。行程與備忘儲存在裝置的 SQLite 資料庫，離線也能辨識圖片、手動整理、編輯與搜尋。

可在「設定」的「個人 OpenAI API 金鑰」區塊儲存、替換或刪除金鑰，也能測試連線。金鑰存放在裝置的安全儲存空間。使用 GPT 整理時，App 會把辨識或校正後的文字、可用的文字行座標及日期判讀所需的時間資訊送往 OpenAI Responses API，使用你的 API 專案額度。

## 在實機執行

使用符合 `pubspec.lock` 需求的 Flutter SDK，例如 Flutter 3.50.0（內含 Dart 3.14.0）。初次安裝相依套件需要網路。從專案根目錄執行以下指令。

```sh
flutter doctor
flutter pub get
```

### Android

在 Android SDK Manager 安裝 SDK Platform 37。連接已啟用 USB 偵錯的 Android 手機，確認 Flutter 找得到裝置後啟動 App。

```sh
flutter devices
flutter run
```

### iPhone

在 Mac 安裝 Xcode 和 CocoaPods，連接執行 iOS 15.5 以上的 iPhone。依手機提示信任這台 Mac 並啟用開發者模式。從專案根目錄產生 iOS 建置設定並開啟 Xcode 工作區。

```sh
flutter build ios --debug --config-only --no-codesign
open ios/Runner.xcworkspace
```

1. 在 Xcode 的 **Signing & Capabilities**，為 `Runner` 與 `ShareExtension` 選擇同一個支援 App Groups 的開發團隊。
2. 確認兩個 target 使用同一個 App Group，名稱為 `group.<主 App Bundle Identifier>`。若更換主 App 的 Bundle Identifier，也要更新 `ShareExtension` 的 Bundle Identifier（保留 `.ShareExtension` 後綴）與兩個 target 的 App Group。
3. 選取 `Runner` scheme 和已連接的 iPhone，按 **⌘R** 建置並安裝。

## 開發與驗收

```sh
flutter analyze
flutter test
```

自動測試涵蓋匯入核對、日期判斷、SQLite 儲存、搜尋與提醒排程。測試使用暫存資料庫與模擬回應，可在開發機上執行。拍照、系統分享及鎖定畫面通知的驗收步驟見 [開發計畫](PLAN.md)。

執行 `flutter run` 可查看 `[SnapPlan][OCR]` 的模型載入與推論耗時，Debug 建置也會顯示 `[SnapPlan][GPT]` 的請求與解析結果。要比較實機上的辨識時間，可用 `flutter run --profile` 重複匯入同一張圖。

要在 iPhone 的 Release 建置查看分享匯入詳情，可加上 `SNAPPLAN_LOG_IMPORTS`。從手機主畫面重新開啟 App 後，用 `flutter logs` 繼續讀取日誌。Debug、Profile 和啟用詳細匯入日誌的 Release 可能記錄圖片中的辨識文字。

```sh
flutter run --release --dart-define=SNAPPLAN_LOG_IMPORTS=true
```

PaddleOCR 模型、整合程式碼來源與授權見 [第三方聲明](assets/paddle_ocr/NOTICE)。
