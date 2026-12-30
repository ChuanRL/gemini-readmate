import 'package:flutter/foundation.dart';

/// 分塊模式：
/// - cameraStream：相機即時拍書串流（保留短頁保護與首塊快啟）
/// - maxBatch：外部分享純文字批量朗讀（跳過 5 句快啟，直達 30 句 / 600 加權單位）
enum ChunkingMode { cameraStream, maxBatch }

typedef _PendingSentence = ({String text, bool breakAfter, double weight});

/// 單一 TTS 朗讀分塊，保留逐句清單供本地 WAV 對齊高亮使用
class TextChunk {
  final List<String> sentences;
  final String text;
  final bool isEndOfBlock;
  final Set<int> paragraphBreakAfterIndices;

  const TextChunk({
    required this.sentences,
    required this.text,
    this.isEndOfBlock = false,
    this.paragraphBreakAfterIndices = const {},
  });
}

/// 純 Dart 分句、跨塊半句銜接（Carry-Over）、標題停頓分離與動態分塊引擎：
/// - cameraStream：句數主導階梯 [5, 50, 100] 搭配尾巴合併百分比
///   * 短頁對稱保護（<= 10 句 且 <= 300 字）整頁合併為 1 塊
///   * 長頁快啟（>= 11 句 或 > 300 字）先吐出首塊（最多 5 句、上限 260 字）
///   * 串流中滿當前階梯或 >= 1300 字才提前切塊（嚴格大於 1250 尾巴吸收上限）
///   * 收尾尾巴（<= currentTier * 1.5 且 <= 1250 字）合併為最後 1 塊，超額依 1000 字上限防爆
/// - maxBatch：短文 <= 45 句且 <= 720 加權單位整包 1 塊；長文首塊 25 句 / 450 加權，第 2+ 塊 65 句 / 1200 加權（尾巴 <= 98 句且 <= 1350 加權整包吸收）
class TextChunker {
  static const List<int> _sentenceTiers = [5, 50, 100];
  static const int shortPageMaxSentences = 10;
  static const int shortPageMaxChars = 300;
  static const int firstChunkMaxChars = 260;
  static const int midStreamFlushMinChars = 1300;
  static const int normalChunkMaxChars = 1000;
  static const int tailAbsorbMaxChars = 1250;
  static const int maxBatchShortSingleMaxSentences = 45;
  static const double maxBatchShortSingleMaxWeighted = 720.0;
  static const int maxBatchFirstMaxSentences = 25;
  static const double maxBatchFirstMaxWeighted = 450.0;
  static const int maxBatchNextMaxSentences = 65;
  static const double maxBatchNextMaxWeighted = 1200.0;
  static const int maxBatchTailAbsorbSentences = 98;
  static const double maxBatchTailAbsorbWeighted = 1350.0;

  static int _targetTierForEmitted(int emittedCount) {
    final idx = emittedCount < _sentenceTiers.length
        ? emittedCount
        : _sentenceTiers.length - 1;
    return _sentenceTiers[idx];
  }

  static final RegExp _englishHyphenBreak = RegExp(r'([A-Za-z])-(?:\r?\n|\\n)([a-z])');
  static final RegExp _latinOrDigitChar = RegExp(r'[A-Za-z0-9\u00C0-\u024F]');
  static final RegExp _asciiSentenceJoinTail = RegExp(r'''[A-Za-z0-9\u00C0-\u024F.,;:!?)"']$''');
  static final RegExp _cjkOrKanaOrHangulOrZhuyin = RegExp(
    r'[\u4E00-\u9FFF\u3400-\u4DBF\u3040-\u30FF\uAC00-\uD7AF\u3100-\u312F\u31A0-\u31BF]',
  );
  static final RegExp _cjkOrKana = RegExp(r'[\u4E00-\u9FFF\u3400-\u4DBF\u3040-\u30FF]');
  static final RegExp _stripWsAndPunct = RegExp(
    r'''[\s.,!?;:'"()\[\]{}<>~`@#$%^&*\-_+=|\\/:。，、！？；：「」『』（）《》〈〉【】…—–─·～．]''',
  );
  static final RegExp _headingEndExclude = RegExp(r'[。！？.!?．｡，、；：,:;—–\-]$');
  static final RegExp _structuredHeadingPrefix = RegExp(
    r'^(?:[一二三四五六七八九十百千]+[、．.]|[（(][一二三四五六七八九十0-9]+[）)]|第[一二三四五六七八九十百千0-9]+[章節回課篇單元大隊部條]|(?!\d+[．.]\d)\d+[、．.]\s*\S|(?:Chapter|Section|Part|Unit)\s+\S)',
  );
  static final RegExp _decimalStart = RegExp(r'^\d+[．.]\d');

