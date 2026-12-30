import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/2_crop/crop_service.dart';
import 'package:gemini_readmate/services/3_ocr/ocr_service.dart';

void main() {
  group('OcrService.extractCleanText', () {
    test('joins multiple non-thought text parts and filters thought parts', () {
      final data = {
        'candidates': [
          {
            'finishReason': 'STOP',
            'content': {
              'parts': [
                {'text': 'internal thinking...', 'thought': true},
                {'text': '第一段'},
                {'text': '第二段。'},
              ],
            },
          },
        ],
      };

      final res = OcrService.extractCleanText(data);
      expect(res.text, '第一段第二段。');
      expect(res.finishReason, 'STOP');
      expect(res.partsCount, 3);
    });
  });

  group('OcrService.hasRepetitionLoop', () {
    test('detects consecutive clause loop, alternating non-adjacent loop, and MAX_TOKENS tail loop', () {
      expect(
        OcrService.hasRepetitionLoop('小兔子走進森林裡。小兔子走進森林裡。小兔子走進森林裡。'),
        isTrue,
      );

      const alternating =
          '電流從正極流到負極形成完整迴路。'
          '測量結果顯示數值非常穩定正常。'
          '電流從正極流到負極形成完整迴路。'
          '測量結果顯示數值非常穩定正常。'
          '電流從正極流到負極形成完整迴路。'
          '測量結果顯示數值非常穩定正常。'
          '電流從正極流到負極形成完整迴路。'
          '測量結果顯示數值非常穩定正常。'
          '電流從正極流到負極形成完整迴路。'
          '測量結果顯示數值非常穩定正常。';
      expect(OcrService.hasRepetitionLoop(alternating), isTrue);

      expect(
        OcrService.hasRepetitionLoop(
          '開頭正常內容。這裡開始卡住重複循環。這裡開始卡住重複循環。',
          finishReason: 'MAX_TOKENS',
        ),
        isTrue,
      );
    });

    test('does not flag children onomatopoeia, short rhymes, or normal prose', () {
      expect(OcrService.hasRepetitionLoop('嗡嗡嗡……蜜蜂飛過來了！'), isFalse);
      expect(OcrService.hasRepetitionLoop('嘶嘶嘶──小蛇慢慢爬過草地。'), isFalse);
      expect(OcrService.hasRepetitionLoop('噗通噗通跳，心裡真開心。'), isFalse);
      expect(OcrService.hasRepetitionLoop('啦啦啦啦啦啦，大家一起唱歌。'), isFalse);
      expect(
        OcrService.hasRepetitionLoop('一隻小鴨、兩隻小鴨、三隻小鴨、四隻小鴨，大家都回家睡覺了。'),
        isFalse,
      );
      expect(
        OcrService.hasRepetitionLoop(
          '今天天氣晴朗，小樹懶陪著朋友一起打開故事書，安靜地享受美好的閱讀時光。',
        ),
        isFalse,
      );
    });
  });

  group('OcrService.sanitizeOcrText', () {
    test('converts inline LaTeX physics/math spans to readable plain text', () {
      expect(
        OcrService.sanitizeOcrText(r'建議電流為 $100\sim150\ \mu\text{A}$ 左右。'),
        '建議電流為 100~150 μA 左右。',
      );
      expect(
        OcrService.sanitizeOcrText(r'粒徑約 $\mu\text{m}$，溫度 $25^{\circ}\text{C}$。'),
        '粒徑約 μm，溫度 25°C。',
      );
      expect(
        OcrService.sanitizeOcrText(r'誤差範圍 $3\times10\ \pm\ 0.5\%$。'),
        '誤差範圍 3×10 ± 0.5%。',
      );
      expect(
        OcrService.sanitizeOcrText(r'關係式 \(\alpha + \beta \leq \gamma\)。'),
        '關係式 α + β ≤ γ。',
      );
    });

    test('preserves currency values untouched', () {
      expect(OcrService.sanitizeOcrText('Price is \$50.'), 'Price is \$50.');
      expect(
        OcrService.sanitizeOcrText('Price is \$50 or \$100 today.'),
        'Price is \$50 or \$100 today.',
      );
      expect(
        OcrService.sanitizeOcrText('總共花費 \$100～\$200 元。'),
        '總共花費 \$100～\$200 元。',
      );
      expect(
        OcrService.sanitizeOcrText('Discount \$19.99 USD'),
        'Discount \$19.99 USD',
      );
    });

    test('strips Markdown bold/headings and Zhuyin/tone annotations while keeping currency, LaTeX conversion and other scripts intact', () {
      expect(
        OcrService.sanitizeOcrText('### 標題\n**(三)加熱燈絲**\n價格 \$50，電流 \$100\\sim150\\ \\mu\\text{A}\$。'),
        '標題\n(三)加熱燈絲\n價格 \$50，電流 100~150 μA。',
      );
      expect(
        OcrService.sanitizeOcrText('!怪ㄨㄞˋ物ㄨˋ來ㄌㄞˊ了ㄌㄜ˙，好˙！'),
        '!怪物來了，好！',
      );
      expect(
        OcrService.sanitizeOcrText('Café, naïve, über, español — مرحبا بالعالم!'),
        'Café, naïve, über, español — مرحبا بالعالم!',
      );
    });
  });

  group('Round 4 edge-sliver & page-number noise filters', () {
    test('CropService.filterEdgeSliverBoxes removes extreme narrow margin strip without hurting tilted spreads or bottom text', () {
      final boxes = <List<int>>[
        [282, 0, 632, 65], // 左緣窄條殘框（width=65, height=350 >= 2.5*65）
        [120, 140, 880, 910], // 主內文大框
        [890, 150, 995, 920], // 底部正常未完句（width=770，不應誤刪）
      ];
      final filtered = CropService.filterEdgeSliverBoxes(boxes);
      expect(filtered, hasLength(2));
      expect(filtered, isNot(contains(boxes[0])));
      expect(filtered, contains(boxes[2]));

      // 單框絕不刪除
      expect(CropService.filterEdgeSliverBoxes([boxes[0]]), hasLength(1));
    });

    test('OcrService.isPageNumberNoise identifies single page numbers and TOC digit residue rows', () {
      expect(OcrService.isPageNumberNoise('47'), isTrue);
      expect(OcrService.isPageNumberNoise('- 12 -'), isTrue);
      expect(OcrService.isPageNumberNoise('第 15 頁'), isTrue);
      expect(OcrService.isPageNumberNoise('111 114 117 120 123 126 28'), isTrue);
      expect(OcrService.isPageNumberNoise('陽光灑在森林裡'), isFalse);
      expect(OcrService.isPageNumberNoise('今天溫度 25°C 很舒服。'), isFalse);
    });
  });
}
