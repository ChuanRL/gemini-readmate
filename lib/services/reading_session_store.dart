import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 單一保存朗讀分塊資料（支援半套下載恢復：尚未下載的 chunk `audioFileName` 可為 `null`）。
class SavedReadingChunk {
  const SavedReadingChunk({
    required this.text,
    required this.sentences,
    required this.paragraphBreakAfterIndices,
    required this.isEndOfBlock,
    this.audioFileName,
    this.sentenceStartsMs = const [],
    this.audioDurationMs,
    this.isError = false,
  });

  final String text;
  final List<String> sentences;
  final Set<int> paragraphBreakAfterIndices;
  final bool isEndOfBlock;
  final String? audioFileName;
  final List<int> sentenceStartsMs;
  final int? audioDurationMs;
  final bool isError;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'text': text,
      'sentences': sentences,
      'paragraphBreakAfterIndices': paragraphBreakAfterIndices.toList()..sort(),
      'isEndOfBlock': isEndOfBlock,
      'audioFileName': audioFileName,
      'sentenceStartsMs': sentenceStartsMs,
      'audioDurationMs': audioDurationMs,
      'isError': isError,
    };
  }

  static SavedReadingChunk? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final text = raw['text']?.toString() ?? '';
    final rawSents = raw['sentences'];
    if (rawSents is! List) return null;
    final sentences = rawSents.map((e) => e.toString()).toList();
    if (sentences.isEmpty) return null;
    final rawBreaks = raw['paragraphBreakAfterIndices'];
    final breaks = rawBreaks is List
        ? rawBreaks.whereType<num>().map((e) => e.toInt()).toSet()
        : <int>{};
    final rawStarts = raw['sentenceStartsMs'];
    final startsMs = rawStarts is List
        ? rawStarts.whereType<num>().map((e) => e.toInt()).toList()
        : <int>[];
    final durRaw = raw['audioDurationMs'];
    return SavedReadingChunk(
      text: text,
      sentences: sentences,
      paragraphBreakAfterIndices: breaks,
      isEndOfBlock: raw['isEndOfBlock'] == true,
      audioFileName: raw['audioFileName']?.toString(),
      sentenceStartsMs: startsMs,
      audioDurationMs: durRaw is num ? durRaw.toInt() : null,
      isError: raw['isError'] == true,
    );
  }

  SavedReadingChunk copyWith({
    String? audioFileName,
    bool clearAudioFileName = false,
  }) {
    return SavedReadingChunk(
      text: text,
      sentences: sentences,
      paragraphBreakAfterIndices: paragraphBreakAfterIndices,
      isEndOfBlock: isEndOfBlock,
      audioFileName: clearAudioFileName ? null : (audioFileName ?? this.audioFileName),
      sentenceStartsMs: sentenceStartsMs,
      audioDurationMs: audioDurationMs,
      isError: isError,
    );
  }
}

/// 單槽（Single-Slot）最後一頁閱讀會話快照。
class SavedReadingSession {
  const SavedReadingSession({
    required this.displayText,
    required this.chunks,
    required this.isShareMode,
    required this.shareWasTruncated,
    required this.isPageFinished,
    required this.currentPlayingIndex,
    required this.positionMs,
    required this.highlightChunk,
    required this.highlightSentence,
    this.shareTitle,
    this.shareSourceTypeName,
    this.savedAtIso,
  });

