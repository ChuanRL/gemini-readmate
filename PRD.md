# 產品需求文檔 (PRD) - 小樹懶伴讀 (Gemini ReadMate)

## 1. 產品概述
本專案為一款專為幼童及學習障礙者設計的 Android 原生體驗閱讀應用程式 (App 正式中文名稱：**小樹懶伴讀**，英文名：**Gemini ReadMate**)。透過無縫整合 Gemini API，App 能自動偵測穩定的書本畫面，並以最自然、優美的語音朗讀內容。整體 UI 極簡、防誤觸，將複雜的 AI 控制交由背景設定，提供最純粹且「柔軟、示弱」的閱讀輔助體驗。

### 1.1 系統支援與相容性
*   **最低支援版本 (Min SDK)**：**Android 9.0 (API Level 28)**。
    *   *評估原因*：考量目前已是 2026 年，將 Android 9.0 設定為底線能確保絕佳的 `CameraX` 硬體層相容性，提供流暢的「相機影像特徵比對」效能，避免老舊機型的記憶體耗盡問題，同時仍覆蓋絕大多數現役的 Android 裝置。

### 1.2 多國語系與在地化 (i18n)
*   **預設語言**：跟隨使用者手機作業系統的預設語言。
*   **手動覆蓋**：允許使用者在 App 設定中強制切換其他語言介面。

---

## 2. 核心功能與流程
### 2.1 初次啟動與 API Key 設定
*   **API Key 輸入驗證**：第一次啟動 App 時，會出現全螢幕的設定畫面。
    *   支援長按「貼上」功能。
    *   畫面上提供明顯的按鈕，直接導向 Google AI Studio 申請金鑰的官方網址 (`https://aistudio.google.com/app/apikey`)。
    *   明確文字說明這是用於連接 Google Gemini 的 API Key。
*   **伺服器端點 (Base URL) 選擇**：允許使用者選擇預設的 Google 官方伺服器，或輸入自建的反向代理伺服器 (Reverse Proxy) 網址。
*   **加密與持久化儲存**：API Key 寫入前必須經過加密 (如使用 `flutter_secure_storage`)，儲存於本機。啟動時自動帶入已儲存的金鑰。

### 2.2 相機自動偵測與拍攝
*   **基準幀 (Reference Frame) 穩定度偵測**：開啟相機預覽後，背景抽樣亮度。第一幀作為「基準幀 (F0)」，後續畫面與 F0 比對。若差異大於門檻，代表畫面移動，將當前畫面設為新 F0 並重置計時器；若差異極小且維持 2 秒以上，即自動觸發擷取。
*   **錯誤防護機制**：一旦發生 API 錯誤彈出視窗，必須立刻停止自動偵測，直到使用者手動點擊「確定」關閉視窗後才恢復，防止無限錯誤與拍攝迴圈。
*   **效能優化**：相機影格處理（ImageStream）僅抽樣少量特徵點，降低 CPU 負載。

### 2.3 Gemini API 模型選擇與結構化 Prompt 架構
*   **最佳模型策略：鎖定 `Gemini Flash` 系列**
    *   *動態調用機制*：每次 App 啟動時呼叫 `/models` 端點讀取可用模型，**強制排除 `omni` (無免費額度)、`live`、`tts`**，並過濾出純 `Flash` 系列中版本號最高最新的端點。如果找不到，直接拋出錯誤，**絕不寫死保底模型**。
    *   *音訊架構*：不使用 `gemini_live`，改用 REST API 的 `generateContent` 並設定 `responseModalities: ["AUDIO"]`。App 接收回傳的原始 PCM 音訊後，在手機端動態掛上 WAV 標頭並寫入暫存檔，透過 `audioplayers` 播放。
*   **精簡與結構化 Prompt 注入**：為了徹底消除 AI 幻覺與處理殘缺頁面，背景 Prompt 必須極度精簡，重點放在「排除相鄰殘頁」與「完整段落」。
    1.  **隱藏的固定 Prompt**：
        > You are a reading assistant for children.
        > Rules:
        > 1. Extract and read ONLY the complete text from the PRIMARY full page in the image.
        > 2. If there are edge fragments of an adjacent page, strictly IGNORE them.
        > 3. If it's a partial page, read ONLY complete paragraphs.
        > 4. If it's a 2-page spread, read both pages in order.
        > 5. No hallucination, guessing, preamble, or postscript. Just the text.
        > 6. If no text is found, say: "沒有找到文字喔"
    2.  **使用者個性化 Prompt**：附加於上述固定 Prompt 之後，要求 Gemini 遵循使用者的語速、口音等額外指示。

