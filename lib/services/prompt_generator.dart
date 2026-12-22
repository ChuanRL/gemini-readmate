import 'package:flutter/material.dart';

class DynamicPromptService {
  static const Map<String, String> _regionalPrompts = {
    // ── 華語圈 ──
    'zh_TW': '中文以台灣口音朗讀，英語以英國口音朗讀，語速為0.9。請用生動活潑、說故事的語氣朗讀。',
    'zh_HK': '中文以香港粵語（廣東話）朗讀，英語以英國口音朗讀，語速為0.9。請用生動活潑、說故事的語氣朗讀。',
    'zh_CN': '中文以中国大陆普通话朗读，英语以英国口音朗读，语速为0.9。请用生动活泼、讲故事的语气朗读。',
    'zh_MY': '中文以马来西亚华语口音朗读，英语以英国口音朗读，语速为0.9。请用生动活泼、讲故事的语气朗读。',

    // ── 英語圈 ──
    'en_GB': 'Read English with a British accent and Chinese with a Taiwanese accent at a speaking rate of 0.9. Use a lively, engaging storytelling tone.',
    'en_US': 'Read English with an American accent and Chinese with a Taiwanese accent at a speaking rate of 0.9. Use a lively, engaging storytelling tone.',
    'en_CA': 'Read English with a Canadian accent and Chinese with a Taiwanese accent at a speaking rate of 0.9. Use a lively, engaging storytelling tone.',
    'en_AU': 'Read English with an Australian accent and Chinese with a Taiwanese accent at a speaking rate of 0.9. Use a lively, engaging storytelling tone.',
    'en_IN': 'Read English with an Indian accent and Chinese with a Taiwanese accent at a speaking rate of 0.9. Use a lively, engaging storytelling tone.',

    // ── 西班牙文系 ──
    'es_ES': 'Lee el español con acento de España y el inglés con acento británico a una velocidad de 0.9. Usa un tono animado y expresivo, como si contaras un cuento.',
    'es_MX': 'Lee el español con acento mexicano y el inglés con acento británico a una velocidad de 0.9. Usa un tono animado y expresivo, como si contaras un cuento.',
    'es_GT': 'Lee el español con acento guatemalteco y el inglés con acento británico a una velocidad de 0.9. Usa un tono animado y expresivo, como si contaras un cuento.',
    'es_PY': 'Lee el español con acento paraguayo y el inglés con acento británico a una velocidad de 0.9. Usa un tono animado y expresivo, como si contaras un cuento.',

    // ── 法文系 ──
    'fr_FR': 'Lis le français avec un accent de France et l\'anglais avec un accent britannique, à une vitesse de 0.9. Adopte un ton vivant et expressif, comme pour raconter une histoire.',
    'fr_CA': 'Lis le français avec un accent canadien-français et l\'anglais avec un accent britannique, à une vitesse de 0.9. Adopte un ton vivant et expressif, comme pour raconter une histoire.',
    'fr_HT': 'Lis le français avec un accent haïtien et l\'anglais avec un accent britannique, à une vitesse de 0.9. Adopte un ton vivant et expressif, comme pour raconter une histoire.',

    // ── 葡萄牙文 ──
    'pt_PT': 'Lê o português com sotaque de Portugal e o inglês com sotaque britânico, à velocidade de 0.9. Usa um tom animado e expressivo, como quem conta uma história.',
    'pt_BR': 'Leia o português com sotaque brasileiro e o inglês com sotaque britânico, na velocidade de 0.9. Use um tom animado e expressivo, como quem conta uma história.',

    // ── 其他語言 ──
    'ja_JP': '日本語は自然な日本のアクセントで、英語はイギリス英語のアクセントで、速度0.9で読み上げてください。読み聞かせのように、いきいきとした楽しい語り口でお願いします。',
    'ko_KR': '한국어는 자연스러운 한국어 억양으로, 영어는 영국식 억양으로 0.9배속으로 읽어 주세요. 동화를 들려주듯 생동감 있고 재미있는 어조로 읽어 주세요.',
    'id_ID': 'Baca bahasa Indonesia dengan logat Indonesia yang alami dan bahasa Inggris dengan aksen Inggris Britania pada kecepatan 0.9. Gunakan nada yang ceria dan ekspresif seperti sedang mendongeng.',
    'vi_VN': 'Đọc tiếng Việt bằng giọng Việt Nam tự nhiên và tiếng Anh bằng giọng Anh-Anh, với tốc độ 0.9. Hãy dùng giọng điệu sinh động, truyền cảm như đang kể chuyện.',
    'th_TH': 'อ่านภาษาไทยด้วยสำเนียงไทยที่เป็นธรรมชาติ และภาษาอังกฤษด้วยสำเนียงอังกฤษ ที่ความเร็ว 0.9 ใช้น้ำเสียงที่สดใส มีชีวิตชีวา เหมือนกำลังเล่านิทาน',
    'hi_IN': 'हिंदी को स्वाभाविक भारतीय लहजे में और अंग्रेज़ी को ब्रिटिश लहजे में 0.9 की गति से पढ़ें। कहानी सुनाने की तरह जीवंत और रोचक अंदाज़ में बोलें।',
    'bn_BD': 'বাংলাকে স্বাভাবিক বাংলাদেশি উচ্চারণে এবং ইংরেজিকে ব্রিটিশ উচ্চারণে 0.9 গতিতে পড়ুন। গল্প বলার মতো প্রাণবন্ত ও আনন্দময় ভঙ্গিতে পড়ুন।',
    'de_DE': 'Lies Deutsch mit natürlichem deutschem Akzent und Englisch mit britischem Akzent im Tempo 0.9. Sprich lebendig und ausdrucksstark, als würdest du eine Geschichte vorlesen.',
    'it_IT': 'Leggi l\'italiano con accento italiano naturale e l\'inglese con accento britannico a velocità 0.9. Usa un tono vivace ed espressivo, come quando si racconta una fiaba.',
    'ar_SA': 'اقرأ العربية بلهجة سعودية طبيعية والإنجليزية بلهجة بريطانية بسرعة 0.9. استخدم نبرة حيوية ومعبّرة كما لو كنت تروي قصة.',
    'sw_KE': 'Soma Kiswahili kwa lafudhi ya asili ya Kenya na Kiingereza kwa lafudhi ya Uingereza kwa kasi ya 0.9. Tumia sauti changamfu na yenye mvuto kama unavyosimulia hadithi.',
    'ht_HT': 'Li kreyòl ayisyen ak yon aksan ayisyen natirèl epi li angle ak yon aksan britanik nan vitès 0.9. Sèvi ak yon ton vivan ak ekspresif, tankou w ap rakonte yon istwa.',
  };

