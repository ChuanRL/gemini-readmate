import os

new_content = """# Gemini Readmate - 核心架構與處理準則 (PRD / Architecture Guide)

這是一份專為幼童、閱讀障礙者與視障者設計的閱讀輔助工具。
本文件記錄了架構設計、核心演算法以及這幾天（2026.08）所達成的重要技術突破。

## 1. 動態模型評分與調度演算法 (Dynamic Model Selector)
*   **目標**：不寫死任何特定模型名稱（如 gemini-3.7-flash），而是透過向伺服器獲取最新模型清單，並依據任務需求套用計分公式，動態指派最佳模型。
*   **輕量任務 (方向校正、測速)**：極致追求速度。優先級為 `lite` > `flash` > `pro`。演算法給予 `lite` 極高加成，並對 `pro` 大幅扣分，確保由最輕薄極速的模型接手。
*   **複雜版面分析 (文字框 XY 座標與閱讀順序)**：需要強大的視覺空間邏輯。優先級為 `flash` > `pro` > `lite`。演算法看重大版號 (Major Version) 並給予純 `flash` 模型最高加成，確保空間排序由聰明且穩定的模型處理。同時具備防呆機制，扣除絕對最新版的分數以避開不穩定的實驗性版本。
*   **過濾機制**：自動剔除 `embed`、`tts` 等非純視覺任務模型；若使用者填寫 3 組以上 Key，系統會主動剔除舊版 1.x 與 2.x 模型。

## 2. 影像處理、版面定位與排序 (Vision, Layout & Sorting)
*   **切割縮放**：將高解析度影像等比例縮放至 1920px 內，避免 Gemini OOM，並將影像轉為 Base64 傳送。
*   **版面分析與防切割**：在 Prompt 中定義 `right_page` 與 `left_page` 以及綁定方向 (`binding_direction`)。強制提取文字區塊並忽略插圖。
*   **決定性排序 (Deterministic Sorting)**：
    *   **直書 (rtl)**：依據 Bounding Box 的 `xmax` (右側邊界)，由大到小排序。
    *   **橫書 (ltr)**：依據 Bounding Box 的 `ymin` (上側邊界)，由小到大排序。

## 3. OCR 提取與 Prompt 哲學 (OCR & Prompting)
*   **影像優化**：採用 Bradley-Roth 區域二值化演算法（利用積分影像 Integral Image 加速），搭配預設靈敏度 `0.12`，消除陰影並突顯文字。
*   **明確、簡單、正向的 Prompt 原則**：
    *   主體 Prompt 設計不依賴冗長或嚴苛的負面表述（不寫「嚴禁」、「絕對不准」），而是採用最清晰直接的正向引導（例如：「中文以台灣說話方式朗讀...」）。
    *   彩蛋機制在物理架構上與核心程式完全隔離，確保主體的 Prompt 運作不受干擾。
    *   透過明確且正向的文字，引導模型發揮最大效能，減少 Token 消耗，並以溫暖親切的語氣朗讀內容。
    *   加入 `[NO_TEXT]` 標記處理全黑或無文字的誤判情況。

## 4. 多組 API 金鑰備援與智慧輪替 (Multi-Key Rotation)
*   **目標**：突破 Gemini 免費版嚴苛的 API 限制（3 RPM / 20 RPD）。
*   **多組密鑰儲存**：設定頁面支援 1 組主 API Key 與 4 組備用 API Key，共計 5 組。
*   **智慧無縫輪替 (Key Rotation)**：當系統偵測到 HTTP 429（Quota Exceeded 或 Too Many Requests）時，底層的 `GeminiApiClient` 會自動切換到下一把可用的備用鑰匙，無縫接續先前的任務，不中斷使用者的閱讀體驗。
*   **OCR 與 TTS 獨立計算**：影像辨識 (OCR) 與語音生成 (TTS) 的金鑰使用指標完全獨立分開計算，將每一把鑰匙的免費額度利用到極致。

## 5. TTS 語音生成與動態限流 (TTS Rate Limiting)
*   **指數型分段 (Exponential Chunking)**：將長篇文章依據 `[2, 5, 12, 30, 70]` 逐步增加的字數進行分段，確保第一句能在一秒內生成並播放。
*   **滑動視窗限流 (Sliding Window Rate Limiter)**：
    *   為了避開 3 RPM 的限制，系統會追蹤最近 3 次 TTS 請求的時間戳記。
    *   發起第 4 次請求前，系統會檢查前 3 次請求是否在最近 65 秒內。若是，則精準計算並 `Future.delayed` 補足剩餘秒數，確保 100% 繞過 429 錯誤。

## 6. 並行處理與流暢 UI (Concurrency & UI)
*   **亂序並發 OCR**：使用 `Future.wait` 搭配 15 RPM 輪替，將所有文字框並發送出辨識。
*   **漸進式打字機 UI**：UI 會先初始化等量的「...」佔位符，當任一區塊的 OCR 提早完成時，便利用 `chunkIndex` 在對應位置即時更新文字，帶來流暢的視覺回饋。

## 7. 全球化 30 國多語系支援 (i18n Globalization)
*   **全面多語系化**：透過自動化腳本結合 Gemini，將 App 介面完整翻譯成 30 種國家語言 (ARB 字典檔)。
*   **安全降級 (Fallback)**：將 `app_en_US.arb` 設為基礎模板 (`template-arb-file`)，當裝置語言無對應時自動退回英文。支援 Android 13+ 的獨立 App 語言切換。
*   **編譯器除錯**：針對 Flutter `gen-l10n` 對變數元資料的嚴苛檢查，採用純文字中括號 `[num]` 替換 `{num}` 的方式，成功繞過靜默崩潰與連環報錯。

## 8. 開發與部署鐵則
*   **OOM 防禦**：所有影像轉碼與重度運算必須放置於 `Isolate.run()` 中，嚴禁在 Main Thread 阻塞。
*   **權限隔離 (Penalty Rule)**：AI 助手嚴禁私自執行 `git push`（任何推送行為必須由使用者親自以 `--no-verify` 確認後方可執行）。
"""

filepath = r"PRD.md"
with open(filepath, "w", encoding="utf-8") as f:
    f.write(new_content)
    
print("Successfully updated PRD.md with the latest achievements.")
