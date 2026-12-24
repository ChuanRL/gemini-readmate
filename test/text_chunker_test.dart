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

    test('fast start triggers at > 8 sentences or > 260 chars, and 50% tail merges within 45 sentences & 680 chars', () {
      final chunker = TextChunker();
      // 9 句共 90 字（<= 260 字，但 > 8 句）→ 確定非短頁，立即搶先切出 5 句首塊
      final nineShort = List.generate(9, (i) => '第${i + 1}句簡短故事內容。').join('');
      expect(nineShort.length, lessThanOrEqualTo(260));

      final early = chunker.addBlocks([{'text': nineShort}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(5));

      // 剩餘 4 句 + 新增 41 句 = 45 句（剛好達 30 * 1.5 = 45 句 50% 尾巴合併上限，<= 680 字）
      final moreSentences = List.generate(41, (i) => '續${i + 1}句很短的內容。').join('');
      final rest = chunker.addBlocks([{'text': moreSentences}], isLast: true);
      expect(rest, hasLength(1));
      expect(rest.first.sentences, hasLength(45));
      expect(rest.first.text.length, lessThanOrEqualTo(680));
      expect(chunker.emittedCount, 2);
    });

    test('fast start triggers at > 260 chars even with <= 8 sentences, and > 680 chars splits safely at 600 chars', () {
      final chunker = TextChunker();
      final longTwo = '${'甲' * 140}。${'乙' * 140}。';
      expect(longTwo.length, greaterThan(260));

      final early = chunker.addBlocks([{'text': longTwo}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(1));

      final hugeTail = List.generate(35, (i) => '超長尾段第${i + 1}句描述著遙遠國度裡各種不可思議的奇妙冒險旅程。').join('');
      expect(hugeTail.length, greaterThan(680));
      final tailChunks = chunker.addBlocks([{'text': hugeTail}], isLast: true);
      expect(tailChunks.length, greaterThanOrEqualTo(2));
      for (final c in tailChunks) {
        expect(c.text.length, lessThanOrEqualTo(600));
      }
    });

    test('tier [5, 30, 90] merges 30 + 15 tail sentences into 1 chunk when within 680 chars', () {
      final chunker = TextChunker();
      final firstFive = List.generate(5, (i) => '開頭第${i + 1}句內容豐富且長度超過一般短句，讓人聽得很投入喔。').join('');
      final filler = List.generate(4, (i) => '補齊句子${i + 1}。').join('');
      // 讓首塊先行切出（共 9 句）
      final early = chunker.addBlocks([{'text': '$firstFive$filler'}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(5));

      // 第 2 階目標 30 句，再補 26 句共 30 句未滿 550 字 → 串流中達 30 句即切出第 2 塊
      final mid = List.generate(26, (i) => '中段${i + 1}句。').join('');
      final midOut = chunker.addBlocks([{'text': mid}], isLast: false);
      expect(midOut, hasLength(1));
      expect(midOut.first.sentences, hasLength(30));

      // 第 3 階目標 90 句，尾巴 15 句 <= 135 且 <= 680 字 → 合併為最後 1 塊
      final tail = List.generate(15, (i) => '尾段${i + 1}句。').join('');
      final tailOut = chunker.addBlocks([{'text': tail}], isLast: true);
      expect(tailOut, hasLength(1));
      expect(tailOut.first.sentences, hasLength(15));
      expect(chunker.emittedCount, 3);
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
