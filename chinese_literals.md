# App 中文字串列表

## lib/main.dart
- Line 26: 小樹懶伴讀

## lib/main_showcase.dart
- Line 19: 小樹懶彩蛋鑑賞
- Line 28: 場景 0：樹枝懸掛 (Hanging)
- Line 43: 場景 1：媽媽背上 (On Mother)
- Line 58: 場景 2：蘋果撥弄 (Poking Apple)

## lib/services/gemini_service.dart
- Line 43: 🚨 處理流程發生錯誤: $e
- Line 64: 🚨 TTS 流程發生錯誤: $e

## lib/services/model_selector_service.dart
- Line 125: 模型名單為空
- Line 162: 無可用 Layout 模型
- Line 167: 模型名單為空
- Line 197: 無可用模型

## lib/services/storage_service.dart
- Line 16: 中文以台灣說話方式朗讀，英語則以英格蘭口音，語速為0.9。請用生動活潑、說故事的語氣朗讀。

## lib/services/1_rotation/rotation_service.dart
- Line 51: 🔄 [Phase 0] 產生輕量縮圖供角度測量...
- Line 59: 縮圖產生失敗
- Line 62: 🔄 [Phase 1] Pre-Rotation: 偵測圖片旋轉角度...
- Line 99: 這看起來不是圖書或文件喔！請對準書本再試一次。
- Line 105: ✅ 解析完成 -> 原圖大小: ${thumbData[
- Line 105: ]}x${thumbData['h']}, 最終旋轉 $detectedRotation 度
- Line 107: 這看起來不是圖書或文件喔
- Line 110: ⚠️ [Phase 1] 測量角度失敗，預設不旋轉: $e

## lib/services/2_crop/crop_service.dart
- Line 106: 🔄 [Phase 1.5] 大方讀入整圖並生成 Proxy Image (旋轉 ${rotationResult.degrees} 度)...
- Line 118: Phase 1.5 圖片解碼失敗
- Line 121: 🔄 [Phase 2] OCR Layout: 取得精細的段落資訊...
- Line 193: ⚠️ Layout 模型未回傳任何區塊，預設全圖裁切
- Line 196: ✅ Layout 解析完成，共切出 ${modelTextBoxes.length} 個區塊。
- Line 202: 🔄 [Phase 2.5] 進行 ${modelTextBoxes.length} 個區塊的高解析度原圖裁切...
- Line 213: Phase 2.5 裁切失敗

## lib/services/3_ocr/ocr_service.dart
- Line 16: 🚀 [Phase 3] 啟動異步 OCR 佇列，共 ${processedChunks.length} 塊
- Line 36: ▶️ 發送 Chunk ${i + 1} / ${processedChunks.length} (RPM限流發送)
- Line 46: 📁 已儲存 OCR 裁切圖: ${file.path}
- Line 48: ⚠️ 無法儲存裁切圖: $e
- Line 86: API 沒有回傳 candidates 陣列，可能是模型拒絕回答或結構異常
- Line 90: API 回傳的 candidates 缺乏 content
- Line 94: API 回傳的 content 缺乏 parts
- Line 99: ✅ Chunk ${i + 1} 辨識為無文字區域，已跳過
- Line 106: ✅ Chunk ${i + 1} 辨識成功
- Line 109: ❌ Chunk ${i + 1} 辨識失敗 ($e)
- Line 122: ⏳ 等待 4.1 秒以符合 15 RPM 限制...

## lib/services/4_tts/tts_service.dart
- Line 90: 🔊 [TTS 請求] 正在使用模型 $modelName 朗讀: "$previewText"
- Line 102: API 回傳格式錯誤 (candidates 為空)
- Line 107: 被 API 拒絕生成 (FinishReason: $finishReason)
- Line 111: API 回傳格式錯誤 (parts 為空)
- Line 127: API 沒有回傳音訊，可能是回傳了純文字。
- Line 135: ⚠️ 模型 $modelName 遭遇 429 Rate Limit，等待 5 秒後重試 (第 ${retries + 1} 次重試)...
- Line 140: ⚠️ 模型 $modelName 語音生成失敗: $e
- Line 148: 🔄 自動降級，切換至備援模型: ${topModels[m + 1]}
- Line 153: ❌ TTS 所有可用模型皆失敗