  final String displayText;
  final List<SavedReadingChunk> chunks;
  final bool isShareMode;
  final String? shareTitle;
  final String? shareSourceTypeName;
  final bool shareWasTruncated;
  final bool isPageFinished;
  final int currentPlayingIndex;
  final int positionMs;
  final int highlightChunk;
  final int highlightSentence;
  final String? savedAtIso;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': 1,
      'displayText': displayText,
      'isShareMode': isShareMode,
      'shareTitle': shareTitle,
      'shareSourceTypeName': shareSourceTypeName,
      'shareWasTruncated': shareWasTruncated,
      'isPageFinished': isPageFinished,
      'currentPlayingIndex': currentPlayingIndex,
      'positionMs': positionMs,
      'highlightChunk': highlightChunk,
      'highlightSentence': highlightSentence,
      'savedAtIso': savedAtIso ?? DateTime.now().toIso8601String(),
      'chunks': chunks.map((c) => c.toJson()).toList(),
    };
  }

  static SavedReadingSession? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    if (raw['version'] != 1) return null;
    final rawChunks = raw['chunks'];
    if (rawChunks is! List || rawChunks.isEmpty) return null;
    final chunks = <SavedReadingChunk>[];
    for (final item in rawChunks) {
      final parsed = SavedReadingChunk.fromJson(item);
      if (parsed != null) chunks.add(parsed);
    }
    if (chunks.isEmpty) return null;
    return SavedReadingSession(
      displayText: raw['displayText']?.toString() ?? '',
      chunks: chunks,
      isShareMode: raw['isShareMode'] == true,
      shareTitle: raw['shareTitle']?.toString(),
      shareSourceTypeName: raw['shareSourceTypeName']?.toString(),
      shareWasTruncated: raw['shareWasTruncated'] == true,
      isPageFinished: raw['isPageFinished'] == true,
      currentPlayingIndex:
          raw['currentPlayingIndex'] is num ? (raw['currentPlayingIndex'] as num).toInt() : 0,
      positionMs: raw['positionMs'] is num ? (raw['positionMs'] as num).toInt() : 0,
      highlightChunk:
          raw['highlightChunk'] is num ? (raw['highlightChunk'] as num).toInt() : -1,
      highlightSentence:
          raw['highlightSentence'] is num ? (raw['highlightSentence'] as num).toInt() : -1,
      savedAtIso: raw['savedAtIso']?.toString(),
    );
  }
}

/// 輕量單槽持久化儲存（存放於 `getApplicationSupportDirectory()/last_reading_session/`），
/// 採 `.tmp` → rename 原子寫入，確保背景遭系統殺進程後仍可 0 API 恢復最後一頁。
class ReadingSessionStore {
  ReadingSessionStore({this.baseDirectoryOverride});

  static const String _dirName = 'last_reading_session';
  static const String _manifestName = 'last_session.json';

  final Directory? baseDirectoryOverride;

  Future<Directory> getSessionDirectory() async {
    final base = baseDirectoryOverride ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}$_dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 將已生成音訊檔複製進單槽恢復目錄，回傳檔名（如 `chunk_0.wav`）。
  Future<String?> copyChunkAudio({
    required String sourcePath,
    required int chunkIndex,
    required String extension,
  }) async {
    try {
      final src = File(sourcePath);
      if (!await src.exists()) return null;
      final dir = await getSessionDirectory();
      final normalizedExt = extension.startsWith('.') ? extension : '.$extension';
      final fileName = 'chunk_$chunkIndex$normalizedExt';
      final target = File('${dir.path}${Platform.pathSeparator}$fileName');
      final tmp = File('${target.path}.tmp');
      await src.copy(tmp.path);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(target.path);
      return fileName;
    } catch (_) {
      return null;
    }
  }

  /// 回傳槽位內某音訊檔之完整路徑。
  Future<String> resolveChunkAudioPath(String fileName) async {
    final dir = await getSessionDirectory();
    return '${dir.path}${Platform.pathSeparator}$fileName';
  }

  /// 以 `.tmp` 原子寫入最新閱讀會話快照。
  Future<void> save(SavedReadingSession session) async {
    try {
      final dir = await getSessionDirectory();
      final target = File('${dir.path}${Platform.pathSeparator}$_manifestName');
      final tmp = File('${target.path}.tmp');
      final jsonStr = jsonEncode(session.toJson());
      await tmp.writeAsString(jsonStr, flush: true);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(target.path);
    } catch (_) {
      // 忽略快照寫入例外，避免影響正常朗讀流程
    }
  }

