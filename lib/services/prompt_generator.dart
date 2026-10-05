import 'package:flutter/material.dart';

class DynamicPromptService {
  static String getDefaultPrompt(Locale locale) {
    final code = '${locale.languageCode}_${locale.countryCode ?? ''}';
    
    switch (code) {
      // ── 中文系 ──
      case 'zh_TW': return '中文以台灣傳統口音朗讀，英語則以英國口音朗讀。遇到6歲以下兒童不宜的不要朗讀，語速為0.9。';
      case 'zh_HK': return '中文以香港口音朗讀，英語則以英國口音朗讀。遇到6歲以下兒童不宜的不要朗讀，語速為0.9。';
      case 'zh_CN': return '中文以中国大陆口音朗读，英语则以英国口音朗读。遇到6岁以下儿童不宜的不要朗读，语速为0.9。';
      case 'zh_MY': return '中文以马来西亚口音朗读，英语则以英国口音朗读。遇到6岁以下儿童不宜的不要朗读，语速为0.9。';
      
      // ── 英文系 ──
      case 'en_GB': return 'Read English with a United Kingdom accent, and Chinese with a traditional Taiwan accent. Do not read content inappropriate for children under 6. Speech rate is 0.9.';
      case 'en_US': return 'Read English with a United States accent, and Chinese with a traditional Taiwan accent. Do not read content inappropriate for children under 6. Speech rate is 0.9.';
      case 'en_CA': return 'Read English with a Canada accent, and Chinese with a traditional Taiwan accent. Do not read content inappropriate for children under 6. Speech rate is 0.9.';
      case 'en_AU': return 'Read English with an Australia accent, and Chinese with a traditional Taiwan accent. Do not read content inappropriate for children under 6. Speech rate is 0.9.';
      case 'en_IN': return 'Read English with an India accent, and Chinese with a traditional Taiwan accent. Do not read content inappropriate for children under 6. Speech rate is 0.9.';

      // ── 西班牙文系 ──
      case 'es_ES': return 'Lee español con acento de España, y el inglés con acento británico. No leas contenido inapropiado para niños menores de 6 años. La velocidad de lectura es 0.9.';
      case 'es_MX': return 'Lee español con acento de México, y el inglés con acento británico. No leas contenido inapropiado para niños menores de 6 años. La velocidad de lectura es 0.9.';
      case 'es_GT': return 'Lee español con acento de Guatemala, y el inglés con acento británico. No leas contenido inapropiado para niños menores de 6 años. La velocidad de lectura es 0.9.';
      case 'es_PY': return 'Lee español con acento de Paraguay, y el inglés con acento británico. No leas contenido inapropiado para niños menores de 6 años. La velocidad de lectura es 0.9.';

      // ── 法文系 ──
      case 'fr_FR': return 'Lisez le français avec un accent de France, et l\'anglais avec un accent britannique. Ne lisez pas de contenu inapproprié pour les enfants de moins de 6 ans. La vitesse de lecture est de 0.9.';
      case 'fr_CA': return 'Lisez le français avec un accent du Canada, et l\'anglais avec un accent britannique. Ne lisez pas de contenu inapproprié pour les enfants de moins de 6 ans. La vitesse de lecture est de 0.9.';
      case 'fr_HT': return 'Lisez le français avec un accent d\'Haïti, et l\'anglais avec un accent britannique. Ne lisez pas de contenu inapproprié pour les enfants de moins de 6 ans. La vitesse de lecture est de 0.9.';

      // ── 葡萄牙文 ──
      case 'pt_PT': return 'Leia português com sotaque de Portugal e inglês com sotaque britânico. Não leia conteúdos inadequados para crianças menores de 6 anos. A velocidade de leitura é 0.9.';
      case 'pt_BR': return 'Leia português com sotaque do Brasil e inglês com sotaque britânico. Não leia conteúdos inadequados para crianças menores de 6 anos. A velocidade de leitura é 0.9.';

      // ── 其他語言 ──
      case 'ja_JP': return '日本語は日本のアクセントで、英語はイギリスのアクセントで読んでください。6歳未満の子供に不適切な内容は読まないでください。読み上げ速度は0.9です。';
      case 'ko_KR': return '한국어는 한국 억양으로, 영어는 영국 억양으로 읽어주세요. 6세 미만 어린이에게 부적절한 내용은 읽지 마세요. 읽기 속도는 0.9입니다.';
      case 'ar_SA': return 'اقرأ العربية بلهجة المملكة العربية السعودية، والإنجليزية بلهجة بريطانية. لا تقرأ المحتوى غير المناسب للأطفال دون سن السادسة. سرعة القراءة هي 0.9.';
      case 'th_TH': return 'อ่านภาษาไทยด้วยสำเนียงไทย และภาษาอังกฤษด้วยสำเนียงอังกฤษ ห้ามอ่านเนื้อหาที่ไม่เหมาะสมสำหรับเด็กอายุต่ำกว่า 6 ปี ความเร็วในการอ่านคือ 0.9';
      case 'vi_VN': return 'Đọc tiếng Việt với giọng Việt Nam và tiếng Anh với giọng Anh. Không đọc nội dung không phù hợp với trẻ em dưới 6 tuổi. Tốc độ đọc là 0.9.';
      case 'id_ID': return 'Baca bahasa Indonesia dengan aksen Indonesia, dan bahasa Inggris dengan aksen Inggris. Jangan baca konten yang tidak pantas untuk anak di bawah 6 tahun. Kecepatan membaca adalah 0.9.';
      case 'de_DE': return 'Lesen Sie Deutsch mit einem Akzent aus Deutschland und Englisch mit einem britischen Akzent. Lesen Sie keine Inhalte, die für Kinder unter 6 Jahren ungeeignet sind. Die Lesegeschwindigkeit beträgt 0.9.';
      case 'it_IT': return 'Leggi l\'italiano con accento italiano e l\'inglese con accento britannico. Non leggere contenuti inappropriati per bambini di età inferiore a 6 anni. La velocità di lettura è 0.9.';
      case 'hi_IN': return 'हिंदी को भारतीय लहजे में और अंग्रेजी को ब्रिटिश लहजे में पढ़ें। 6 वर्ष से कम उम्र के बच्चों के लिए अनुपयुक्त सामग्री न पढ़ें। पढ़ने की गति 0.9 है।';
      case 'bn_BD': return 'বাংলা বাংলাদেশের উচ্চারণে এবং ইংরেজি ব্রিটিশ উচ্চারণে পড়ুন। ৬ বছরের কম বয়সী শিশুদের জন্য অনুপযুক্ত বিষয়বস্তু পড়বেন না। পড়ার গতি 0.9।';
      case 'sw_KE': return 'Soma Kiswahili kwa lafudhi ya Kenya, na Kiingereza kwa lafudhi ya Uingereza. Usisome maudhui yasiyofaa kwa watoto walio chini ya miaka 6. Kasi ya kusoma ni 0.9.';
      case 'ht_HT': return 'Li kreyòl ayisyen ak aksan Ayiti, epi angle ak aksan britanik. Pa li kontni ki pa apwopriye pou timoun ki gen mwens pase 6 zan. Vitès lekti a se 0.9.';
      
      default:
        // 萬一抓不到，使用英文預設，以美國口音與傳統台灣中文
        if (locale.languageCode == 'en') {
          return 'Read English with a United States accent, and Chinese with a traditional Taiwan accent. Do not read content inappropriate for children under 6. Speech rate is 0.9.';
        }
        return '中文以台灣傳統口音朗讀，英語則以英國口音朗讀。遇到6歲以下兒童不宜的不要朗讀，語速為0.9。';
    }
  }
}