  static const Map<String, String> _languageDefaults = {
    'zh': '中文以台灣口音朗讀，英語以英國口音朗讀，語速為0.9。請用生動活潑、說故事的語氣朗讀。',
    'en': 'Read English with an American accent and Chinese with a Taiwanese accent at a speaking rate of 0.9. Use a lively, engaging storytelling tone.',
    'es': 'Lee el español con un acento natural y el inglés con acento británico a una velocidad de 0.9. Usa un tono animado y expresivo, como si contaras un cuento.',
    'fr': 'Lis le français avec un accent naturel et l\'anglais avec un accent britannique, à une vitesse de 0.9. Adopte un ton vivant et expressif, comme pour raconter une histoire.',
    'pt': 'Leia o português com sotaque natural e o inglês com sotaque britânico, na velocidade de 0.9. Use um tom animado e expressivo, como quem conta uma história.',
    'ja': '日本語は自然な日本のアクセントで、英語はイギリス英語のアクセントで、速度0.9で読み上げてください。読み聞かせのように、いきいきとした楽しい語り口でお願いします。',
    'ko': '한국어는 자연스러운 한국어 억양으로, 영어는 영국식 억양으로 0.9배속으로 읽어 주세요. 동화를 들려주듯 생동감 있고 재미있는 어조로 읽어 주세요.',
    'id': 'Baca bahasa Indonesia dengan logat Indonesia yang alami dan bahasa Inggris dengan aksen Inggris Britania pada kecepatan 0.9. Gunakan nada yang ceria dan ekspresif seperti sedang mendongeng.',
    'vi': 'Đọc tiếng Việt bằng giọng Việt Nam tự nhiên và tiếng Anh bằng giọng Anh-Anh, với tốc độ 0.9. Hãy dùng giọng điệu sinh động, truyền cảm như đang kể chuyện.',
    'th': 'อ่านภาษาไทยด้วยสำเนียงไทยที่เป็นธรรมชาติ และภาษาอังกฤษด้วยสำเนียงอังกฤษ ที่ความเร็ว 0.9 ใช้น้ำเสียงที่สดใส มีชีวิตชีวา เหมือนกำลังเล่านิทาน',
    'hi': 'हिंदी को स्वाभाविक भारतीय लहजे में और अंग्रेज़ी को ब्रिटिश लहजे में 0.9 की गति से पढ़ें। कहानी सुनाने की तरह जीवंत और रोचक अंदाज़ में बोलें।',
    'bn': 'বাংলাকে স্বাভাবিক বাংলাদেশি উচ্চারণে এবং ইংরেজিকে ব্রিটিশ উচ্চারণে 0.9 গতিতে পড়ুন। গল্প বলার মতো প্রাণবন্ত ও আনন্দময় ভঙ্গিতে পড়ুন।',
    'de': 'Lies Deutsch mit natürlichem deutschem Akzent und Englisch mit britischem Akzent im Tempo 0.9. Sprich lebendig und ausdrucksstark, als würdest du eine Geschichte vorlesen.',
    'it': 'Leggi l\'italiano con accento italiano naturale e l\'inglese con accento britannico a velocità 0.9. Usa un tono vivace ed espressivo, come quando si racconta una fiaba.',
    'ar': 'اقرأ العربية بنطق عربي فصيح وطبيعي والإنجليزية بلهجة بريطانية بسرعة 0.9. استخدم نبرة حيوية ومعبّرة كما لو كنت تروي قصة.',
    'sw': 'Soma Kiswahili kwa lafudhi ya asili na Kiingereza kwa lafudhi ya Uingereza kwa kasi ya 0.9. Tumia sauti changamfu na yenye mvuto kama unavyosimulia hadithi.',
    'ht': 'Li kreyòl ayisyen ak yon aksan ayisyen natirèl epi li angle ak yon aksan britanik nan vitès 0.9. Sèvi ak yon ton vivan ak ekspresif, tankou w ap rakonte yon istwa.',
  };