  /// 讀取並驗證最後一頁會話（支援半套下載恢復）：
  /// - 整頁播畢：至少須有任一段 WAV 存在，並自動將續播點設回第 0 段 0 ms；
  /// - 播至中途：當前播放段（或尚未起播時第 0 段）WAV 必須存在，其餘遺失段清除 `audioFileName` 供後續預載補抓；
  /// - 若必要 WAV 已遺失或 JSON 損壞，靜默清除並回傳 `null`。
  Future<SavedReadingSession?> loadValidSession() async {
    try {
      final base = baseDirectoryOverride ?? await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}$_dirName');
      if (!await dir.exists()) return null;
      final manifest = File('${dir.path}${Platform.pathSeparator}$_manifestName');
      if (!await manifest.exists()) return null;

      final decoded = jsonDecode(await manifest.readAsString());
      final parsed = SavedReadingSession.fromJson(decoded);
      if (parsed == null || parsed.chunks.isEmpty) {
        await clear();
        return null;
      }

      // 盤點實際存在的 WAV 檔（支援半套下載恢復）
      final sanitizedChunks = <SavedReadingChunk>[];
      var anyAudioExists = false;
      for (final chunk in parsed.chunks) {
        final name = chunk.audioFileName;
        if (name != null && name.isNotEmpty) {
          final safeName = File(name).uri.pathSegments.isNotEmpty
              ? File(name).uri.pathSegments.last
              : name;
          final f = File('${dir.path}${Platform.pathSeparator}$safeName');
          if (await f.exists() && await f.length() > 0) {
            anyAudioExists = true;
            sanitizedChunks.add(chunk.copyWith(audioFileName: safeName));
            continue;
          }
        }
        sanitizedChunks.add(chunk.copyWith(clearAudioFileName: true));
      }

      if (!anyAudioExists) {
        await clear();
        return null;
      }

      if (parsed.isPageFinished) {
        return SavedReadingSession(
          displayText: parsed.displayText,
          chunks: sanitizedChunks,
          isShareMode: parsed.isShareMode,
          shareTitle: parsed.shareTitle,
          shareSourceTypeName: parsed.shareSourceTypeName,
          shareWasTruncated: parsed.shareWasTruncated,
          isPageFinished: true,
          currentPlayingIndex: 0,
          positionMs: 0,
          highlightChunk: 0,
          highlightSentence: 0,
          savedAtIso: parsed.savedAtIso,
        );
      }

      final clampedIdx = parsed.currentPlayingIndex < 0
          ? 0
          : (parsed.currentPlayingIndex >= sanitizedChunks.length
              ? sanitizedChunks.length - 1
              : parsed.currentPlayingIndex);
      if (sanitizedChunks[clampedIdx].audioFileName == null) {
        await clear();
        return null;
      }

      return SavedReadingSession(
        displayText: parsed.displayText,
        chunks: sanitizedChunks,
        isShareMode: parsed.isShareMode,
        shareTitle: parsed.shareTitle,
        shareSourceTypeName: parsed.shareSourceTypeName,
        shareWasTruncated: parsed.shareWasTruncated,
        isPageFinished: false,
        currentPlayingIndex: clampedIdx,
        positionMs: parsed.positionMs < 0 ? 0 : parsed.positionMs,
        highlightChunk: parsed.highlightChunk >= 0 ? parsed.highlightChunk : clampedIdx,
        highlightSentence: parsed.highlightSentence >= 0 ? parsed.highlightSentence : 0,
        savedAtIso: parsed.savedAtIso,
      );
    } catch (_) {
      await clear();
      return null;
    }
  }

  /// 立即清空單槽恢復目錄與所有舊暫存 WAV。
  Future<void> clear() async {
    try {
      final base = baseDirectoryOverride ?? await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}$_dirName');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // 忽略清理例外
    }
  }
}