  static const Set<String> _terminalPuncts = {'。', '！', '？', '.', '!', '?', '．', '｡'};
  static const Set<String> _closingBrackets = {'」', '』', '”', '’', '"', "'", '）', ')'};
  static const Set<String> _leadingAttachClosers = {'」', '』', '”', '’', '）', ')'};

  String _carryOver = '';
  final List<_PendingSentence> _pending = [];
  int _emittedCount = 0;

  int get emittedCount => _emittedCount;
  bool get hasPending => _pending.isNotEmpty || _carryOver.isNotEmpty;

  void reset() {
    _carryOver = '';
    _pending.clear();
    _emittedCount = 0;
  }

  /// 估算語音加權長度（純整數 rune 範圍比對：CJK／假名／韓文／注音 1.0、數字 0.8、其餘 0.35）
  @visibleForTesting
  static double weightedSpeechLength(String s) {
    double total = 0.0;
    for (final r in s.runes) {
      if ((r >= 0x4E00 && r <= 0x9FFF) ||
          (r >= 0x3400 && r <= 0x4DBF) ||
          (r >= 0x3040 && r <= 0x30FF) ||
          (r >= 0xAC00 && r <= 0xD7AF) ||
          (r >= 0x3100 && r <= 0x312F) ||
          (r >= 0x31A0 && r <= 0x31BF)) {
        total += 1.0;
      } else if (r >= 0x30 && r <= 0x39) {
        total += 0.8;
      } else {
        total += 0.35;
      }
    }
    return total;
  }

  static _PendingSentence _makePending(String text, {required bool breakAfter}) {
    return (text: text, breakAfter: breakAfter, weight: weightedSpeechLength(text));
  }

  static bool _isPureLatinLine(String line) {
    final core = line.replaceAll(_stripWsAndPunct, '');
    if (core.isEmpty) return false;
    return !_cjkOrKanaOrHangulOrZhuyin.hasMatch(core);
  }

  static bool _endsWithTerminalPunct(String s) {
    int i = s.length - 1;
    while (i >= 0 && (s[i].trim().isEmpty || _closingBrackets.contains(s[i]))) {
      i--;
    }
    return i >= 0 && _terminalPuncts.contains(s[i]);
  }

  static bool _hasStructuredHeadingPrefix(String line) {
    if (line.isEmpty || _headingEndExclude.hasMatch(line)) return false;
    final bool pureLatin = _isPureLatinLine(line);
    final int maxPrefixLen = pureLatin ? 50 : 28;
    return line.length <= maxPrefixLen && _structuredHeadingPrefix.hasMatch(line);
  }

  static bool _isStandaloneHeading(
    String line, {
    required int lineIndex,
    required String nextLine,
  }) {
    if (line.isEmpty || nextLine.isEmpty) return false;
    if (_headingEndExclude.hasMatch(line)) return false;
    if (_hasStructuredHeadingPrefix(line)) return true;

    // 規則 (b)：區塊第 1 行極短文字，且緊接之下一行顯著更長（如繪本書名接長內文）
    // 加上最小下一行長度下限與小數點開頭防護，避免誤將「過低則無\n法得到正確讀數。」或「實驗說明如下\n6.14 ...」判為標題
    if (lineIndex == 0 && !_decimalStart.hasMatch(nextLine)) {
      final bool pureLatin = _isPureLatinLine(line);
      final int maxTitleLen = pureLatin ? 40 : 20;
      final int minRatioNextLen = pureLatin ? 30 : 20;
      final int absNextMin = pureLatin ? 45 : 25;
      if (line.length <= maxTitleLen &&
          ((nextLine.length >= line.length * 1.5 && nextLine.length >= minRatioNextLen) ||
              nextLine.length >= absNextMin)) {
        return true;
      }
    }
    return false;
  }