  /// 依 UI 與平台語系產生預設 TTS Prompt（純函式，不隱式讀取全域 PlatformDispatcher）：
  /// 1. 特例：系統為 ht（海地克里奧爾語）且 UI 原生退回 en 時，回傳 ht_HT 預設
  /// 2. 完整 languageCode_countryCode（UI 缺國碼時僅借用同語系的 platformLocale 國碼）
  /// 3. 純 languageCode 預設
  /// 4. 英文最終保底
  static String getDefaultPrompt(Locale locale, {Locale? platformLocale}) {
    final lang = locale.languageCode.toLowerCase();
    final platformLang = platformLocale?.languageCode.toLowerCase();

    if (platformLang == 'ht' && lang == 'en') {
      return _regionalPrompts['ht_HT']!;
    }

    String country = (locale.countryCode ?? '').toUpperCase();
    if (country.isEmpty && platformLocale != null && platformLang == lang) {
      country = (platformLocale.countryCode ?? '').toUpperCase();
    }

    if (country.isNotEmpty) {
      final regional = _regionalPrompts['${lang}_$country'];
      if (regional != null) return regional;
    }

    return _languageDefaults[lang] ?? _languageDefaults['en']!;
  }

  /// 統一畫面端取得預設 Prompt 的入口，避免各畫面傳參邏輯漂移
  static String getDefaultPromptForContext(BuildContext context) {
    return getDefaultPrompt(
      Localizations.localeOf(context),
      platformLocale: WidgetsBinding.instance.platformDispatcher.locale,
    );
  }
}
