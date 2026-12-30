import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/reading_session_store.dart';

void main() {
  late Directory tempBase;
  late ReadingSessionStore store;

  setUp(() async {
    tempBase = await Directory.systemTemp.createTemp('readmate_session_test_');
    store = ReadingSessionStore(baseDirectoryOverride: tempBase);
  });

  tearDown(() async {
    if (await tempBase.exists()) {
      await tempBase.delete(recursive: true);
    }
  });

  test('saves, copies WAV, and restores mid-playback and half-downloaded sessions', () async {
    final srcWav = File('${tempBase.path}${Platform.pathSeparator}tmp_chunk_0.wav');
    await srcWav.writeAsBytes(List<int>.filled(64, 1));

    final savedName = await store.copyChunkAudio(
      sourcePath: srcWav.path,
      chunkIndex: 0,
      extension: '.wav',
    );
    expect(savedName, 'chunk_0.wav');

    await store.save(
      SavedReadingSession(
        displayText: '第一句。第二句。\n\n第三句。',
        isShareMode: true,
        shareTitle: '測試故事',
        shareSourceTypeName: 'url',
        shareWasTruncated: true,
        isPageFinished: false,
        currentPlayingIndex: 0,
        positionMs: 4200,
        highlightChunk: 0,
        highlightSentence: 1,
        chunks: const [
          SavedReadingChunk(
            text: '第一句。第二句。',
            sentences: ['第一句。', '第二句。'],
            paragraphBreakAfterIndices: {0},
            isEndOfBlock: false,
            audioFileName: 'chunk_0.wav',
            sentenceStartsMs: [0, 2100],
            audioDurationMs: 6000,
          ),
          // 半套下載：chunk_1 尚未下載完成
          SavedReadingChunk(
            text: '第三句。',
            sentences: ['第三句。'],
            paragraphBreakAfterIndices: {},
            isEndOfBlock: true,
          ),
        ],
      ),
    );

    final restored = await store.loadValidSession();
    expect(restored, isNotNull);
    expect(restored!.displayText, '第一句。第二句。\n\n第三句。');
    expect(restored.shareTitle, '測試故事');
    expect(restored.shareWasTruncated, isTrue);
    expect(restored.currentPlayingIndex, 0);
    expect(restored.positionMs, 4200);
    expect(restored.highlightSentence, 1);
    expect(restored.chunks[0].audioFileName, 'chunk_0.wav');
    expect(restored.chunks[1].audioFileName, isNull);
  });

  test('resets finished session to chunk 0 at 0 ms and drops session if active WAV is missing', () async {
    final srcWav = File('${tempBase.path}${Platform.pathSeparator}tmp_chunk_0.wav');
    await srcWav.writeAsBytes(List<int>.filled(64, 2));
    await store.copyChunkAudio(sourcePath: srcWav.path, chunkIndex: 0, extension: '.wav');

    await store.save(
      const SavedReadingSession(
        displayText: '完讀測試。',
        isShareMode: false,
        shareWasTruncated: false,
        isPageFinished: true,
        currentPlayingIndex: 0,
        positionMs: 5000,
        highlightChunk: -1,
        highlightSentence: -1,
        chunks: [
          SavedReadingChunk(
            text: '完讀測試。',
            sentences: ['完讀測試。'],
            paragraphBreakAfterIndices: {},
            isEndOfBlock: true,
            audioFileName: 'chunk_0.wav',
          ),
        ],
      ),
    );

    final finished = await store.loadValidSession();
    expect(finished, isNotNull);
    expect(finished!.isPageFinished, isTrue);
    expect(finished.currentPlayingIndex, 0);
    expect(finished.positionMs, 0);

    // 缺失當前 chunk WAV 時應靜默清理並回傳 null
    await store.save(
      const SavedReadingSession(
        displayText: '缺檔測試。',
        isShareMode: false,
        shareWasTruncated: false,
        isPageFinished: false,
        currentPlayingIndex: 0,
        positionMs: 1200,
        highlightChunk: 0,
        highlightSentence: 0,
        chunks: [
          SavedReadingChunk(
            text: '缺檔測試。',
            sentences: ['缺檔測試。'],
            paragraphBreakAfterIndices: {},
            isEndOfBlock: true,
            audioFileName: 'missing_chunk.wav',
          ),
        ],
      ),
    );
    expect(await store.loadValidSession(), isNull);
    final dir = Directory('${tempBase.path}${Platform.pathSeparator}last_reading_session');
    expect(await dir.exists(), isFalse);
  });
}