  /// 判斷兩句在視覺／TTS 串接時是否應補 1 個空格（CJK 直連不留多餘空白，拉丁語系補空格）
  static bool needsSpaceBetweenSentences(String prev, String next) {
    final a = prev.trimRight();
    final b = next.trimLeft();
    if (a.isEmpty || b.isEmpty) return false;
    return _asciiSentenceJoinTail.hasMatch(a) && _latinOrDigitChar.hasMatch(b[0]);
  }

  static String joinSentences(
    List<String> sentences, {
    Set<int> paragraphBreakAfterIndices = const {},
  }) {
    if (sentences.isEmpty) return '';
    final buf = StringBuffer();
    for (int i = 0; i < sentences.length; i++) {
      final current = sentences[i];
      if (i > 0 && !paragraphBreakAfterIndices.contains(i - 1)) {
        if (needsSpaceBetweenSentences(sentences[i - 1], current)) {
          buf.write(' ');
        }
      }
      buf.write(current);
      if (paragraphBreakAfterIndices.contains(i)) {
        if (!_endsWithTerminalPunct(current)) {
          buf.write(_cjkOrKana.hasMatch(current) ? '。' : '.');
        }
        if (i < sentences.length - 1) {
          buf.write('\n\n');
        }
      }
    }
    return buf.toString();
  }

  static String _joinFragments(String a, String b) {
    final left = a.trimRight();
    final right = b.trimLeft();
    if (left.isEmpty) return right;
    if (right.isEmpty) return left;
    final leftIsLatin = _latinOrDigitChar.hasMatch(left[left.length - 1]);
    final rightIsLatin = _latinOrDigitChar.hasMatch(right[0]);
    return (leftIsLatin && rightIsLatin) ? '$left $right' : '$left$right';
  }

  static String _joinWrapFragments(String a, String b) {
    final left = a.trimRight();
    final right = b.trimLeft();
    if (left.isEmpty) return right;
    if (right.isEmpty) return left;
    final prevIsLatin = _asciiSentenceJoinTail.hasMatch(left[left.length - 1]);
    final nextIsLatin = _latinOrDigitChar.hasMatch(right[0]);
    return (prevIsLatin && nextIsLatin) ? '$left $right' : '$left$right';
  }

  /// 跨行智慧正規化：
  /// 1. 還原英文行尾斷字連字號（如 `beam cur-\nrent` → `beam current`）
  /// 2. 保留空行（`\n\n` 以上）與獨立短標題段落邊界（輸出 `\n\n`）
  /// 3. 一般內文折行：兩側皆為拉丁／英數（或 ASCII 句點接拉丁）才轉單一空格；其餘 CJK 無縫接合
  static String normalizeNewlines(String input) {
    var text = input.replaceAll('\\n', '\n').replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    text = text.replaceAllMapped(
      _englishHyphenBreak,
      (m) => '${m.group(1)}${m.group(2)}',
    );

    final rawLines = text.split('\n');
    int lastNonEmptyIdx = -1;
    for (int i = rawLines.length - 1; i >= 0; i--) {
      if (rawLines[i].trim().isNotEmpty) {
        lastNonEmptyIdx = i;
        break;
      }
    }
    final paragraphs = <String>[];
    String current = '';
    int lineIndexInParagraph = 0;

    for (int i = 0; i < rawLines.length; i++) {
      final line = rawLines[i].trim();
      if (line.isEmpty) {
        if (current.isNotEmpty) {
          paragraphs.add(current);
          current = '';
          lineIndexInParagraph = 0;
        }
        continue;
      }

      String nextLine = '';
      if (i + 1 < rawLines.length) {
        nextLine = rawLines[i + 1].trim();
      }
      final bool hasNextContent = i < lastNonEmptyIdx;

      // 若前段已有文字且本行符合結構化標題前綴，只要後方仍有非空行（含隔空行）即先結束前段
      if (current.isNotEmpty &&
          hasNextContent &&
          _hasStructuredHeadingPrefix(line)) {
        paragraphs.add(current);
        current = '';
        lineIndexInParagraph = 0;
      }

      if (current.isEmpty) {
        current = line;
      } else {
        current = _joinWrapFragments(current, line);
      }

      if (nextLine.isNotEmpty &&
          _isStandaloneHeading(
            line,
            lineIndex: lineIndexInParagraph,
            nextLine: nextLine,
          )) {
        paragraphs.add(current);
        current = '';
        lineIndexInParagraph = 0;
        continue;
      }

      lineIndexInParagraph++;
    }

    if (current.isNotEmpty) {
      paragraphs.add(current);
    }

    return paragraphs.join('\n\n').trim();
  }