### 2.4 閱讀 UI 狀態機與隱藏設定入口
1.  **隱藏設定入口**：在畫面的角落會有一個「半透明的上鎖圖示」。**長按**該圖示後，會進入「設定」頁面。
2.  **掃描中**：全螢幕相機畫面。
3.  **朗讀中**：相機預覽凍結，畫面出現「暫停 (Pause)」圖示。
4.  **已暫停**：按下暫停後，語音停止，圖示轉換為「繼續 (Resume)」，同時解鎖「下一頁 (Next)」圖示。
5.  **下一頁**：點擊「下一頁」才會返回【掃描中】，雙重確認防止誤觸。

### 2.5 設定頁面 (Settings)
進入設定頁面後，提供以下功能：
*   **伺服器與 API Key 管理**：允許修改 Base URL（官方或自建）並重新輸入/加密儲存 API Key。
*   **個性化 Prompt 設定欄**：
    *   提供一個支援複製、貼上與修改的大型文字輸入框。
    *   **預設值 (Default Value)**：該文字框預設將填入以下內容，讓使用者一目了然並可直接修改：
        `中文以台灣說話方式朗讀，英語則以英格蘭口音，遇到6歲以下兒童不宜的不要朗讀，語速為0.9`

---

## 3. 技術棧選擇 (Technical Stack)
*   **UI 框架**: Flutter (Dart)
*   **狀態管理**: `flutter_riverpod`
*   **網路請求**: `dio`
*   **本地資料加密儲存**: `flutter_secure_storage` (用於 API Key)
*   **本地一般設定儲存**: `shared_preferences` (用於 Prompt、Base URL 等)
*   **相機與影像分析**: `camera` 配合 Isolate。

---

## 4. 開發原則與第三方套件約定
*   **連網搜尋前置作業**：撰寫關鍵模組前，先至 pub.dev 搜尋最佳套件。
*   **安全宣告**：開發過程的自動化測試，**絕不會**讀取或使用使用者本機真實的 API Key。
*   **絕不重複造輪子**。

---

## 5. 測試與打包規範（無 ADB 模式）
1.  **自動打包**：執行 `flutter build apk --debug` 產出 APK。
2.  **啟動本地 Server**：使用 Python HTTP Server 將輸出目錄公開。
3.  **產出 QR Code**：自動抓取區域網路 IP 生成下載 QR Code。
4.  **手機端安裝**：掃描螢幕上的 QR Code 直接安裝。
5.  **App Icon**：採用已生成的「戴著眼鏡的小樹懶」作為 App Icon。

---

## 6. 版本演進策略 (Version Roadmap)

### v0.3: 首次測試 MVP 版本
**目標**：確保核心流程跑通，並具備基礎可用性。
*   實作初次啟動的伺服器選擇與 API Key 輸入。
*   實作設定頁 (包含預設的個性化 Prompt 欄位)。
*   實作 Camera 預覽與雙重確認的 UI 狀態機。
*   完成 Gemini Flash API 連線 (結合隱藏固定 Prompt 與個性化 Prompt)。
*   實作自動打包與 QR Code 安裝腳本。

### v0.7: 功能完善版 (GitHub 公測)
**目標**：補齊防護機制，支援多國語系。
*   實作基於 Isolate 的相機畫面穩定度自動偵測演算法。
*   導入完整的 i18n 多國語系架構。

### v0.8: 重構與優化保留版
**目標**：作為 GitHub 公測後收集回饋的緩衝版本，進行重大架構重構或效能調校，確保進入 Google Play 前的穩定性。

### v0.9: 更加完善版 (Google Play 商店公測)
*   效能優化 (解決連續翻頁的記憶體洩漏問題)。

### v1.0: 長期穩定版
*   視覺全面美化 (加入微動畫、過渡效果)。
*   完整的異常處理與自動回報機制。
