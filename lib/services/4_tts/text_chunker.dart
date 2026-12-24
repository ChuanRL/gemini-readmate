/// 單一 TTS 朗讀分塊，保留逐句清單供本地 WAV 對齊高亮使用
class TextChunk {
  final List<String> sentences;
  final String text;
  final bool isEndOfBlock;

  const TextChunk({
    required this.sentences,
    required this.text,
    this.isEndOfBlock = false,
  });
}

/// 純 Dart 分句、跨塊半句銜接（Carry-Over）與動態分塊引擎：
/// - 句數主導階梯 [5, 30, 90] 搭配尾巴合併百分比，全程以完整句子切分維持 TTS 語氣
/// - 短頁對稱保護（<= 8 句 且 <= 260 字）整頁合併為 1 塊，即使 4 框最後一框以 isLast:false 抵達亦不誤拆
/// - 長頁快啟（>= 9 句 或 > 260 字）先吐出首塊（最多 5 句、上限 180 字）
/// - 後續尾巴（<= currentTier * 1.5 且 <= 680 字）合併為最後 1 塊，超額依 600 字上限防爆
class TextChunker {
  static const List<int> _sentenceTiers = [5, 30, 90];
  static const int shortPageMaxSentences = 8;
  static const int shortPageMaxChars = 260;
  static const int firstChunkMaxChars = 180;
  static const int midStreamFlushMinChars = 550;
  static const int normalChunkMaxChars = 600;
  static const int tailAbsorbMaxChars = 680;

  static int _targetTierForEmitted(int emittedCount) {
    final idx = emittedCount < _sentenceTiers.length
        ? emittedCount
        : _sentenceTiers.length - 1;
    return _sentenceTiers[idx];
  }

  static final RegExp _englishHyphenBreak = RegExp(r'([A-Za-z])-(?:\r?\n|\\n)([a-z])');
  static final RegExp _lineBreakPattern = RegExp(r'\s*(?:\r?\n|\\n)\s*');
  static final RegExp _latinOrDigitChar = RegExp(r'[A-Za-z0-9\u00C0-\u024F]');
  static final RegExp _asciiSentenceJoinTail = RegExp(r'''[A-Za-z0-9\u00C0-\u024F.,;:!?)"']$''');

  static const Set<String> _terminalPuncts = {'。', '！', '？', '.', '!', '?', '．', '｡'};
  static const Set<String> _closingBrackets = {'」', '』', '”', '’', '"', "'", '）', ')'};
  static const Set<String> _leadingAttachClosers = {'」', '』', '”', '’', '）', ')'};

  String _carryOver = '';
  final List<String> _pendingSentences = [];
  int _emittedCount = 0;

  int get emittedCount => _emittedCount;
  bool get hasPending => _pendingSentences.isNotEmpty || _carryOver.isNotEmpty;

  void reset() {
    _carryOver = '';
    _pendingSentences.clear();
    _emittedCount = 0;
  }

  /// 判斷兩句在視覺／TTS 串接時是否應補 1 個空格（CJK 直連不留多餘空白，拉丁語系補空格）
  static bool needsSpaceBetweenSentences(String prev, String next) {
    final a = prev.trimRight();
    final b = next.trimLeft();
    if (a.isEmpty || b.isEmpty) return false;
    return _asciiSentenceJoinTail.hasMatch(a) && _latinOrDigitChar.hasMatch(b[0]);
  }

