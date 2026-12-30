import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/4_tts/text_chunker.dart';

void main() {
  group('TextChunker.normalizeNewlines', () {
    test('restores English hyphenated line breaks and avoids spaces inside CJK line wraps', () {
      expect(
        TextChunker.normalizeNewlines('The beam cur-\nrent stays stable.'),
        'The beam current stays stable.',
      );
      expect(
        TextChunker.normalizeNewlines('過低則無\n法得到正確讀數。'),
        '過低則無法得到正確讀數。',
      );
      expect(
        TextChunker.normalizeNewlines('hello\nworld'),
        'hello world',
      );
    });

    test('separates standalone headings without misclassifying decimals or wrapped prose', () {
      expect(
        TextChunker.normalizeNewlines('一、前言\n放射顯像術是現代醫學的重要工具。'),
        '一、前言\n\n放射顯像術是現代醫學的重要工具。',
      );
      expect(
        TextChunker.normalizeNewlines('大獅子和小蚊子\n一隻小蚊子，看見大獅子長得又肥又壯，心裡想著要去吸血。'),
        '大獅子和小蚊子\n\n一隻小蚊子，看見大獅子長得又肥又壯，心裡想著要去吸血。',
      );
      expect(
        TextChunker.normalizeNewlines('實驗說明如下\n6.14 實驗數據顯示結果穩定。'),
        '實驗說明如下6.14 實驗數據顯示結果穩定。',
      );
      expect(
        TextChunker.normalizeNewlines('實驗說明如下\n6.14 實驗數據顯示結果相當穩定且再現性極高，符合預期標準。'),
        '實驗說明如下6.14 實驗數據顯示結果相當穩定且再現性極高，符合預期標準。',
      );
      expect(
        TextChunker.normalizeNewlines('小明走進森林，\n看見一隻會說話的大熊。'),
        '小明走進森林，看見一隻會說話的大熊。',
      );
      expect(
        TextChunker.normalizeNewlines('Short line\nAnother tiny line.'),
        'Short line Another tiny line.',
      );
      expect(
        TextChunker.normalizeNewlines('前段文字。\n（二）第二節\n第二節正文說明內容相當完整。'),
        '前段文字。\n\n（二）第二節\n\n第二節正文說明內容相當完整。',
      );
      expect(
        TextChunker.normalizeNewlines('前段文字。\n（二）第二節\n\n第二節正文說明內容相當完整。'),
        '前段文字。\n\n（二）第二節\n\n第二節正文說明內容相當完整。',
      );
    });
  });

  group('TextChunker sentence splitting & carry-over', () {
    test('protects decimals, ellipses, and attaches closing quotes to preceding sentence', () {
      final chunker = TextChunker();
      final chunks = chunker.addBlocks([
        {'text': '數值為 6.14 與 0.9……她笑著說：「快走吧！」接著就出發了。'},
      ], isLast: true);

      expect(chunks, hasLength(1));
      expect(chunks.first.sentences, [
        '數值為 6.14 與 0.9……她笑著說：「快走吧！」',
        '接著就出發了。',
      ]);
      expect(chunks.first.text, '數值為 6.14 與 0.9……她笑著說：「快走吧！」接著就出發了。');
    });

    test('carries over unfinished fragment across OCR chunks without extra CJK space', () {
      final chunker = TextChunker();
      final first = chunker.addBlocks([
        {'text': '獅子撲了幾下，都被'},
      ], isLast: false);
      expect(first, isEmpty);

      final second = chunker.addBlocks([
        {'text': '蚊子輕易躲開。'},
      ], isLast: true);
      expect(second, hasLength(1));
      expect(second.first.sentences, ['獅子撲了幾下，都被蚊子輕易躲開。']);
    });

    test('joins Latin carry-over fragments with a single space', () {
      final chunker = TextChunker();
      expect(
        chunker.addBlocks([{'text': 'The little sloth'}], isLast: false),
        isEmpty,
      );
      final done = chunker.addBlocks([{'text': 'climbed slowly.'}], isLast: true);
      expect(done, hasLength(1));
      expect(done.first.sentences, ['The little sloth climbed slowly.']);
    });

    test('repeated isLast:true call after completion is a safe no-op', () {
      final chunker = TextChunker();
      final first = chunker.addBlocks([{'text': '第一句。第二句。'}], isLast: true);
      expect(first, hasLength(1));
      expect(chunker.addBlocks([], isLast: true), isEmpty);
    });
  });

  group('TextChunker dynamic chunking policy', () {
    test('short page <= 8 sentences & <= 260 chars emits exactly 1 chunk on isLast:true', () {
      final chunker = TextChunker();
      final shortStory = List.generate(6, (i) => '這是第${i + 1}句簡短的話。').join('');
      expect(shortStory.length, lessThanOrEqualTo(260));

      final chunks = chunker.addBlocks([{'text': shortStory}], isLast: true);
      expect(chunks, hasLength(1));
      expect(chunks.first.sentences, hasLength(6));
    });

    test('4-box short page (sample2: 8 sentences, 182 chars) does not split even when box 4 arrives with isLast:false', () {
      final chunker = TextChunker();
      // 模擬 4 框逐步抵達（總長精確 182 字、剛好 8 句；最後一框仍以 isLast:false 抵達）
      const b1 = '馬兒不死心，牠決定再試一次，於是又伸長脖子，拉開嗓門用力的叫了起來。'; // 34 字, 1 句
      const b2 = '「嘶嘶嘶──」好恐怖的聲音呀！怪物來了，趕快逃命吧！兔子一家人正在草叢裡吃早餐，嚇得連滾帶爬地逃走。'; // 50 字, 3 句
      const b3 = '馬兒歎口氣說：哎！連溫馴的兔子聽了都害怕，我的聲音一定非常難聽死了。'; // 34 字, 2 句
      const b4 = '牠愈想愈傷心，就跳出木頭圍欄，向寬廣的野外快速奔跑過去。牠希望能永遠離開這座安靜牧場，安靜而且沒人聽見聲音的遠方到深山裡躲起來。'; // 64 字, 2 句 (總長 182 字)
      final totalLen = b1.length + b2.length + b3.length + b4.length;
      expect(totalLen, 182);

      expect(chunker.addBlocks([{'text': b1}], isLast: false), isEmpty);
      expect(chunker.addBlocks([{'text': b2}], isLast: false), isEmpty);
      expect(chunker.addBlocks([{'text': b3}], isLast: false), isEmpty);
      expect(chunker.addBlocks([{'text': b4}], isLast: false), isEmpty);

      final done = chunker.addBlocks([], isLast: true);
      expect(done, hasLength(1));
      expect(done.first.sentences, hasLength(8));
      expect(done.first.text.length, 182);
      expect(chunker.emittedCount, 1);
    });

    test('fast start triggers at > 10 sentences or > 300 chars, and 50% tail merges within 75 sentences & 1250 chars', () {
      final chunker = TextChunker();
      // 11 句共 110 字（<= 300 字，但 > 10 句）→ 確定非短頁，立即搶先切出 5 句首塊
      final elevenShort = List.generate(11, (i) => '第${i + 1}句簡短故事內容。').join('');
      expect(elevenShort.length, lessThanOrEqualTo(300));

      final early = chunker.addBlocks([{'text': elevenShort}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(5));

      // 剩餘 6 句 + 新增 69 句 = 75 句（剛好達 50 * 1.5 = 75 句 50% 尾巴合併上限，<= 1250 字）
      final moreSentences = List.generate(69, (i) => '續${i + 1}句很短的內容。').join('');
      final rest = chunker.addBlocks([{'text': moreSentences}], isLast: true);
      expect(rest, hasLength(1));
      expect(rest.first.sentences, hasLength(75));
      expect(rest.first.text.length, lessThanOrEqualTo(1250));
      expect(chunker.emittedCount, 2);
    });

    test('fast start triggers at > 300 chars even with <= 10 sentences, keeps non-final <= 1000 and absorbs final tail <= 1250', () {
      final chunker = TextChunker();
      final longTwo = '${'甲' * 160}。${'乙' * 160}。';
      expect(longTwo.length, greaterThan(300));

      final early = chunker.addBlocks([{'text': longTwo}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(1));

      final hugeTail = List.generate(50, (i) => '超長尾段第${i + 1}句描述著遙遠國度裡各種不可思議的奇妙冒險旅程。').join('');
      expect(hugeTail.length, greaterThan(1250));
      final tailChunks = chunker.addBlocks([{'text': hugeTail}], isLast: true);
      expect(tailChunks.length, greaterThanOrEqualTo(2));
      for (int i = 0; i < tailChunks.length - 1; i++) {
        expect(tailChunks[i].text.length, lessThanOrEqualTo(1000));
      }
      expect(tailChunks.last.text.length, lessThanOrEqualTo(1250));
    });

    test('tier [5, 50, 100] merges 50 + 25 tail sentences into 1 chunk when within 1250 chars', () {
      final chunker = TextChunker();
      final firstFive = List.generate(5, (i) => '開頭第${i + 1}句內容豐富且長度超過一般短句，讓人聽得很投入喔。').join('');
      final filler = List.generate(6, (i) => '補齊句子${i + 1}。').join('');
      // 讓首塊先行切出（共 11 句 > 10）
      final early = chunker.addBlocks([{'text': '$firstFive$filler'}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(5));

      // 第 2 階目標 50 句，再補 44 句共 50 句未滿 1300 字 → 串流中達 50 句即切出第 2 塊
      final mid = List.generate(44, (i) => '中段${i + 1}句。').join('');
      final midOut = chunker.addBlocks([{'text': mid}], isLast: false);
      expect(midOut, hasLength(1));
      expect(midOut.first.sentences, hasLength(50));

      // 第 3 階目標 100 句，尾巴 25 句 <= 150 且 <= 1250 字 → 合併為最後 1 塊
      final tail = List.generate(25, (i) => '尾段${i + 1}句。').join('');
      final tailOut = chunker.addBlocks([{'text': tail}], isLast: true);
      expect(tailOut, hasLength(1));
      expect(tailOut.first.sentences, hasLength(25));
      expect(chunker.emittedCount, 3);
    });

    test('short page <= 10 sentences & <= 300 chars stays 1 chunk even at isLast:false', () {
      final chunker = TextChunker();
      final tenSentences = List.generate(10, (i) => '第${i + 1}句短文。').join('');
      expect(tenSentences.length, lessThanOrEqualTo(300));

      expect(chunker.addBlocks([{'text': tenSentences}], isLast: false), isEmpty);
      final done = chunker.addBlocks([], isLast: true);
      expect(done, hasLength(1));
      expect(done.first.sentences, hasLength(10));
    });

    test('794-char textbook with heading emits exactly 2 chunks and adds pause punctuation only in TTS text', () {
      final chunker = TextChunker();
      // Box 1（350 字含獨立標題）+ Box 2（444 字）= 794 字；Chunk 1 切出後餘 654 字（550 <= 654 <= 680 < 720）不應再拆成 3 塊
      final box1Body =
          '放射顯像術是臨床診斷非常重要且歷史悠久的基礎醫學影像檢查技術之一。' // 33
          '早期設備需要較高劑量才能得到足夠對比度，現代數位偵測器已大幅降低曝露風險。' // 37
          '操作人員必須熟悉管電壓與管電流設定，才能兼顧病患安全與診斷品質。' // 32
          '在拍攝前應確認防護裝備穿戴妥當，並向受檢者清楚說明配合呼吸的步驟。' // 33
          '若受檢者於曝光期間產生輕微移動，影像邊緣便可能出現模糊而影響醫師判讀。'; // 35 -> +4+1=175
      final box1Tail = '甲' * 174;
      final box1 = '一、前言\n$box1Body$box1Tail。'; // 4 + 1 + 170 + 174 + 1 = 350
      final box2 = '${'乙' * 443}。'; // 444 -> 總長 794 字
      expect(box1.length + box2.length, 794);

      final out1 = chunker.addBlocks([{'text': box1}], isLast: false);
      expect(out1, hasLength(1));
      expect(out1.first.sentences.first, '一、前言');
      expect(out1.first.paragraphBreakAfterIndices, contains(0));
      expect(out1.first.text, startsWith('一、前言。\n\n放射顯像術'));
      expect(out1.first.sentences.first, isNot(endsWith('。')));

      // Box 2 抵達時剩餘 654 字（< midStreamFlushMinChars 720，但若維持舊版 550 門檻會誤拆 3 塊）必須等待 isLast:true
      expect(chunker.addBlocks([{'text': box2}], isLast: false), isEmpty);
      final out2 = chunker.addBlocks([], isLast: true);
      expect(out2, hasLength(1));
      expect(chunker.emittedCount, 2);
    });

    test('heading punctuation guard skips closing brackets and avoids cross-paragraph closer attachment', () {
      final chunker = TextChunker();
      final chunks = chunker.addBlocks([
        {'text': '「前言。」\n\n」內文開始。'},
      ], isLast: true);

      expect(chunks, hasLength(1));
      expect(chunks.first.sentences, ['「前言。」', '」內文開始。']);
      expect(chunks.first.text, '「前言。」\n\n」內文開始。');
      expect(chunks.first.text, isNot(contains('。」。')));

      final titleChunker = TextChunker();
      final titleChunks = titleChunker.addBlocks([
        {'block_type': 'TITLE', 'text': '第一章'},
        {'text': '」不會黏到標題尾端。'},
      ], isLast: true);
      expect(titleChunks.first.sentences.first, '第一章');
      expect(titleChunks.first.sentences[1], '」不會黏到標題尾端。');
      expect(titleChunks.first.text, '第一章。\n\n」不會黏到標題尾端。');
    });

    test('ChunkingMode.maxBatch protects short single batch, scales 25/450 -> 65/1200, and avoids orphan trailing headings', () {
      // 1. 短文 <= 45 句且 <= 720 加權單位整包 1 塊省 RPD
      final shortBatch = TextChunker();
      final fortyTwo = List.generate(42, (i) => '短句${i + 1}內容很簡潔。').join('');
      expect(TextChunker.weightedSpeechLength(fortyTwo), lessThanOrEqualTo(720.0));
      final absorbed = shortBatch.addBlocks(
        [{'text': fortyTwo}],
        isLast: true,
        mode: ChunkingMode.maxBatch,
      );
      expect(absorbed, hasLength(1));
      expect(absorbed.first.sentences, hasLength(42));

      // 2. 長文超過 45 句 → 首塊 25 句 / 450 加權，第 2+ 塊上限 65 句 / 1200 加權
      final longBatch = TextChunker();
      final twenty = List.generate(20, (i) => '前段第${i + 1}句。').join('');
      expect(
        longBatch.addBlocks([{'text': twenty}], isLast: false, mode: ChunkingMode.maxBatch),
        isEmpty,
      );
      final fiveMore = List.generate(5, (i) => '補${i + 1}句。').join('');
      final first25 = longBatch.addBlocks(
        [{'text': fiveMore}],
        isLast: false,
        mode: ChunkingMode.maxBatch,
      );
      expect(first25, hasLength(1));
      expect(first25.first.sentences, hasLength(25));

      final rest100 = List.generate(100, (i) => '長文第${i + 1}句。').join('');
      final nextOut = longBatch.addBlocks(
        [{'text': rest100}],
        isLast: true,
        mode: ChunkingMode.maxBatch,
      );
      expect(nextOut, hasLength(2));
      expect(nextOut[0].sentences, hasLength(65));
      expect(nextOut[1].sentences, hasLength(35));

      // 3. 超過 1200 加權單位單句不死循環
      final hugeBatch = TextChunker();
      final oversized = '${'長' * 1300}。';
      expect(TextChunker.weightedSpeechLength(oversized), greaterThan(1200.0));
      final overOut = hugeBatch.addBlocks(
        [{'text': oversized}],
        isLast: true,
        mode: ChunkingMode.maxBatch,
      );
      expect(overOut, hasLength(1));
      expect(overOut.first.sentences, [oversized]);

      // 4. 精準孤兒標題防呆：非末塊最後一句為獨立短標題時退回交給下一塊開頭
      final orphanBatch = TextChunker();
      final beforeHeading = List.generate(24, (i) => '前文第${i + 1}句。').join('');
      final afterHeading = List.generate(25, (i) => '後文第${i + 1}句。').join('');
      final orphanOut = orphanBatch.addBlocks(
        [
          {'text': beforeHeading},
          {'block_type': 'TITLE', 'text': '二、重點說明'},
          {'text': afterHeading},
        ],
        isLast: true,
        mode: ChunkingMode.maxBatch,
      );
      expect(orphanOut, hasLength(2));
      expect(orphanOut[0].sentences, hasLength(24));
      expect(orphanOut[1].sentences.first, '二、重點說明');
    });

    test('does not loop infinitely when a single sentence exceeds 180 chars', () {
      final chunker = TextChunker();
      final longSentence = '${'長' * 220}。';
      final chunks = chunker.addBlocks([{'text': longSentence}], isLast: true);
      expect(chunks, hasLength(1));
      expect(chunks.first.sentences, [longSentence]);
    });
  });
}
