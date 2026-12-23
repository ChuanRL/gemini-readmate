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
    test('short page <= 260 chars emits exactly 1 chunk on isLast:true', () {
      final chunker = TextChunker();
      final shortStory = List.generate(6, (i) => '這是第${i + 1}句簡短的話。').join('');
      expect(shortStory.length, lessThanOrEqualTo(260));

      final chunks = chunker.addBlocks([{'text': shortStory}], isLast: true);
      expect(chunks, hasLength(1));
      expect(chunks.first.sentences, hasLength(6));
    });

    test('multi-chunk fast start triggers at >=5 sentences & >=80 chars, and <=680 tail caps at 2 chunks', () {
      final chunker = TextChunker();
      final fiveSentences = List.generate(5, (i) => '第${i + 1}句故事內容很生動有趣，大家都仔細聽著。').join('');
      expect(fiveSentences.length, greaterThanOrEqualTo(80));
      expect(fiveSentences.length, lessThanOrEqualTo(180));

      final early = chunker.addBlocks([{'text': fiveSentences}], isLast: false);
      expect(early, hasLength(1));
      expect(early.first.sentences, hasLength(5));

      // 29 句 = 629 字（刻意落在 600–680 吸收區間，驗證穩定 2 塊封頂）
      final tail = List.generate(29, (i) => '後續第${i + 1}句敘述著森林裡的冒險故事非常精彩。').join('');
      expect(tail.length, greaterThan(600));
      expect(tail.length, lessThanOrEqualTo(680));
      final rest = chunker.addBlocks([{'text': tail}], isLast: true);
      expect(rest, hasLength(1));
      expect(chunker.emittedCount, 2);
    });

    test('does not loop infinitely when a single sentence exceeds 180 chars', () {
      final chunker = TextChunker();
      final longSentence = '${'長' * 220}。';
      final chunks = chunker.addBlocks([{'text': longSentence}], isLast: false);
      expect(chunks, hasLength(1));
      expect(chunks.first.sentences, [longSentence]);
    });
  });
}
