# Gemini Readmate - 核心架構與踩坑防呆指南 (PRD / Architecture Guide)

這份文件記錄了本專案在影像處理、OCR 辨識與架構重構過程中，所有曾經發生過的**血淚教訓與已克服的技術陷阱**。
這不是一份概略的說明，而是**帶有精確邏輯與參數的技術規格書**。
**⚠️ 任何 Agent 在修改 `gemini_service.dart` 之前，都必須先詳細閱讀本文件的處理程序與關鍵數值，嚴禁重蹈覆轍！⚠️**

---

## 1. 影像處理與裁切：WYSIWYG 基準影像與幾何安全邊界
*   **痛點 1 (座標錯位)**：過去將降維後的圖片送交 Gemini，卻在拿到座標後去切原始 4K 圖片，導致座標錯位。
*   **痛點 2 (文字邊緣截斷)**：遇到傾斜拍攝時，軸對齊邊界框 (AABB) 會緊貼文字邊緣，導致傾斜的字元被物理裁切砍斷。
*   **標準處理程序**：
    1. 接收手機原始拍攝的 Byte 陣列。
    2. 若大於 1920px，則等比例縮放至長邊為 1920px（保留清晰度且防止 Gemini OOM）。
    3. 執行旋轉轉正。
    4. **【關鍵點】** 將此圖片編碼為 `proxyBytes`。
    5. 將 `proxyBytes` 轉為 Base64 送交 Gemini 進行排版分析。
    6. 當 Gemini 回傳 0~1000 的相對座標時，**必須再次使用 `proxyBytes` 來進行實體裁切**。
    7. **【幾何留白防線 (Padding)】**：在依據 `[ymin, xmin, ymax, xmax]` 裁切時，必須往外延伸足夠的 Padding（例如 10~15 像素，確保不可越界）。這是防止斜切文字遭到截斷的物理防線！

## 2. 複雜版位應付與排版解析 (Layout Analysis)
*   **痛點**：繪本排版極度自由，Gemini 常被插圖誤導，且無法正確判斷跨頁的閱讀順序。
*   **標準處理程序 (送給 Gemini 的精確 Prompt 規範)**：
    必須強制送出以下 Prompt 結構與警告：
    ```json
    {
      "layout_analysis": {
        "binding_direction": "rtl" // 直排為 rtl，橫排為 ltr
      },
      "right_page": [ { "box": [ymin, xmin, ymax, xmax] } ],
      "left_page":  [ { "box": [ymin, xmin, ymax, xmax] } ]
    }
    ```
    *   **強制排除規則**：加入 `[IGNORE ALL illustrations, drawings, and non-text graphical elements. ONLY extract text blocks.]`，嚴格禁止框選任何插畫與背景。
    *   **物理書脊錨點 (Spine Anchor)**：在 Prompt 中指明「這是一張跨頁圖片，中間有一條垂直的書脊（Spine）」。強迫模型在視覺上切分畫面，將書脊右邊放入 `right_page`，左邊放入 `left_page`。

## 3. 文字框閱讀順序 (Deterministic Sorting)
*   **痛點**：Gemini 雖然能找出文字框，但回傳陣列的順序常常是亂跳的，導致朗讀順序錯亂。
*   **標準處理程序 (Dart 接管排序)**：
    *   絕對不要信任模型給的 `block_sequence` 或陣列原始順序。
    *   取得 `right_page` 與 `left_page` 後，在 Dart 端寫一個獨立的排序邏輯：
        *   **直排中文 (rtl)**：遍歷 Bounding Box 的 `xmax`（右邊界），強迫將 `xmax` **數值越大（越靠右）的排在越前面**。
        *   **橫排中英文 (ltr)**：遍歷 Bounding Box 的 `ymin`（上邊界），強迫將 `ymin` **數值越小（越靠上）的排在越前面**。

