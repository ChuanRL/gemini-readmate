import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

class OcrService {
  static const String _ocrPrompt =
      'Transcribe only the complete main body text from this image in its natural reading order as plain text. '
      'Output the transcribed text directly, or [NO_TEXT] if there is no readable text.';

  static final RegExp _markdownBoldPattern = RegExp(r'\*\*([^\*\n]+?)\*\*');
  static final RegExp _markdownHeadingPattern = RegExp(r'^[ \t]*#{1,6}[ \t]+', multiLine: true);
  static final RegExp _zhuyinAnnotationPattern = RegExp(
    r'[\u3105-\u312F\u31A0-\u31BF]+[\u02D9\u02CA\u02C7\u02CB]?|(?<=[\u4E00-\u9FFF\u3400-\u4DBF])[\u02D9\u02CA\u02C7\u02CB]',
  );
  static final RegExp _singlePageNumberPattern = RegExp(
    r'^(?:[-–—·•\s]*(?:[Pp]\.?\s*)?\d{1,4}(?:\s*/\s*\d{1,4})?[-–—·•\s]*|第\s*\d{1,4}\s*[頁页])$',
  );
  static final RegExp _tocPageNumberResiduePattern = RegExp(
    r'^[\d\s.\-–—·•/、，,:：]+$',
  );
  static final RegExp _digitTokenPattern = RegExp(r'\d+');

  /// 判斷 OCR 文字塊是否為純頁碼或目錄頁碼殘列（如 `47`、`- 12 -`、`111 114 117 ... 126 28`）。
  @visibleForTesting
  static bool isPageNumberNoise(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    if (_singlePageNumberPattern.hasMatch(trimmed)) return true;
    if (_tocPageNumberResiduePattern.hasMatch(trimmed)) {
      final tokenCount = _digitTokenPattern.allMatches(trimmed).length;
      if (tokenCount >= 2) return true;
    }
    return false;
  }

  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _punctuationPattern = RegExp(
    r'''[\s.,!?;:'"()\[\]{}<>~`@#$%^&*\-_+=|\\/:。，、！？；：「」『』（）《》〈〉【】…—─·～．]''',
  );
  static final RegExp _consecutiveRepeatPattern = RegExp(r'(.{6,200}?)\1{2,}', dotAll: true);
  static final RegExp _tailRepeatPattern = RegExp(r'(.{6,200}?)\1+', dotAll: true);
  static final RegExp _inlineParenLatexPattern = RegExp(r'\\\(([^\n]{1,80})\\\)');
  static final RegExp _latexMarkerPattern = RegExp(r'\\[a-zA-Z]+|\\[\s,;!]|\^\{?\\circ\}?');
  static final RegExp _latexTextUnwrapPattern = RegExp(r'\\(?:text|mathrm)\{([^{}]*)\}');
  static final RegExp _modelPathPattern = RegExp(r'/models/([^:]+):');

  static const List<(String, String)> _latexSymbolRules = [
    (r'\^\{\\circ\}', '°'),
    (r'\^\\circ(?![a-zA-Z])', '°'),
    (r'\\degree(?![a-zA-Z])', '°'),
    (r'\\circ(?![a-zA-Z])', '°'),
    (r'\\approx(?![a-zA-Z])', '≈'),
    (r'\\times(?![a-zA-Z])', '×'),
    (r'\\Omega(?![a-zA-Z])', 'Ω'),
    (r'\\omega(?![a-zA-Z])', 'ω'),
    (r'\\alpha(?![a-zA-Z])', 'α'),
    (r'\\beta(?![a-zA-Z])', 'β'),
    (r'\\gamma(?![a-zA-Z])', 'γ'),
    (r'\\cdot(?![a-zA-Z])', '·'),
    (r'\\leq(?![a-zA-Z])', '≤'),
    (r'\\geq(?![a-zA-Z])', '≥'),
    (r'\\neq(?![a-zA-Z])', '≠'),
    (r'\\sim(?![a-zA-Z])', '~'),
    (r'\\div(?![a-zA-Z])', '÷'),
    (r'\\pm(?![a-zA-Z])', '±'),
    (r'\\mu(?![a-zA-Z])', 'μ'),
    (r'\\le(?![a-zA-Z])', '≤'),
    (r'\\ge(?![a-zA-Z])', '≥'),
    (r'\\%', '%'),
  ];