  static String joinSentences(List<String> sentences) {
    if (sentences.isEmpty) return '';
    final buf = StringBuffer(sentences.first);
    for (int i = 1; i < sentences.length; i++) {
      if (needsSpaceBetweenSentences(sentences[i - 1], sentences[i])) {
        buf.write(' ');
      }
      buf.write(sentences[i]);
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

  /// 跨行智慧正規化：
  /// 1. 還原英文行尾斷字連字號（如 `beam cur-\nrent` → `beam current`）
  /// 2. 兩側皆為拉丁／英數（或 ASCII 句點接拉丁）才轉單一空格；其餘 CJK／全形標點直接接合
  static String normalizeNewlines(String input) {
    var text = input.replaceAllMapped(
      _englishHyphenBreak,
      (m) => '${m.group(1)}${m.group(2)}',
    );
    text = text.replaceAllMapped(_lineBreakPattern, (m) {
      if (m.start == 0 || m.end >= text.length) return '';
      final prev = text[m.start - 1];
      final next = text[m.end];
      final prevIsLatin = _asciiSentenceJoinTail.hasMatch(prev);
      final nextIsLatin = _latinOrDigitChar.hasMatch(next);
      return (prevIsLatin && nextIsLatin) ? ' ' : '';
    });
    return text.trim();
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

  /// 輸入新抵達的 OCR 區塊並回傳當下可送交 TTS 的分塊清單
  List<TextChunk> addBlocks(
    List<Map<String, dynamic>> newBlocks, {
    required bool isLast,
    String? skipContains,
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

      if (isTitle) {
        if (_carryOver.isNotEmpty) {
          _pendingSentences.add(_carryOver);
          _carryOver = '';
        }
        _pendingSentences.add(normalized);
        continue;
      }

      String working = normalized;
      if (_carryOver.isEmpty && _pendingSentences.isNotEmpty) {
        int attachCount = 0;
        while (attachCount < working.length &&
            _leadingAttachClosers.contains(working[attachCount])) {
          attachCount++;
        }
        if (attachCount > 0) {
          _pendingSentences[_pendingSentences.length - 1] =
              '${_pendingSentences.last}${working.substring(0, attachCount)}';
          working = working.substring(attachCount).trimLeft();
        }
      }

      if (working.isEmpty) continue;
      if (_carryOver.isNotEmpty) {
        working = _joinFragments(_carryOver, working);
        _carryOver = '';
      }

      final split = _splitIntoSentencesAndTail(working);
      _pendingSentences.addAll(split.complete);
      _carryOver = split.tail;
    }

    if (isLast && _carryOver.isNotEmpty) {
      _pendingSentences.add(_carryOver);
      _carryOver = '';
    }

    if (_pendingSentences.isEmpty) {
      return const [];
    }

    final emitted = <TextChunk>[];

    while (_pendingSentences.isNotEmpty) {
      final int totalPendingChars = _pendingSentences.fold<int>(0, (sum, s) => sum + s.length);

      if (_emittedCount == 0) {
        // 短頁對稱保護：<= 8 句 且 <= 260 字 → 整頁合併為 1 塊，省 TTS RPD
        if (isLast &&
            _pendingSentences.length <= shortPageMaxSentences &&
            totalPendingChars <= shortPageMaxChars) {
          final all = List<String>.from(_pendingSentences);
          _pendingSentences.clear();
          final combined = joinSentences(all);
          if (combined.trim().isNotEmpty) {
            emitted.add(TextChunk(sentences: all, text: combined, isEndOfBlock: true));
            _emittedCount++;
          }
          break;
        }

        // 數學對稱快啟門檻：確定非短頁（>= 9 句 或 > 260 字）才搶先切出首塊
        final bool shouldFastStart =
            _pendingSentences.length > shortPageMaxSentences ||
                totalPendingChars > shortPageMaxChars;

        if (!shouldFastStart) break;

        final int firstTier = _targetTierForEmitted(0);
        final takeLimit = _pendingSentences.length < firstTier
            ? _pendingSentences.length
            : firstTier;
        final actualTake = _countWithinChars(takeLimit, firstChunkMaxChars);
        final chunkSentences = _pendingSentences.sublist(0, actualTake);
        _pendingSentences.removeRange(0, actualTake);
        final combined = joinSentences(chunkSentences);
        if (combined.trim().isNotEmpty) {
          emitted.add(TextChunk(
            sentences: chunkSentences,
            text: combined,
            isEndOfBlock: isLast && _pendingSentences.isEmpty,
          ));
          _emittedCount++;
        }
        continue;
      }

      // 第二塊起：串流中依階梯句數 [30, 90...] 或 550 字提前切塊
      final int currentTier = _targetTierForEmitted(_emittedCount);
      if (!isLast &&
          _pendingSentences.length < currentTier &&
          totalPendingChars < midStreamFlushMinChars) {
        break;
      }

      // 50% 尾巴合併（上限 680 字防 TTS 逾時／TPM 爆表）；超出則依 600 字上限分塊
      final int tailAbsorbLimit = (currentTier * 1.5).round();
      if (isLast &&
          _pendingSentences.length <= tailAbsorbLimit &&
          totalPendingChars <= tailAbsorbMaxChars) {
        final all = List<String>.from(_pendingSentences);
        _pendingSentences.clear();
        final combined = joinSentences(all);
        if (combined.trim().isNotEmpty) {
          emitted.add(TextChunk(sentences: all, text: combined, isEndOfBlock: true));
          _emittedCount++;
        }
        break;
      }

      final actualTake = _countWithinChars(_pendingSentences.length, normalChunkMaxChars);
      final chunkSentences = _pendingSentences.sublist(0, actualTake);
      _pendingSentences.removeRange(0, actualTake);
      final combined = joinSentences(chunkSentences);
      if (combined.trim().isNotEmpty) {
        emitted.add(TextChunk(
          sentences: chunkSentences,
          text: combined,
          isEndOfBlock: isLast && _pendingSentences.isEmpty,
        ));
        _emittedCount++;
      }
    }

    return emitted;
  }

  int _countWithinChars(int takeLimit, int maxChars) {
    int charCount = 0;
    int actual = 0;
    for (int i = 0; i < takeLimit; i++) {
      final len = _pendingSentences[i].length;
      if (charCount + len > maxChars && actual > 0) break;
      charCount += len;
      actual++;
    }
    return actual > 0 ? actual : 1;
  }
}
