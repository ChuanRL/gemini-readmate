import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/prompt_generator.dart';

void main() {
  const forbiddenChildFilterTerms = [
    '6歲',
    '6岁',
    'under 6',
    'menores de 6',
    'moins de 6',
    'menores de 6 anos',
    '6歳',
    '6세',
    'di bawah 6',
    'dưới 6',
    'ต่ำกว่า 6',
    '6 वर्ष',
    '৬ বছর',
    '6 Jahren',
    '6 anni',
    'السادسة',
    'miaka 6',
    '6 zan',
  ];

  void expectCleanStoryPrompt(String prompt, {required String reason}) {
    expect(prompt, contains('0.9'), reason: '$reason should include rate 0.9');
    for (final term in forbiddenChildFilterTerms) {
      expect(
        prompt.toLowerCase(),
        isNot(contains(term.toLowerCase())),
        reason: '$reason must not contain "$term"',
      );
    }
  }

  group('DynamicPromptService.getDefaultPrompt', () {
    test('maps every language-only locale to its own native prompt (never Taiwanese fallback)', () {
      final expectedMarkers = <String, String>{
        'zh': '台灣口音',
        'en': 'an American accent',
        'es': 'cuento',
        'fr': 'histoire',
        'pt': 'história',
        'ja': '読み聞かせ',
        'ko': '동화를 들려주듯',
        'id': 'mendongeng',
        'vi': 'kể chuyện',
        'th': 'เล่านิทาน',
        'hi': 'कहानी सुनाने',
        'bn': 'গল্প বলার',
        'de': 'Geschichte vorlesen',
        'it': 'fiaba',
        'ar': 'تروي قصة',
        'sw': 'unavyosimulia hadithi',
        'ht': 'rakonte yon istwa',
      };

      expectedMarkers.forEach((lang, marker) {
        final prompt = DynamicPromptService.getDefaultPrompt(Locale(lang));
        expect(prompt, contains(marker), reason: 'Locale($lang) mismatch');
        if (lang != 'zh') {
          expect(prompt, isNot(contains('台灣口音')), reason: 'Locale($lang) fell back to zh_TW');
        }
        expectCleanStoryPrompt(prompt, reason: 'Locale($lang)');
      });
    });

    test('maps regional locales to accurate local accents including zh_HK Cantonese and England accent', () {
      final regionalMarkers = <(String, String, String)>[
        ('zh', 'TW', '台灣口音'),
        ('zh', 'TW', '英格蘭口音'),
        ('zh', 'HK', '香港粵語（廣東話）'),
        ('zh', 'HK', '英格蘭口音'),
        ('zh', 'CN', '中国大陆普通话'),
        ('zh', 'CN', '英格兰口音'),
        ('zh', 'MY', '马来西亚华语口音'),
        ('zh', 'MY', '英格兰口音'),
        ('en', 'GB', 'an England accent'),
        ('en', 'US', 'an American accent'),
        ('en', 'CA', 'a Canadian accent'),
        ('en', 'AU', 'an Australian accent'),
        ('en', 'IN', 'an Indian accent'),
        ('es', 'ES', 'acento de España'),
        ('es', 'ES', 'acento de Inglaterra'),
        ('es', 'MX', 'acento mexicano'),
        ('es', 'GT', 'acento guatemalteco'),
        ('es', 'PY', 'acento paraguayo'),
        ('fr', 'FR', 'accent de France'),
        ('fr', 'FR', 'accent d\'Angleterre'),
        ('fr', 'CA', 'accent canadien-français'),
        ('fr', 'HT', 'accent haïtien'),
        ('pt', 'PT', 'sotaque de Portugal'),
        ('pt', 'PT', 'sotaque da Inglaterra'),
        ('pt', 'BR', 'sotaque brasileiro'),
        ('ja', 'JP', 'イングランド英語のアクセント'),
        ('ko', 'KR', '잉글랜드식 억양'),
        ('ar', 'SA', 'بلهجة سعودية طبيعية'),
        ('ar', 'SA', 'بلهجة إنجلترا'),
        ('id', 'ID', 'aksen bahasa Inggris dari England'),
        ('vi', 'VN', 'giọng Anh (England)'),
        ('th', 'TH', 'สำเนียงอังกฤษ (England)'),
        ('hi', 'IN', 'इंग्लैंड के लहजे'),
        ('bn', 'BD', 'ইংল্যান্ডের উচ্চারণে'),
        ('de', 'DE', 'einem Akzent aus England'),
        ('it', 'IT', 'accento dell\'Inghilterra'),
        ('sw', 'KE', 'lafudhi ya asili ya Kenya'),
        ('sw', 'KE', 'lafudhi ya Uingereza (England)'),
        ('ht', 'HT', 'kreyòl ayisyen'),
        ('ht', 'HT', 'aksan Angletè'),
      ];

      for (final (lang, country, marker) in regionalMarkers) {
        final prompt = DynamicPromptService.getDefaultPrompt(Locale(lang, country));
        expect(prompt, contains(marker), reason: '${lang}_$country mismatch');
        expectCleanStoryPrompt(prompt, reason: '${lang}_$country');
      }

      expect(
        DynamicPromptService.getDefaultPrompt(const Locale('zh', 'TW')),
        isNot(contains('台灣傳統口音')),
      );
      expect(
        DynamicPromptService.getDefaultPrompt(const Locale('sw', 'KE')),
        contains('unavyosimulia hadithi'),
      );
    });

    test('inherits countryCode from platformLocale only when languageCode matches', () {
      expect(
        DynamicPromptService.getDefaultPrompt(
          const Locale('es'),
          platformLocale: const Locale('es', 'MX'),
        ),
        contains('acento mexicano'),
      );
      expect(
        DynamicPromptService.getDefaultPrompt(
          const Locale('zh'),
          platformLocale: const Locale('zh', 'MY'),
        ),
        contains('马来西亚华语口音'),
      );
      expect(
        DynamicPromptService.getDefaultPrompt(
          const Locale('es'),
          platformLocale: const Locale('en', 'GB'),
        ),
        contains('acento natural'),
      );
    });

    test('uses ht_HT prompt when OS is Haitian Creole and UI falls back to en', () {
      expect(
        DynamicPromptService.getDefaultPrompt(
          const Locale('en'),
          platformLocale: const Locale('ht', 'HT'),
        ),
        contains('kreyòl ayisyen'),
      );
      // 若家長透過 Per-App Language 明確改為 fr，仍尊重 UI 選擇
      expect(
        DynamicPromptService.getDefaultPrompt(
          const Locale('fr'),
          platformLocale: const Locale('ht', 'HT'),
        ),
        contains('accent naturel'),
      );
    });
  });
}