  static bool _isAsciiDigit(String ch) {
    if (ch.length != 1) return false;
    final c = ch.codeUnitAt(0);
    return c >= 0x30 && c <= 0x39;
  }

  /// 掃描文字並切為完整句子清單與未結尾半句 tail
  static ({List<String> complete, String tail}) _splitIntoSentencesAndTail(String text) {
    final complete = <String>[];
    final buf = StringBuffer();
    final len = text.length;
    int i = 0;

    while (i < len) {
      final ch = text[i];

      // 保護刪節號 … / ……
      if (ch == '…') {
        while (i < len && text[i] == '…') {
          buf.write(text[i]);
          i++;
        }
        continue;
      }

      // 保護 ASCII 刪節號 .. / ... 及以上
      if (ch == '.' && i + 1 < len && text[i + 1] == '.') {
        while (i < len && text[i] == '.') {
          buf.write(text[i]);
          i++;
        }
        continue;
      }

      // 保護數字小數點（如 6.14 / 0.9 / 3.5）
      if ((ch == '.' || ch == '．') &&
          i > 0 &&
          i + 1 < len &&
          _isAsciiDigit(text[i - 1]) &&
          _isAsciiDigit(text[i + 1])) {
        buf.write(ch);
        i++;
        continue;
      }

      if (_terminalPuncts.contains(ch)) {
        // 吸收連續句尾標點（如 ?! / ？！ / !!）
        while (i < len && _terminalPuncts.contains(text[i])) {
          buf.write(text[i]);
          i++;
        }
        // 閉合引號／括號黏附前句尾端
        while (i < len && _closingBrackets.contains(text[i])) {
          buf.write(text[i]);
          i++;
        }
        final sentence = buf.toString().trim();
        buf.clear();
        if (sentence.isNotEmpty) {
          complete.add(sentence);
        }
        // 略過句間前導空白
        while (i < len && text[i].trim().isEmpty) {
          i++;
        }
        continue;
      }

      buf.write(ch);
      i++;
    }

    return (complete: complete, tail: buf.toString().trim());
  }

  TextChunk? _buildChunk(
    List<_PendingSentence> slice, {
    required bool isEndOfBlock,
  }) {
    final sentences = <String>[for (final item in slice) item.text];
    final breaks = <int>{
      for (int i = 0; i < slice.length; i++)
        if (slice[i].breakAfter) i,
    };
    final combined = joinSentences(
      sentences,
      paragraphBreakAfterIndices: breaks,
    );
    if (combined.trim().isEmpty) return null;
    return TextChunk(
      sentences: sentences,
      text: combined,
      isEndOfBlock: isEndOfBlock,
      paragraphBreakAfterIndices: breaks,
    );
  }

