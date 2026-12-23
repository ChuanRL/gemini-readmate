# 支援的語言與地區 (Supported Languages & Regions)

小樹懶伴讀面向所有年齡層的閱讀者與閱讀障礙（Dyslexia）使用者，提供友善、清晰的介面與多國語言朗讀支援。

- **首次開啟自動跟隨系統語言**：App 啟動時會直接讀取手機系統語言，無需手動設定即可快速上手。介面模板與保底語系為英文（`app_en.arb`）。
- **Android 13+ 個別應用程式語言設定 (Per-App Language Preferences)**：使用者可在手機系統設定中，單獨將本 App 切換為與系統不同的 **29 個 Flutter 原生支援語言與地區**（例如系統為日文，而本 App 設為繁體中文）。
- **桌面名稱在地化**：建置流程同步產生 29 個地區目錄、5 個母語基礎目錄（`zh`、`en`、`es`、`fr`、`pt`）與預設 `values/`，共 35 組 `strings.xml`，確保未列於 29 地區選單的同語系國家（如 `es-AR`、`fr-BE`）在桌面仍能顯示母語 App 名稱。
- **自由自訂細部地區口音**：設定頁的 Prompt 欄位開放使用者自由調整朗讀口音與語氣（例如英格蘭、蘇格蘭、美國德州等細粒度地區腔調）；預設皆為在地口音搭配英格蘭口音（英語圈 `en_GB` 為英格蘭口音，其餘英語地區依在地口音）、語速 `0.9`、生動活潑的說故事語氣。

## 華語圈 (Chinese Sphere)
- `zh_TW`：繁體中文（台灣）— 預設台灣口音朗讀
- `zh_HK`：繁體中文（香港）— 繁中介面，預設香港粵語（廣東話）朗讀
- `zh_CN`：簡體中文（中國大陸）— 簡中介面，預設中國大陸普通話朗讀
- `zh_MY`：簡體中文（馬來西亞）— 簡中介面（`小树懒伴读`），預設馬來西亞華語口音朗讀

## 英語圈 (English Sphere)
- `en_US`：English (United States) — 美式口音
- `en_GB`：English (United Kingdom) — 英格蘭口音（`an England accent`）
- `en_CA`：English (Canada) — 加拿大英語口音
- `en_AU`：English (Australia) — 澳洲英語口音
- `en_IN`：English (India) — 印度英語口音

## 亞洲 (Asia)
- `ja_JP`：日本語（日本）
- `ko_KR`：한국어（韓國）
- `id_ID`：Bahasa Indonesia（印尼）
- `vi_VN`：Tiếng Việt（越南）
- `th_TH`：ไทย（泰國）
- `hi_IN`：हिन्दी（印度）
- `bn_BD`：বাংলা（孟加拉）

## 歐洲與加拿大 (Europe & Canada)
- `es_ES`：Español (Spain)
- `fr_FR`：Français (France)
- `fr_CA`：Français canadien (Canada)
- `de_DE`：Deutsch (Germany)
- `pt_PT`：Português (Portugal)
- `it_IT`：Italiano (Italy / Vatican City)

## 中南美洲與非洲 (Latin America & Africa)
- `es_MX`：Español (Mexico)
- `pt_BR`：Português (Brazil)
- `ar_SA`：العربية (Saudi Arabia) — 介面通用現代標準阿拉伯語（`ar`）；地區設為 `ar_SA` 時自動套用沙烏地自然口音朗讀
- `sw_KE`：Kiswahili (Kenya / Tanzania)

## 🇹🇼 台灣邦交國特化 (Taiwan Diplomatic Allies)
- `es_GT`：Español (Guatemala)
- `es_PY`：Español (Paraguay)
- `fr_HT`：Français (Haiti) — 列入 Android 29 個原生語言選單
- `ht_HT`：Kreyòl ayisyen / Haitian Creole（海地）— 因 Flutter 原生 `kMaterialSupportedLanguages` 尚未內建 `ht`，Android 個別應用程式語言選單提供海地官方語言 `fr_HT`；若使用者將手機系統語言直接設為 `ht_HT`（且未透過個別應用程式語言改選其他語系），App 介面會自動採用英文，同時自動啟用海地克里奧爾語朗讀口音。