## lib/services/core/gemini_api_client.dart
- Line 76: 🚨 API Key 格式錯誤或已被撤銷
- Line 84: 🔍 [Cache] 沿用 OCR 模型: ${_cachedModel!.first}
- Line 90: 🔍 驗證 API Key (${i+1}/3)...
- Line 97: 無法與模型溝通，請檢查 API Key 是否正確且具有權限。
- Line 111: 無法取得模型: $e
- Line 117: 🔍 [Cache] 沿用 Layout 模型: ${_cachedLayoutModel!.first}
- Line 130: 無法取得 Layout 模型: $e
- Line 136: 🔍 [Cache] 沿用 TTS 模型: ${_cachedTtsModel!.first}
- Line 142: 🔍 驗證 API Key (TTS) (${i+1}/3)...
- Line 149: 無法與 TTS 模型溝通，請檢查 API Key 是否正確且具有權限。
- Line 169: ⚠️ 模型清單獲取異常 ($e)，啟用安全備援: $fallback
- Line 195: ⚠️ 模型 $modelName 遭遇 ${isServerError ? 
- Line 195:  : '429 Rate Limit'}，等待 4 秒後重試 (第 ${retries + 1} 次)...
- Line 200: ⚠️ 核心模型 $modelName 失敗 (嘗試 $retries 次): $e
- Line 205: 🔄 自動降級切換至備援模型 ${topModels[i + 1]}...
- Line 208: 所有可用模型皆無法完成請求

## lib/ui/screens/api_key_screen.dart
- Line 22: 請先輸入 API Key
- Line 40: 網址已複製到剪貼簿，請開啟瀏覽器貼上
- Line 61: 歡迎使用小樹懶伴讀
- Line 67: 第一次使用，請輸入 Google Gemini 的 API Key 才能連線喔！\n
- Line 68: (長按輸入框可以貼上)
- Line 80: 請貼上 Gemini API Key
- Line 104: 開始閱讀
- Line 112: 還沒有 Key？前往 Google AI Studio 申請

## lib/ui/screens/camera_reader_screen.dart
- Line 86: 💤 標題播畢，暫停 0.8 秒換氣...
- Line 98: ⚠️ 請求所有檔案存取權限 (用於除錯儲存圖檔)...
- Line 105: ✅ 權限請求完成
- Line 111: 📱 App 版本: v${info.version}+${info.buildNumber}
- Line 113: 📱 App 版本讀取失敗: $e
- Line 143: 發生錯誤
- Line 163: 確定
- Line 281: 請先設定 API Key
- Line 298: 【階段一】開始影像辨識...
- Line 341: 【階段二】開始漸進式呈現與動態語音...
- Line 352: ... (解析中)
- Line 369: 影像辨識完成 (總耗時: ${stopwatch.elapsedMilliseconds}ms)
- Line 377: 判斷為非書本或無文字，終止流程
- Line 379: 這似乎不是一本書，請對準書本重新拍攝！
- Line 381: 沒有辨識到有效的文字，或者文字過於靠近邊緣被濾除，請調整角度重新拍攝！
- Line 391: ❌ 發生錯誤: $e
- Line 395: 未辨識到有效文字
- Line 411: 讀取失敗
- Line 487: ⏸️ 暫停狀態，停止預載背景佇列
- Line 512: ⏳ 滑動視窗防護啟動：需冷卻 $waitSeconds 秒以避免 429
- Line 521: 開始下載 Chunk ${i + 1} (長度: ${chunk.text.length}字)
- Line 556: ✅ Chunk ${i + 1} 下載完成 (${stopwatch.elapsedMilliseconds}ms)
- Line 567: ❌ Chunk ${i + 1} 下載失敗: $e
- Line 582: 🎉 全部朗讀完畢
- Line 598: ⚠️ 跳過錯誤的 Chunk ${nextChunkIndex + 1}
- Line 602: ⏳ 等待 Chunk ${nextChunkIndex + 1} 下載中...
- Line 735: 小樹懶正在為您準備...
- Line 777: 正在與 Gemini 溝通...

## lib/ui/screens/settings_screen.dart
- Line 28: 設定已儲存 ✅
- Line 48: 設定
- Line 57: 個性化 Prompt 設定
- Line 61: 您可以在此加入客製化指令，例如：中文以台灣說話方式朗讀，
- Line 62: 英語則以英格蘭口音，語速為0.9。請用生動活潑、說故事的語氣朗讀。
- Line 81: 自訂伺服器 (Base URL)
- Line 93: 留空則使用 Google 官方伺服器
- Line 107: 儲存設定
- Line 114: 重新輸入 API Key