  /// 輸入新抵達的文字區塊並回傳當下可送交 TTS 的分塊清單
  List<TextChunk> addBlocks(
    List<Map<String, dynamic>> newBlocks, {
    required bool isLast,
    String? skipContains,
    ChunkingMode mode = ChunkingMode.cameraStream,
  }) {
    for (final block in newBlocks) {
      final rawText = (block['text'] as String?)?.trim() ?? '';
      if (rawText.isEmpty) continue;
      if (skipContains != null && skipContains.isNotEmpty && rawText.contains(skipContains)) {
        continue;
      }

      final isTitle = (block['isTitle'] as bool? ?? false) ||
          ((block['block_type'] as String? ?? 'STORY_TEXT') == 'TITLE');
      final normalized = normalizeNewlines(rawText);
      if (normalized.isEmpty) continue;

      final segments = normalized.split('\n\n');
      for (int sIdx = 0; sIdx < segments.length; sIdx++) {
        final seg = segments[sIdx].trim();
        if (seg.isEmpty) continue;
        final bool isSegmentLast = sIdx == segments.length - 1;

        if (isTitle) {
          if (_carryOver.isNotEmpty) {
            _pending.add(_makePending(_carryOver, breakAfter: true));
            _carryOver = '';
          }
          _pending.add(_makePending(seg, breakAfter: true));
          continue;
        }

        String working = seg;
        if (_carryOver.isEmpty && _pending.isNotEmpty && !_pending.last.breakAfter) {
          int attachCount = 0;
          while (attachCount < working.length &&
              _leadingAttachClosers.contains(working[attachCount])) {
            attachCount++;
          }
          if (attachCount > 0) {
            final prev = _pending.removeLast();
            _pending.add(_makePending(
              '${prev.text}${working.substring(0, attachCount)}',
              breakAfter: prev.breakAfter,
            ));
            working = working.substring(attachCount).trimLeft();
          }
        }

        if (working.isEmpty) {
          if (!isSegmentLast && _pending.isNotEmpty) {
            final prev = _pending.removeLast();
            _pending.add((text: prev.text, breakAfter: true, weight: prev.weight));
          }
          continue;
        }
        if (_carryOver.isNotEmpty) {
          working = _joinFragments(_carryOver, working);
          _carryOver = '';
        }

        final split = _splitIntoSentencesAndTail(working);
        for (final sent in split.complete) {
          _pending.add(_makePending(sent, breakAfter: false));
        }
        _carryOver = split.tail;

        // 區塊內非末段（\n\n 分隔）：強制 flush tail 並標記 breakAfter: true
        if (!isSegmentLast) {
          if (_carryOver.isNotEmpty) {
            _pending.add(_makePending(_carryOver, breakAfter: true));
            _carryOver = '';
          } else if (split.complete.isNotEmpty) {
            final lastItem = _pending.removeLast();
            _pending.add((text: lastItem.text, breakAfter: true, weight: lastItem.weight));
          }
        }
      }
    }

    if (isLast && _carryOver.isNotEmpty) {
      _pending.add(_makePending(_carryOver, breakAfter: false));
      _carryOver = '';
    }

    if (_pending.isEmpty) {
      return const [];
    }

    final emitted = <TextChunk>[];
    double remainingWeighted = mode == ChunkingMode.maxBatch
        ? _pending.fold<double>(0.0, (sum, item) => sum + item.weight)
        : 0.0;

    while (_pending.isNotEmpty) {
      if (mode == ChunkingMode.maxBatch) {
        final bool isFirstBatch = _emittedCount == 0;
        final int targetMaxSents =
            isFirstBatch ? maxBatchFirstMaxSentences : maxBatchNextMaxSentences;
        final double targetMaxWeight =
            isFirstBatch ? maxBatchFirstMaxWeighted : maxBatchNextMaxWeighted;

        if (!isLast &&
            _pending.length < targetMaxSents &&
            remainingWeighted < targetMaxWeight) {
          break;
        }
        // 短文單塊保護：首塊且 <= 45 句 / 720 加權單位整包出 1 塊省 RPD
        if (isLast &&
            isFirstBatch &&
            _pending.length <= maxBatchShortSingleMaxSentences &&
            remainingWeighted <= maxBatchShortSingleMaxWeighted) {
          final all = List<_PendingSentence>.from(_pending);
          _pending.clear();
          remainingWeighted = 0.0;
          final chunk = _buildChunk(all, isEndOfBlock: true);
          if (chunk != null) {
            emitted.add(chunk);
            _emittedCount++;
          }
          break;
        }
        // 第 2+ 塊收尾尾巴吸收（<= 98 句 且 <= 1350 加權單位）
        if (isLast &&
            !isFirstBatch &&
            _pending.length <= maxBatchTailAbsorbSentences &&
            remainingWeighted <= maxBatchTailAbsorbWeighted) {
          final all = List<_PendingSentence>.from(_pending);
          _pending.clear();
          remainingWeighted = 0.0;
          final chunk = _buildChunk(all, isEndOfBlock: true);
          if (chunk != null) {
            emitted.add(chunk);
            _emittedCount++;
          }
          break;
        }
        final takeLimit =
            _pending.length < targetMaxSents ? _pending.length : targetMaxSents;
        final rawTake = _countWithinWeighted(takeLimit, targetMaxWeight);
        final actualTake = _avoidOrphanTrailingHeading(rawTake, isLast: isLast);
        double sliceWeight = 0.0;
        for (int k = 0; k < actualTake; k++) {
          sliceWeight += _pending[k].weight;
        }
        final slice = _pending.sublist(0, actualTake);
        _pending.removeRange(0, actualTake);
        remainingWeighted -= sliceWeight;
        final chunk = _buildChunk(slice, isEndOfBlock: isLast && _pending.isEmpty);
        if (chunk != null) {
          emitted.add(chunk);
          _emittedCount++;
        }
        continue;
      }

      final int totalPendingChars =
          _pending.fold<int>(0, (sum, item) => sum + item.text.length);

      if (_emittedCount == 0) {
        // 短頁對稱保護：<= 10 句 且 <= 300 字 → 整頁合併為 1 塊，省 TTS RPD
        if (isLast &&
            _pending.length <= shortPageMaxSentences &&
            totalPendingChars <= shortPageMaxChars) {
          final all = List<_PendingSentence>.from(_pending);
          _pending.clear();
          final chunk = _buildChunk(all, isEndOfBlock: true);
          if (chunk != null) {
            emitted.add(chunk);
            _emittedCount++;
          }
          break;
        }

        // 數學對稱快啟門檻：確定非短頁（>= 11 句 或 > 300 字）才搶先切出首塊
        final bool shouldFastStart =
            _pending.length > shortPageMaxSentences ||
                totalPendingChars > shortPageMaxChars;

        if (!shouldFastStart) break;

        final int firstTier = _targetTierForEmitted(0);
        final takeLimit = _pending.length < firstTier ? _pending.length : firstTier;
        final rawTake = _countWithinChars(takeLimit, firstChunkMaxChars);
        final actualTake = _avoidOrphanTrailingHeading(rawTake, isLast: isLast);
        final slice = _pending.sublist(0, actualTake);
        _pending.removeRange(0, actualTake);
        final chunk = _buildChunk(slice, isEndOfBlock: isLast && _pending.isEmpty);
        if (chunk != null) {
          emitted.add(chunk);
          _emittedCount++;
        }
        continue;
      }

      // 第二塊起：串流中依階梯句數 [50, 100...] 或 1300 字提前切塊
      final int currentTier = _targetTierForEmitted(_emittedCount);
      if (!isLast &&
          _pending.length < currentTier &&
          totalPendingChars < midStreamFlushMinChars) {
        break;
      }

      // 50% 尾巴合併（上限 1250 字防 TTS 逾時／TPM 爆表）；超出則依 1000 字上限分塊
      final int tailAbsorbLimit = (currentTier * 1.5).round();
      if (isLast &&
          _pending.length <= tailAbsorbLimit &&
          totalPendingChars <= tailAbsorbMaxChars) {
        final all = List<_PendingSentence>.from(_pending);
        _pending.clear();
        final chunk = _buildChunk(all, isEndOfBlock: true);
        if (chunk != null) {
          emitted.add(chunk);
          _emittedCount++;
        }
        break;
      }

      final rawTake = _countWithinChars(_pending.length, normalChunkMaxChars);
      final actualTake = _avoidOrphanTrailingHeading(rawTake, isLast: isLast);
      final slice = _pending.sublist(0, actualTake);
      _pending.removeRange(0, actualTake);
      final chunk = _buildChunk(slice, isEndOfBlock: isLast && _pending.isEmpty);
      if (chunk != null) {
        emitted.add(chunk);
        _emittedCount++;
      }
    }

    return emitted;
  }