## 4. OCR 模型幻覺防禦與讀取前處理
*   **痛點 1 (反光干擾)**：童書常使用會反光的銅版紙，全域二值化會讓高光區變成死白斷字，陰影區變成死黑。
*   **痛點 2 (無文字幻覺)**：有時候即使加入了 Padding，裁切區塊依然不小心切到純草叢或藤蔓，導致 OCR 模型產生「腦補幻覺」，硬是擠出不相干的文字。
*   **標準處理程序**：
    1. **Bradley-Roth 自適應二值化**：
       * 原尺寸灰階化 (Grayscale) -> 建立全尺寸積分圖 (Integral Image) -> 執行二值化演算。
       * **區塊大小 (Window Size)**：必須設定為 `width ~/ 8`。
       * **敏感寬容度 (`t`)**：必須嚴格設定在 **`0.12`**（範圍限於 `0.10` 到 `0.15`），完美抵抗反光並保留注音符號。
       * 處理完成後，直接輸出純黑純白的 JPEG。絕對禁止加入 Erosion。
    2. **Anti-Hallucination (防腦補) Prompt**：
       * OCR (Phase 3) 時，必須在 Prompt 中明確加入：「若畫面中沒有任何有效文字（例如純插圖、純草地），請直接輸出 `[NO_TEXT]`」。
       * 解析時若收到 `[NO_TEXT]`，程式必須直接跳過該區塊，禁止將任何報錯字眼注入 UI 中。

## 5. 資源配額感知：併發 OCR 與解謎式 UI (Out-of-order Progressive UI)
*   **痛點**：Sequential (循序) 呼叫 OCR 會讓使用者死等超過 45 秒。
*   **標準處理程序**：
    *   **極速併發**：利用一般模型 (15 RPM) 的餘裕，透過 `Future.wait` 與 `StreamController` 將所有裁切區塊（例如一頁 10 塊）**同時發射**。
    *   **無序渲染防護**：因為回傳是亂序的，UI 必須初始化一個固定長度陣列填滿「... (解析中)」。
    *   **Type-in 動態亮起**：只要第一塊回傳，立刻關閉 Loading。後續區塊依據 `chunkIndex` 動態插入並 `setState`。人類會看到文字像解謎一樣在各段落浮現，徹底消除死當感。

## 6. TTS 狀態機與滑動視窗防護 (Sliding Window Rate Limiter)
*   **痛點**：TTS 只有極度嚴苛的 3 RPM。如果使用固定秒數延遲會浪費效能；如果等語音唸完才送下一塊，會因為下載延遲造成嚴重語音中斷。
*   **標準處理程序**：
    *   **指數型切塊 (Exponential Chunking)**：將所有文字集結後，嚴格遵循 `[2, 5, 12, 30, 70]` 句話的數量進行動態切塊 (`_AudioChunk`)。這保證了第一段只有 2 句話，達到瞬間發音的極致體驗。
    *   **3 秒防亂序間隔**：發送請求時，前 3 次請求雖為連發，但強制間隔 3 秒 (2~3秒)，避免 API 負載平衡器將回傳順序搞混，同時避免瞬間爆發流量。
    *   **65 秒滑動視窗 (Sliding Window)**：使用陣列記錄最近 3 次 TTS 請求的精確時間戳記。
        *   發射第 4 次請求時，程式只檢查倒數第 3 次請求的時間：**「現在距離第 1 塊發射，滿 65 秒（含 5 秒網路/計價冗餘）了嗎？」**
        *   若未滿 65 秒則 `Future.delayed` 待機。此做法完美貼合 Google API 的 1 分鐘動態窗口，不僅 100% 擋下 429 錯誤，更確保巨大的 30 句 Chunk 有充足的背景時間存入手機本地 Cache (`tempDir`)，達成零延遲播放！

## 7. 系統維護紀律
*   **OOM 防禦**：所有解碼、裁切、積分圖運算，必須封裝在 `Isolate.run()` 中，嚴禁在 Main Thread 執行影像解碼。避免引入會破壞 AGP/Gradle 的原生裁切套件。
*   **推送原則 (Penalty Rule)**：開發與除錯過程中，僅可於本地端執行 `git add .` 與 `git commit`。**絕對禁止**擅自執行 `git push`，必須等待使用者明確回覆「可以推送了」才可放行。