  /// 完整串接 candidates[0].content.parts 中所有非 thought 的 text 片段
  @visibleForTesting
  static ({String text, String? finishReason, int partsCount}) extractCleanText(
    dynamic responseData,
  ) {
    if (responseData is! Map) {
      throw Exception('Invalid response format');
    }
    final candidates = responseData['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('No candidates');
    }
    final first = candidates[0] as Map<dynamic, dynamic>;
    final finishReason = first['finishReason']?.toString();
    final content = first['content'] as Map<dynamic, dynamic>?;
    final parts = content?['parts'] as List<dynamic>? ?? const [];
    final buffer = StringBuffer();
    for (final part in parts) {
      if (part is! Map) continue;
      if (part['thought'] == true) continue;
      final t = part['text'];
      if (t is String) {
        buffer.write(t);
      }
    }
    return (
      text: buffer.toString().trim(),
      finishReason: finishReason,
      partsCount: parts.length,
    );
  }

  /// 判斷片語是否只是 1–3 字節奏擬聲詞自體重複（如「嗡嗡嗡嗡嗡嗡」、「啦啦啦啦啦啦」）
  static bool _hasTinyPeriod(String unit) {
    final runes = unit.runes.toList();
    final len = runes.length;
    if (len == 0) return true;
    for (int p = 1; p <= 3 && p < len; p++) {
      bool matches = true;
      for (int i = p; i < len; i++) {
        if (runes[i] != runes[i % p]) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    return false;
  }

  static bool _isValidLoopUnit(String unit, {int minDistinct = 2}) {
    final runes = unit.runes.toList();
    if (runes.length < 6) return false;
    if (runes.toSet().length < minDistinct) return false;
    return !_hasTinyPeriod(unit);
  }

  /// 偵測 OCR 解碼重複死循環（避開童書擬聲疊詞與短韻文）
  @visibleForTesting
  static bool hasRepetitionLoop(String text, {String? finishReason}) {
    if (text.isEmpty) return false;
    final compact = text.replaceAll(_whitespacePattern, '');
    if (compact.runes.length < 18 && finishReason != 'MAX_TOKENS') return false;

    // 規則 A：連續重複 >= 3 次（單元 >= 6 字元且非擬聲詞）
    for (final m in _consecutiveRepeatPattern.allMatches(compact)) {
      final unit = m.group(1) ?? '';
      if (_isValidLoopUnit(unit)) return true;
    }

    // 規則 B：非相鄰高比例重複（交錯 A-B-A-B 迴圈）
    final compactPlain = compact.replaceAll(_punctuationPattern, '');
    final plainRunes = compactPlain.runes.toList();
    if (plainRunes.length >= 48) {
      const int shingleLen = 12;
      final counts = <String, int>{};
      final int totalShingles = plainRunes.length - shingleLen + 1;
      for (int i = 0; i < totalShingles; i++) {
        final shingle = String.fromCharCodes(plainRunes.sublist(i, i + shingleLen));
        if (!_isValidLoopUnit(shingle, minDistinct: 4)) continue;
        final next = (counts[shingle] ?? 0) + 1;
        if (next >= 5) return true;
        counts[shingle] = next;
      }
      if (plainRunes.length >= 120 && totalShingles > 0) {
        final uniqueRatio = counts.length / totalShingles;
        if (uniqueRatio < 0.45) return true;
      }
    }

    // 規則 C：MAX_TOKENS 截斷尾段重複
    if (finishReason == 'MAX_TOKENS') {
      final allRunes = compact.runes.toList();
      final tailRunes = allRunes.length > 400
          ? allRunes.sublist(allRunes.length - 400)
          : allRunes;
      final tail = String.fromCharCodes(tailRunes);
      for (final m in _tailRepeatPattern.allMatches(tail)) {
        final unit = m.group(1) ?? '';
        if (_isValidLoopUnit(unit)) return true;
      }
      final tailPlain = tail.replaceAll(_punctuationPattern, '').runes.toList();
      if (tailPlain.length >= 24) {
        const int shingleLen = 8;
        final counts = <String, int>{};
        for (int i = 0; i <= tailPlain.length - shingleLen; i++) {
          final shingle = String.fromCharCodes(tailPlain.sublist(i, i + shingleLen));
          if (!_isValidLoopUnit(shingle, minDistinct: 3)) continue;
          final next = (counts[shingle] ?? 0) + 1;
          if (next >= 3) return true;
          counts[shingle] = next;
        }
      }
    }

    return false;
  }

  static String _convertLatexSpan(String inner) {
    String out = inner;
    // 先轉換符號指令（避免 \text{A} 先剝殼後變成 \muA 導致 \mu 無法匹配）
    for (final (pattern, replacement) in _latexSymbolRules) {
      out = out.replaceAll(RegExp(pattern), replacement);
    }
    // 剝除 \text{...} / \mathrm{...}（支援一層以上巢狀）
    for (int i = 0; i < 3; i++) {
      final next = out.replaceAllMapped(_latexTextUnwrapPattern, (m) => m.group(1) ?? '');
      if (next == out) break;
      out = next;
    }
    out = out.replaceAll(RegExp(r'\\[\s,;!]'), ' ');
    out = out.replaceAll('{', '').replaceAll('}', '');
    out = out.replaceAll(RegExp(r' {2,}'), ' ');
    return out.trim();
  }

  static String _replaceInlineDollarLatex(String text) {
    final buf = StringBuffer();
    int i = 0;
    final len = text.length;
    while (i < len) {
      if (text[i] == '\$') {
        final lineEnd = text.indexOf('\n', i + 1);
        final searchLimit = (lineEnd == -1 || lineEnd > i + 81)
            ? (i + 81 < len ? i + 81 : len)
            : lineEnd;
        final closeIdx = text.indexOf('\$', i + 1);
        if (closeIdx != -1 && closeIdx <= searchLimit && closeIdx > i + 1) {
          final inner = text.substring(i + 1, closeIdx);
          if (_latexMarkerPattern.hasMatch(inner)) {
            buf.write(_convertLatexSpan(inner));
            i = closeIdx + 1;
            continue;
          }
        }
      }
      buf.write(text[i]);
      i++;
    }
    return buf.toString();
  }

  /// 輕量確定性後處理淨化器：
  /// 1. 僅轉換內含明確 LaTeX 指令的區塊，絕不誤傷貨幣（如 $50、$50 or $100）
  ///    且若貨幣後緊跟 LaTeX 區塊（如 $50，電流 $100\sim150\ \mu\text{A}$），不會吞掉後者開頭的 $
  /// 2. 剝除偶發的 Markdown 粗體 **文字** 與行首 # 標題標記
  /// 3. 僅剝除注音區塊及緊鄰注音或漢字之聲調修飾符，不誤傷其他語系
  @visibleForTesting
  static String sanitizeOcrText(String text) {
    String replaceIfLatex(Match m) {
      final inner = m.group(1) ?? '';
      if (!_latexMarkerPattern.hasMatch(inner)) {
        return m.group(0)!;
      }
      return _convertLatexSpan(inner);
    }

    var result = _replaceInlineDollarLatex(text);
    result = result.replaceAllMapped(_inlineParenLatexPattern, replaceIfLatex);
    result = result.replaceAllMapped(_markdownBoldPattern, (m) => m.group(1) ?? '');
    result = result.replaceAll(_markdownHeadingPattern, '');
    result = result.replaceAll(_zhuyinAnnotationPattern, '');
    return result;
  }

  static Map<String, dynamic> _buildRequestPayload(String chunkBase64) {
    return {
      "contents": [
        {
          "role": "user",
          "parts": [
            {"inlineData": {"mimeType": "image/jpeg", "data": chunkBase64}},
            {"text": _ocrPrompt},
          ]
        }
      ],
      "generationConfig": {
        "responseMimeType": "text/plain",
        "maxOutputTokens": 2048,
      }
    };
  }

  static bool _isCancel(Object e) {
    return e is DioException &&
        (CancelToken.isCancel(e) || e.type == DioExceptionType.cancel);
  }

  static String? _extractModelFromResponse(Response response) {
    return _modelPathPattern.firstMatch(response.requestOptions.path)?.group(1);
  }

  static Stream<Map<String, dynamic>> processCropChunks({
    required CropResult cropResult,
    required List<String> topModels,
    List<String> rescueModels = const [],
    void Function(String)? onLog,
  }) async* {
    final processedChunks = cropResult.chunkBase64List;
    final int totalChunks = processedChunks.length;
    onLog?.call('⚙️ [Phase 3] 啟動細部 OCR 提取，共 $totalChunks 塊 (平行真串流)');

    final controller = StreamController<Map<String, dynamic>>();

    Future<void> processChunksStreaming() async {
      final results = List<({
        List<Map<String, dynamic>> blocks,
        bool isQuotaExceeded,
        bool isCancelled,
        bool isPageNumberOnly,
      })?>.filled(totalChunks, null);

      final heldNoiseBlocks = <List<Map<String, dynamic>>>[];
      int nextIndexToEmit = 0;
      int emittedIndex = 0;
      int quotaExceededCount = 0;
      bool hasEmittedBlocks = false;
      bool cancelled = false;

      void emitBlocks(List<Map<String, dynamic>> blocks) {
        hasEmittedBlocks = true;
        final currentEmitIdx = emittedIndex++;
        if (!controller.isClosed) {
          controller.add({
            'isBook': true,
            'blocks': blocks,
            'chunkIndex': currentEmitIdx,
            'totalChunks': totalChunks,
          });
        }
      }

      void drainReady() {
        while (!cancelled &&
            nextIndexToEmit < totalChunks &&
            results[nextIndexToEmit] != null) {
          final item = results[nextIndexToEmit]!;
          nextIndexToEmit++;
          if (item.isCancelled) {
            cancelled = true;
            return;
          }
          if (item.isQuotaExceeded) {
            quotaExceededCount++;
            continue;
          }
          if (item.blocks.isNotEmpty) {
            if (item.isPageNumberOnly && totalChunks > 1) {
              // 僅在頁面確定仍有其他有效正文區塊時過濾純頁碼／目錄頁碼殘列
              heldNoiseBlocks.add(item.blocks);
              onLog?.call('🧹 [OCR 濾除] 暫緩疑似頁碼殘列區塊，待確認本頁是否另有正文');
              continue;
            }
            emitBlocks(item.blocks);
          }
        }
      }

      Future<void> runSingleChunk(int i) async {
        final chunkBase64 = processedChunks[i];
        final payload = _buildRequestPayload(chunkBase64);

        try {
          final response = await GeminiApiClient.executeVisionTask(
            track: QuotaTrack.ocr,
            topModels: topModels,
            maxRetries: 1,
            preferredThinkingLevel: 'MINIMAL',
            data: payload,
            onLog: onLog,
          );

          var extracted = extractCleanText(response.data);
          final String? usedModel = _extractModelFromResponse(response);
          if (extracted.partsCount > 1 ||
              (extracted.finishReason != null && extracted.finishReason != 'STOP')) {
            onLog?.call(
              '🔎 [OCR Chunk ${i + 1}] Model: ${usedModel ?? "unknown"} | '
              'parts=${extracted.partsCount} | finishReason=${extracted.finishReason}',
            );
          }

          String chosenText = extracted.text;
          bool stillLooping = hasRepetitionLoop(
            chosenText,
            finishReason: extracted.finishReason,
          );

          if (stillLooping) {
            onLog?.call('⚠️ Chunk ${i + 1} 偵測到重複迴圈，啟動單塊自動救援...');
            final altLite = topModels
                .where((m) => m.toLowerCase() != usedModel?.toLowerCase())
                .toList();

            if (altLite.isNotEmpty) {
              try {
                final retryResp = await GeminiApiClient.executeVisionTask(
                  track: QuotaTrack.ocr,
                  topModels: altLite,
                  maxRetries: 1,
                  preferredThinkingLevel: 'MINIMAL',
                  data: payload,
                  onLog: onLog,
                );
                final retryExtracted = extractCleanText(retryResp.data);
                if (!hasRepetitionLoop(
                  retryExtracted.text,
                  finishReason: retryExtracted.finishReason,
                )) {
                  chosenText = retryExtracted.text;
                  stillLooping = false;
                  onLog?.call('✅ Chunk ${i + 1} 由備援 Lite 模型成功救援');
                }
              } catch (e) {
                if (_isCancel(e)) rethrow;
                onLog?.call('⚠️ Chunk ${i + 1} Lite 救援失敗 ($e)');
              }
            }

            if (stillLooping && rescueModels.isNotEmpty) {
              try {
                final layoutResp = await GeminiApiClient.executeVisionTask(
                  track: QuotaTrack.layout,
                  topModels: rescueModels,
                  maxRetries: 1,
                  preferredThinkingLevel: 'LOW',
                  data: payload,
                  onLog: onLog,
                );
                final layoutExtracted = extractCleanText(layoutResp.data);
                if (!hasRepetitionLoop(
                  layoutExtracted.text,
                  finishReason: layoutExtracted.finishReason,
                )) {
                  chosenText = layoutExtracted.text;
                  stillLooping = false;
                  onLog?.call('✅ Chunk ${i + 1} 由 Layout 模型成功救援');
                }
              } catch (e) {
                if (_isCancel(e)) rethrow;
                onLog?.call('⚠️ Chunk ${i + 1} Layout 救援失敗 ($e)');
              }
            }

            if (stillLooping) {
              onLog?.call('⚠️ Chunk ${i + 1} 救援後仍偵測到重複，保留最後可用文字');
            }
          }

          final cleanText = sanitizeOcrText(chosenText).trim();
          final List<Map<String, dynamic>> chunkBlocks = [];
          final bool pageNumberOnly = isPageNumberNoise(cleanText);
          if (cleanText.toUpperCase() != '[NO_TEXT]' && cleanText.isNotEmpty) {
            chunkBlocks.add({
              'block_type': 'STORY_TEXT',
              'text': cleanText,
            });
            onLog?.call('✅ Chunk ${i + 1} 解析成功');
          } else {
            onLog?.call('⚠️ Chunk ${i + 1} 判定為無文字，已略過');
          }

          results[i] = (
            blocks: chunkBlocks,
            isQuotaExceeded: false,
            isCancelled: false,
            isPageNumberOnly: pageNumberOnly,
          );
        } catch (e) {
          if (_isCancel(e)) {
            onLog?.call('⏹️ Chunk ${i + 1} 已取消');
            results[i] = (
              blocks: const [],
              isQuotaExceeded: false,
              isCancelled: true,
              isPageNumberOnly: false,
            );
            cancelled = true;
            return;
          }
          final isQuota = e.toString().contains('QUOTA_EXCEEDED');
          onLog?.call('❌ Chunk ${i + 1} 解析失敗 ($e)');
          results[i] = (
            blocks: const [],
            isQuotaExceeded: isQuota,
            isCancelled: false,
            isPageNumberOnly: false,
          );
        }

        drainReady();
      }

      final futures = <Future<void>>[
        for (int i = 0; i < totalChunks; i++) runSingleChunk(i),
      ];
      onLog?.call('⚡ 已發起 ${futures.length} 個平行 OCR 請求...');
      await Future.wait(futures);

      if (cancelled || results.any((r) => r?.isCancelled == true)) {
        onLog?.call('⏹️ OCR 流程已取消，中止推送結果');
        if (!controller.isClosed) {
          await controller.close();
        }
        return;
      }

      drainReady();

      if (!hasEmittedBlocks && heldNoiseBlocks.isNotEmpty) {
        // 全頁皆無其他正文時才保守釋出，避免空白誤報
        for (final blocks in heldNoiseBlocks) {
          emitBlocks(blocks);
        }
      } else if (heldNoiseBlocks.isNotEmpty) {
        onLog?.call('🧹 [OCR 濾除] 已丟棄 ${heldNoiseBlocks.length} 個純頁碼／目錄殘列區塊');
      }

      if (!hasEmittedBlocks && quotaExceededCount > 0) {
        if (!controller.isClosed) {
          controller.addError(Exception('QUOTA_EXCEEDED'));
        }
      } else if (quotaExceededCount > 0) {
        onLog?.call('⚠️ 部分區塊因 API 額度耗盡未能解析 ($quotaExceededCount/$totalChunks)');
      }

      if (!controller.isClosed) {
        await controller.close();
      }
    }

    processChunksStreaming();

    yield* controller.stream;
  }
}