  /// 精準孤兒標題防呆：非末塊切片（且大於 1 句）若末句為無句末標點之獨立短標題（<= 50 字），
  /// 退回 1 句將該標題保留至下一塊開頭，避免標題與內文分離在不同音訊檔。
  int _avoidOrphanTrailingHeading(int actualTake, {required bool isLast}) {
    final isNonFinalSlice = !isLast || actualTake < _pending.length;
    if (!isNonFinalSlice || actualTake <= 1) return actualTake;
    final last = _pending[actualTake - 1];
    if (last.breakAfter &&
        !_endsWithTerminalPunct(last.text) &&
        last.text.length <= 50) {
      return actualTake - 1;
    }
    return actualTake;
  }

  int _countWithinChars(int takeLimit, int maxChars) {
    int charCount = 0;
    int actual = 0;
    for (int i = 0; i < takeLimit; i++) {
      final len = _pending[i].text.length;
      if (charCount + len > maxChars && actual > 0) break;
      charCount += len;
      actual++;
    }
    return actual > 0 ? actual : 1;
  }

  int _countWithinWeighted(int takeLimit, double maxWeighted) {
    double weight = 0.0;
    int actual = 0;
    for (int i = 0; i < takeLimit; i++) {
      final w = _pending[i].weight;
      if (weight + w > maxWeighted && actual > 0) break;
      weight += w;
      actual++;
    }
    return actual > 0 ? actual : 1;
  }
}
