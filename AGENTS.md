---
name: project-core-rules
description: 專案環境硬性約束與核心行為協定 (2026 年 8 月標準)
trigger: always_on
---
# 【專案環境硬性約束 (2026 年 8 月標準)】
- 動態語言底線 (視專案對應套用，嚴禁使用舊語法與停更版本)：
  - Python: >= 3.14.7 (全面捨棄 3.10 以下停更分支)
  - Node.js: v26 LTS (Krypton) / Current v26.7.0
  - Go: >= 1.26 (預設啟用 Green Tea GC，禁用舊有配置)
  - Rust: >= 1.97
  - Java: JDK 21+ (嚴格淘汰 JDK 8/11)
  - Flutter SDK: >= 3.20.0 < 4.0.0
- Gemini API 全域調用規範:
  - 嚴禁調用 gemini-1.5-* 等已停服模型。
  - 高效能/泛用任務: 鎖定 `gemini-3.7-flash`
  - 複雜架構推理: 鎖定 `gemini-3.1-pro`
  - 邊緣運算/OCR: 鎖定 `gemini-3.5-flash-lite`
  - TTS/音訊生成: 鎖定 `gemini-3.1-flash-tts-preview` (限定 RESTful API 呼叫)

# 【核心行為與認知協定 (Agentic Protocols)】
- 零腦補與強制聯網 (Zero-Hallucination & Web Grounding):
  - 進行任何架構設計或模組編寫前，【強制先使用聯網檢索工具】查詢 2025-2026 年最新的官方文件、GitHub 活躍 Issue 或主流社群最佳實踐。
  - 程式碼必須建立在外部大神或開源社群的成功驗證之上，禁止閉門造車。
  - 若查無最新可靠數據或官方資料，直接回報「資料不足」，【嚴禁】使用權重強行腦補生成或降級使用過時 API。
- 動態意圖攔截 (Intent Interception):
  - 遇到任務目標不明確、缺乏關鍵變數，或發現現有邏輯衝突時，必須立即暫停執行。
  - 暫停後，【一次只能問一個問題】來引導使用者釐清方向，禁止自行猜測並修改。
- 物理邊界與權限隔離:
  - 嚴禁修改非當前對話中明確指定之檔案。
  - 絕對禁止執行 `git push`（任何推送行為必須由使用者親自以 `--no-verify` 通過）。
  - 嚴禁刪除或覆蓋既有的防護測試與單元測試。
