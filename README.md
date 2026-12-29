<div align="center">

<img src="docs/readme_assets/icons/book.svg" width="84" alt="Read for Kids by Gemini icon" />

# Read for Kids by Gemini（小樹懶伴讀）

**Turn any paper picture book into a warm, spoken story — a free open-source reading companion for young kids and dyslexic learners.**  
**把任何紙本繪本變成溫柔的有聲書 —— 專為幼童與閱讀障礙孩子打造的免費公益伴讀 APP**

[![Android](https://img.shields.io/badge/Android-9.0%2B-3DDC84?style=for-the-badge&logo=android&logoColor=white)](https://github.com/ChuanRL/gemini-readmate/releases)
[![Public Beta](https://img.shields.io/github/v/release/ChuanRL/gemini-readmate?include_prereleases&label=Public%20Beta&color=FF9800&style=for-the-badge)](https://github.com/ChuanRL/gemini-readmate/releases)
[![License: GPL v3](https://img.shields.io/badge/License-GPL--3.0-blue?style=for-the-badge)](LICENSE)
[![100% Free & Open Source](https://img.shields.io/badge/100%25%20Free-Open%20Source-E91E63?style=for-the-badge)](#)

### [🇺🇸 English](#english) &nbsp;&nbsp;|&nbsp;&nbsp; [🇹🇼 正體中文（台灣）](#zh-tw)

</div>

---

<a id="english"></a>

<div align="center">

[📥 Download Beta APK](#en-download) • [🔑 3-Step Free Setup](#en-setup) • [🌍 Languages](#en-languages) • [💬 Share Feedback](#en-feedback) • [🇹🇼 切換至正體中文](#zh-tw)

</div>

## <img src="docs/readme_assets/icons/book.svg" width="28" align="absmiddle" /> Why We Built This

For kids with **dyslexia**, **autism spectrum traits**, or little ones just opening their first books, a wall of printed text doesn't look like an adventure — it feels like a brick wall.

**Read for Kids by Gemini** (*Little Sloth Reading Buddy*) was built around one simple promise: **every paper book on your shelf deserves to come alive out loud.**

No cluttered menus. No jarring error pop-ups to spook a child. Just point the camera at a page, take a breath, and listen together.

---

## <img src="docs/readme_assets/icons/camera.svg" width="28" align="absmiddle" /> Snap a Page, Hear a Story

- **Hands-free 2-second auto-capture**  
  Hold the phone steady over a page for **2 seconds** and it snaps automatically — no hunting for a tiny shutter button.

- **Handles messy angles & tricky layouts**  
  Book tilted? Open across a two-page spine? Vertical Asian typography? Our layout engine straightens the page, skips illustrations and page numbers, and reads in the right order.

- **Words appear like puzzle pieces**  
  As the story plays, recognized lines gently fade onto the screen, helping kids connect spoken sounds to written words.

- **Warm voice, kid-friendly pace**  
  Defaults to a calm **0.9x storytelling pace**. Parents can tweak accents, tone, or content rules in plain English (e.g., *"skip anything scary for a 6-year-old"*).

- **Tiny-finger proof parent lock**  
  Kids only see big **Pause** and **Next Page** buttons. Every setting stays tucked behind a **translucent corner lock** that only opens with a deliberate long press.

### Share From Any App (Web, PDF, Word `.docx` & Highlighted Text)

- **One-tap sharing**: Share a web link, PDF, Word `.docx` file, or plain text directly to **Little Sloth Reading Buddy** from your browser, file manager, or reading app.
- **Highlight-to-read**: Select any paragraph in another app and tap **Little Sloth Reading Buddy** in Android's floating text menu to hear it aloud immediately (original text is never modified).
- **Clean article focus**: Strips navigation menus, captions, and tiny footnotes automatically, reads up to **12,000 characters** per share at natural sentence boundaries, and supports long-press copying of the story text.
- **Good to know**: Legacy Word `.doc` files should be saved as `.docx` first; image-only scanned PDFs do not contain selectable text, so please photograph those pages with the camera instead.

---

<a id="en-download"></a>

## <img src="docs/readme_assets/icons/mobile.svg" width="28" align="absmiddle" /> Download the Public Beta (Android)

The app is currently in **Public Beta** and runs on **Android 9.0 or newer** phones and tablets.

1. **Open the Releases page**  
   Head over to 👉 [**GitHub Releases (Latest Version)**](https://github.com/ChuanRL/gemini-readmate/releases)

2. **Grab the APK file**  
   Under the `Assets` section, tap the latest `.apk` file to download it to your phone.

3. **Allow & install**  
   Tap the downloaded file to install. If Android asks to **"Allow installing unknown apps"**, go ahead and approve it — then launch **Little Sloth Reading Buddy**.

> **💡 Quick heads-up for parents**  
> Because this is a 100% free, community-built project (not yet on the Google Play Store), Android will show a standard security prompt the first time you sideload it. That's completely normal!

---

<a id="en-setup"></a>

## <img src="docs/readme_assets/icons/key.svg" width="28" align="absmiddle" /> Zero-Friction Setup: 3 Steps to Your Free Passkey

The first time you open the app, it asks for a **Google Gemini API Key** — think of it as a free personal passkey.

### Why Gemini? (And why it stays \$0)

- **It actually reads picture books right**: Standard scanners choke on playful fonts and busy illustrations. Gemini understands page layout and reads aloud with natural human warmth.
- **Generous free tier, zero credit card**: Any regular **Google account** works — no billing setup or credit card required.
- **Independent quotas per project**: If your child devours so many books that you hit a daily limit, you can spin up extra free projects in Google's console in seconds. **Each project gets its own separate free quota**, so storytime never has to stop.

---

### Set it up in 60 seconds

#### Step 1: Open Google AI Studio
Sign in with your Google account on your phone or laptop:  
👉 **https://aistudio.google.com/apikey**

#### Step 2: Create your free passkey
Tap **"Create API key"**, pick any project (or create a fresh one), and hit **Copy**.  
*(Pro tip: You can make 2 to 5 keys across different projects and drop them all in as backups!)*

#### Step 3: Paste & press play
Open the app, **press and hold the text box to paste** your key, and tap **Start Reading**. That's it!

<br>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/readme_assets/onboarding-api-key.jpg" width="260" alt="First-time API Key onboarding screen" />
      <br />
      <strong>First-Time Welcome Screen</strong><br />
      Press & hold to paste your key, then tap <code>Start Reading</code>.<br />
      Includes a direct shortcut button to Google AI Studio.
    </td>
    <td align="center" width="50%">
      <img src="docs/readme_assets/parent-settings-lock.jpg" width="260" alt="Parent settings screen behind long-press lock" />
      <br />
      <strong>Parent Settings (Long-press the corner lock)</strong><br />
      Load up to <strong>5 API keys</strong> for automatic rotation,<br />
      plus customize speech rate, accents, and storytelling tone.
    </td>
  </tr>
</table>

---

<a id="en-languages"></a>

## <img src="docs/readme_assets/icons/speaker.svg" width="28" align="absmiddle" /> 30 Languages & Counting

Supports **30 languages and regional variants**, including **Android 13+ Per-App Language Preferences** (keep your phone in English while the app runs in Spanish, Japanese, or Traditional Chinese).

| Region / Group | Included Languages & Highlights |
| :--- | :--- |
| **English** | US, UK, Canada, Australia, India |
| **Chinese** | Traditional Chinese (**Taiwan default**, Hong Kong), Simplified Chinese (Mainland China, Malaysia) |
| **Asia** | Japanese, Korean, Indonesian, Vietnamese, Thai, Hindi, Bengali |
| **Europe, Americas & Africa** | Spanish (Spain, Mexico), French (France, Canada), German, Portuguese (Portugal, Brazil), Italian, Arabic, Swahili |
| **🇹🇼 Taiwan Diplomatic Allies** | Spanish (Guatemala, Paraguay), French (Haiti), Haitian Creole |

📄 Browse the full language code list here: [Supported Languages & Regions (SUPPORTED_LANGUAGES.md)](SUPPORTED_LANGUAGES.md)

---

<a id="en-privacy"></a>

## <img src="docs/readme_assets/icons/shield.svg" width="28" align="absmiddle" /> Our Privacy Promise to Parents

When it comes to tools for children, trust isn't optional:

- **Zero ads, zero trackers**: No paywalls, no analytics SDKs, no sneaky data brokers.
- **Keys stay on your phone**: Your Gemini API keys are stored encrypted locally on your device.
- **No middleman servers**: Page photos go straight from your phone to Google's official Gemini API. We **never** collect, store, or see your child's photos or reading history.

---

<a id="en-feedback"></a>

## <img src="docs/readme_assets/icons/lock.svg" width="28" align="absmiddle" /> Beta Feedback (No Coding Needed!)

Real feedback from parents, special-ed teachers, and volunteers shapes every release.  
Spot a bug, a skipped line, or a tiny annoyance? Drop us a quick note on GitHub Issues:

👉 [**Open a Feedback Note (GitHub Issues)**](https://github.com/ChuanRL/gemini-readmate/issues/new)

Not a developer? No problem — just copy, paste, and fill in the blanks below:

```text
[Read for Kids - Beta Feedback]
1. Phone model & Android version: (e.g., Pixel 7 / Android 14)
2. Book language & style: (e.g., English picture book / Traditional Chinese vertical text)
3. What happened? (e.g., No audio after snapping / Button felt hard to tap / Feature wish)
4. Feel free to attach a screenshot if helpful!
```

---

## <img src="docs/readme_assets/icons/rocket.svg" width="28" align="absmiddle" /> For Makers, Educators & What's Next

### 🤖 100% Built with AI Collaboration

This entire Flutter/Dart codebase was **100% built collaboratively inside Google Antigravity IDE** — complete with automatic API key rotation, a 65-second sliding window rate-limiter to dodge free-tier `429` errors, spine-aware two-page splitting, and a zero-hallucination OCR pipeline.

- **License**: Released under **GNU General Public License v3.0 (GPL-3.0)** so every improvement stays open and free for families and classrooms forever.
- **Fork & remix freely**: Whether you're an engineer, a special-ed teacher, or a bilingual parent, fork this repo and team up with your favorite AI assistant to tune layouts, add translations, or adapt it for your local school.

### 🚀 On the Horizon: Pure Offline Speed Edition (60% Complete)

Not every classroom or family has reliable Wi-Fi — and setting up an API key can still feel like one step too many.

That's why our sister project is already underway: **Pure Offline Speed Edition (Android ML Kit + Local TTS)**:
- ✅ **Works anywhere**: Runs 100% offline — even in airplane mode
- ✅ **Zero accounts, zero passkeys**: Install, open, and start reading right out of the box

---
---

<a id="zh-tw"></a>

<div align="center">

[📥 下載公測版 APP](#-公測版下載與安裝步驟) • [🔑 3 步驟領取免費通行碼](#-家長零門檻-3-步驟領取免費通行碼) • [🌍 支援語言](#-支援語言一覽) • [💬 問題回饋](#-beta-測試回饋與問題回報) • [🇺🇸 Switch to English](#english)

</div>

## <img src="docs/readme_assets/icons/book.svg" width="28" align="absmiddle" /> 為什麼製作這個 APP？

許多**閱讀障礙（Dyslexia）**、**自閉症譜系**的孩子，以及剛開始接觸書本的幼童，面對密密麻麻的紙本文字時，很容易感到吃力或產生挫折感。

**小樹懶伴讀** 的設計初心非常簡單：**讓每一本家裡的繪本或課本，都能立刻「開口說故事」。**

我們拿掉了所有複雜按鈕與會讓孩子焦慮的錯誤視窗，只留下最純粹的「對準書本 ➔ 專心聆聽」體驗。

---

## <img src="docs/readme_assets/icons/camera.svg" width="28" align="absmiddle" /> 核心特色：拍繪本，聽故事

- **免按快門，拿穩就拍**  
  打開 APP 將鏡頭對準書頁，只要保持畫面穩定 **2 秒鐘**，系統就會自動拍照，孩子不必費力尋找拍攝鈕。

- **看懂歪斜與直排書頁**  
  就算書本拿歪了、翻開兩頁有書脊、或是傳統**直排中文繪本**，AI 都會自動轉正並排除插圖與頁碼，依正確順序朗讀。

- **文字如解謎般浮現**  
  朗讀過程中，辨識出的句子會溫柔地逐段顯現在畫面上，幫助孩子建立「聲音」與「文字」的連結。

- **語氣與語速隨心調整**  
  預設放慢語速至 **0.9 倍**，採用溫暖的說故事語調。家長也能用白話文自訂指令（例如：要求跳過不適合幼童的字詞、切換英式或美式英語）。

- **兒童防誤觸安全鎖**  
  主畫面只留「暫停」與「下一頁」大按鈕。所有設定都藏在角落的**半透明鎖頭**內，必須長按才會解鎖，避免孩子誤觸。

### 跨 App 分享與反白朗讀（網址、PDF、Word `.docx` 與純文字）

- **一鍵分享即聽**：從瀏覽器、檔案管理員或閱讀 App 直接把網頁連結、PDF、Word `.docx` 或純文字「分享」給**小樹懶伴讀**即可開始朗讀。
- **反白選字直達朗讀**：在任何 App 反白選取一段文字後，從 Android 浮動工具列點選「小樹懶伴讀」就能立刻唸出（只讀取、不修改原文字）。
- **智慧淨化正文**：自動過濾導覽列、圖說與極小註腳，單次最多於句末邊界截取 **12,000 字**以兼顧流暢與專注，並支援在朗讀畫面長按自由複製故事本文。
- **貼心提醒**：舊版 Word `.doc` 檔案請先另存為 `.docx`；純掃描圖片 PDF（不含可選取文字）請改用相機直接拍攝書頁。

---

## <img src="docs/readme_assets/icons/mobile.svg" width="28" align="absmiddle" /> 公測版下載與安裝步驟

目前專案處於 **Public Beta（公開測試階段）**，支援 **Android 9.0 以上** 的手機與平板電腦。

1. **前往下載頁面**  
   點擊進入 👉 [**GitHub Releases 最新版本頁面**](https://github.com/ChuanRL/gemini-readmate/releases)

2. **下載安裝檔（APK）**  
   在頁面的 `Assets` 區塊中，點擊下載最新版本的 `.apk` 安裝檔案。

3. **授權並完成安裝**  
   下載後點擊開啟檔案。若手機跳出「**允許安裝未知來源應用程式**」或安全性提醒，請點選「允許 / 繼續安裝」，完成後即可開啟「小樹懶伴讀」。

> **💡 溫馨提醒**  
> 由於本專案為純公益開源開發、尚未上架 Google Play 商店，Android 系統首次安裝時出現安全提示屬於正常現象，請安心使用。

---

## <img src="docs/readme_assets/icons/key.svg" width="28" align="absmiddle" /> 家長零門檻：3 步驟領取免費通行碼

第一次開啟 APP 時，畫面會請您輸入一組 **Google Gemini API Key（免費通行碼）**。

### 為什麼選擇 Gemini？而且完全免費？

- **繪本辨識準確率極高**：一般文字掃描軟體遇到藝術字體或滿版插圖經常唸錯，Gemini 能精準看懂繪本排版，並用接近真人的生動聲音唸出來。
- **Google 提供充裕的免費額度**：只要擁有一個一般的 **Google 帳號**，就能免費申請，**完全不需要綁定信用卡**。
- **多組專案額度彼此獨立**：萬一孩子今天聽故事聽到單日上限，您隨時可以在 Google 後台免費建立第 2、第 3 個獨立專案；**每個專案的免費額度各自獨立計算**，每天都能安心免費伴讀！

---

### 跟著圖片做，1 分鐘完成設定

#### 步驟 1：前往 Google 官方申請頁
在手機或電腦上開啟 Google AI Studio 官方直達連結，並登入您的 Google 帳號：  
👉 **https://aistudio.google.com/apikey**

#### 步驟 2：點擊建立您的免費通行碼
進入頁面後，點選藍色的 **「Create API key（建立 API 金鑰）」**，選擇任一個專案（或點擊建立新專案）後，按下 **複製（Copy）** 按鈕。  
*(小秘訣：您可以依需求多建立 2~5 個不同專案的金鑰作為備用！)*

#### 步驟 3：貼入 APP，立刻開始聽故事
打開「小樹懶伴讀」，**長按輸入框貼上**剛剛複製的通行碼，點選棕色大按鈕 **Start Reading** 就大功告成！

<br>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/readme_assets/onboarding-api-key.jpg" width="260" alt="首次開啟輸入 API Key 畫面" />
      <br />
      <strong>首次開啟畫面</strong><br />
      長按輸入框貼上通行碼，按下 <code>Start Reading</code> 即可開始。<br />
      下方也附有 Google AI Studio 直達按鈕。
    </td>
    <td align="center" width="50%">
      <img src="docs/readme_assets/parent-settings-lock.jpg" width="260" alt="家長進階設定畫面" />
      <br />
      <strong>家長專屬設定（長按主畫面鎖頭進入）</strong><br />
      可一次填入最多 <strong>5 組備用通行碼</strong> 自動輪替，<br />
      並自由修改語速、口音與說故事語氣。
    </td>
  </tr>
</table>

---

## <img src="docs/readme_assets/icons/speaker.svg" width="28" align="absmiddle" /> 支援語言一覽

本專案共支援 **30 種語言與地區設定**，且支援 **Android 13 以上「個別應用程式語言設定」**（即使手機介面是英文，也能單獨將小樹懶伴讀設為繁體中文）。

| 語系分類 | 支援語言與特色亮點 |
| :--- | :--- |
| **華語圈** | **繁體中文（台灣，預設）**、繁體中文（香港）、簡體中文（中國大陸 / 馬來西亞） |
| **英語圈** | 美國、英國、加拿大、澳洲、印度英語口音 |
| **亞洲主要語言** | 日語、韓語、印尼語、越南語、泰語、印地語、孟加拉語 |
| **歐美與中東非** | 西班牙語（西班牙 / 墨西哥）、法語（法國 / 加拿大）、德語、葡語（葡 / 巴）、義大利語、阿拉伯語、史瓦希里語 |
| **🇹🇼 台灣邦交國特化** | 瓜地馬拉西班牙語、巴拉圭西班牙語、海地法語、海地克里奧爾語 |

📄 想查看完整語系代碼列表，請參閱：[支援語言與地區清單 (SUPPORTED_LANGUAGES.md)](SUPPORTED_LANGUAGES.md)

---

## <img src="docs/readme_assets/icons/shield.svg" width="28" align="absmiddle" /> 隱私承諾與兒童安全

陪伴孩子閱讀的工具，安全與隱私永遠擺在第一位：

- **零廣告、零追蹤**：APP 內沒有任何廣告版位、付費牆或商業分析套件。
- **不經第三方伺服器**：您的 API Key 以加密方式僅保存在您的手機本機中。
- **照片與語音不落地**：拍攝的繪本畫面直接傳送至 Google Gemini 官方伺服器進行辨識與朗讀，開發者端**不會收集、留存或轉傳任何兒童影像與閱讀紀錄**。

---

## <img src="docs/readme_assets/icons/lock.svg" width="28" align="absmiddle" /> Beta 測試回饋與問題回報

公測期間非常需要家長、特教老師與伴讀志工的真實使用回饋！  
若您遇到閃退、辨識跳字、或有操作上覺得不順手的地方，歡迎直接到 GitHub Issues 留言告訴我們：

👉 [**點此前往回報問題 (GitHub Issues)**](https://github.com/ChuanRL/gemini-readmate/issues/new)

不會寫程式也沒關係！只要複製以下範本貼上並填入您的狀況即可：

```text
【小樹懶伴讀 - 公測回饋】
1. 手機型號與 Android 版本：（例如：Samsung A54 / Android 14）
2. 您使用的是什麼語言的書本？（例如：繁體中文直排繪本 / 英文故事書）
3. 遇到了什麼情況？（例如：拍照後沒有聲音 / 某個按鈕點不到 / 希望增加什麼功能）
4. 方便的話，歡迎附上畫面截圖！
```

---

## <img src="docs/readme_assets/icons/rocket.svg" width="28" align="absmiddle" /> 開發者專區與未來藍圖

### 🤖 100% AI 協作開源實踐

本專案 **100% 透過 Google Antigravity IDE 協作開發**，採用 Flutter / Dart 建置，並已內建 API 金鑰自動輪替、防 429 限流滑動視窗、跨頁書脊版面分離與零幻覺 OCR 管線。

- **授權條款**：採用 **GNU General Public License v3.0 (GPL-3.0)** 開源授權，確保所有衍生改良都能持續回饋給公益教育社群。
- **歡迎一起讓它更好**：無論您是工程師、教育工作者還是語言志工，都非常歡迎 **Fork 本專案**，甚至直接藉助您喜愛的 AI 工具來改良排版邏輯、微調多語翻譯，或為在地學校打造客製化版本！

### 🚀 未來藍圖：純離線極速版（開發進度 60%）

我們深知部分偏鄉學校或家庭可能沒有穩定的網路環境，或是對申請 API Key 仍感到不便。

目前正全力籌備姊妹專案 —— **「純離線極速版（Android ML Kit + 本地 TTS）」**：
- ✅ **免網路**：不依賴雲端連線，飛行模式也能順暢伴讀
- ✅ **免帳號、免申請通行碼**：下載打開就能直接用，真正零門檻

---

<div align="center">
  <sub>Lighting up every young mind eager to read ❤️ 用科技點亮每一雙渴望閱讀的眼睛</sub>
</div>
