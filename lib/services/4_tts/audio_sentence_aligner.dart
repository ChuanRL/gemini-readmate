import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

class _PcmWavInfo {
  final int sampleRate;
  final int channels;
  final int dataStart;
  final int dataSize;

  const _PcmWavInfo({
    required this.sampleRate,
    required this.channels,
    required this.dataStart,
    required this.dataSize,
  });

  int get totalSamples => dataSize ~/ (channels * 2);

  Duration get duration {
    final us = (totalSamples * 1000000) ~/ sampleRate;
    return Duration(microseconds: us);
  }
}

class _SilenceInterval {
  final double midMs;
  final double durationMs;
  final double minRms;

  const _SilenceInterval({
    required this.midMs,
    required this.durationMs,
    required this.minRms,
  });
}

/// 純 Dart 本地 WAV 換氣停頓對齊與標點加權比例備援演算法（零 API 消耗）
class AudioSentenceAligner {
  static const int _frameMs = 20;
  static const int _minSilenceFrames = 5; // >= 100ms

  static final RegExp _cjkChar = RegExp(
    r'[\u4E00-\u9FFF\u3400-\u4DBF\u3040-\u30FF\uAC00-\uD7AF\u3100-\u312F]',
  );
  static final RegExp _digitChar = RegExp(r'[0-9]');
  static final RegExp _internalPause = RegExp(r'[,，、;；:：—─…]');
  static final RegExp _wordChar = RegExp(r'[^\s.,!?;:\u3000-\u303F\uFF00-\uFFEF]');

  /// 動態掃描 RIFF/WAVE 子區塊（處理奇數 byte 對齊，不寫死 44-byte 偏移），
  /// 僅接受未壓縮 16-bit PCM（audioFormat == 1）。
  static _PcmWavInfo? _parsePcmWav(Uint8List bytes) {
    if (bytes.length < 12) return null;
    if (bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46 ||
        bytes[8] != 0x57 ||
        bytes[9] != 0x41 ||
        bytes[10] != 0x56 ||
        bytes[11] != 0x45) {
      return null;
    }

    final bdata = ByteData.sublistView(bytes);
    int offset = 12;
    int? audioFormat;
    int? channels;
    int? sampleRate;
    int? bitDepth;
    int? dataStart;
    int? dataSize;

    while (offset + 8 <= bytes.length) {
      final id0 = bytes[offset];
      final id1 = bytes[offset + 1];
      final id2 = bytes[offset + 2];
      final id3 = bytes[offset + 3];
      final chunkSize = bdata.getUint32(offset + 4, Endian.little);
      final payloadStart = offset + 8;
      final remaining = bytes.length - payloadStart;

      if (chunkSize == 0xFFFFFFFF || chunkSize > remaining) {
        return null;
      }

      // "fmt "
      if (id0 == 0x66 && id1 == 0x6D && id2 == 0x74 && id3 == 0x20) {
        if (chunkSize < 16) return null;
        audioFormat = bdata.getUint16(payloadStart, Endian.little);
        channels = bdata.getUint16(payloadStart + 2, Endian.little);
        sampleRate = bdata.getUint32(payloadStart + 4, Endian.little);
        bitDepth = bdata.getUint16(payloadStart + 14, Endian.little);
      } else if (id0 == 0x64 && id1 == 0x61 && id2 == 0x74 && id3 == 0x61) {
        // "data"
        if (chunkSize == 0) return null;
        dataStart = payloadStart;
        dataSize = chunkSize;
      }

      offset = payloadStart + chunkSize + (chunkSize & 1);
    }

    if (audioFormat != 1 ||
        bitDepth != 16 ||
        channels == null ||
        channels <= 0 ||
        sampleRate == null ||
        sampleRate <= 0 ||
        dataStart == null ||
        dataSize == null ||
        dataSize <= 0 ||
        dataStart + dataSize > bytes.length) {
      return null;
    }

    final frameBytes = channels * 2;
    if (dataSize < frameBytes) return null;

    return _PcmWavInfo(
      sampleRate: sampleRate,
      channels: channels,
      dataStart: dataStart,
      dataSize: dataSize,
    );
  }

  /// 由合法 16-bit PCM WAV 動態計算精確音訊總長度；非 WAV 或損毀回傳 null
  static Duration? estimateWavDuration(Uint8List wavBytes) {
    final info = _parsePcmWav(wavBytes);
    return info?.duration;
  }

  static double _sentenceWeight(String sentence, {required bool isLast}) {
    double weight = 0.0;
    for (final rune in sentence.runes) {
      final ch = String.fromCharCode(rune);
      if (_cjkChar.hasMatch(ch)) {
        weight += 1.0;
      } else if (_digitChar.hasMatch(ch)) {
        weight += 0.9;
      } else if (_internalPause.hasMatch(ch)) {
        weight += 0.8;
      } else if (_wordChar.hasMatch(ch)) {
        weight += 0.38;
      }
    }
    if (!isLast) {
      weight += sentence.trimRight().endsWith('…') || sentence.trimRight().endsWith('...')
          ? 1.8
          : 2.2;
    }
    return weight < 1.0 ? 1.0 : weight;
  }

  static List<double> _computeIdealBoundariesMs(List<String> sentences, double totalMs) {
    final weights = <double>[
      for (int i = 0; i < sentences.length; i++)
        _sentenceWeight(sentences[i], isLast: i == sentences.length - 1),
    ];
    final totalWeight = weights.fold<double>(0.0, (a, b) => a + b);
    final ideal = <double>[];
    double cumulative = 0.0;
    for (int i = 0; i < sentences.length - 1; i++) {
      cumulative += weights[i];
      ideal.add(totalMs * (cumulative / totalWeight));
    }
    return ideal;
  }

  static List<_SilenceInterval> _detectSilenceIntervals(Uint8List bytes, _PcmWavInfo info) {
    final bdata = ByteData.sublistView(bytes);
    final frameSamples = max(1, (info.sampleRate * _frameMs / 1000.0).round());
    final totalSamples = info.totalSamples;
    final frameCount = totalSamples ~/ frameSamples;
    if (frameCount < _minSilenceFrames + 2) return const [];

    final frameBytes = info.channels * 2;
    final rmsList = List<double>.filled(frameCount, 0.0);

    for (int f = 0; f < frameCount; f++) {
      double sumSq = 0.0;
      int count = 0;
      final startSample = f * frameSamples;
      final endSample = min(startSample + frameSamples, totalSamples);
      for (int s = startSample; s < endSample; s++) {
        final sampleOffset = info.dataStart + s * frameBytes;
        double mono = 0.0;
        for (int c = 0; c < info.channels; c++) {
          mono += bdata.getInt16(sampleOffset + c * 2, Endian.little) / 32768.0;
        }
        mono /= info.channels;
        sumSq += mono * mono;
        count++;
      }
      rmsList[f] = count > 0 ? sqrt(sumSq / count) : 0.0;
    }

    final sorted = List<double>.from(rmsList)..sort();
    final p10 = sorted[(sorted.length * 0.10).floor().clamp(0, sorted.length - 1)];
    final p75 = sorted[(sorted.length * 0.75).floor().clamp(0, sorted.length - 1)];
    if (p75 < 0.015) return const [];

    final rawThresh = max(p10 * 2.2, p75 * 0.16);
    final upperThresh = max(0.004, min(0.035, p75 * 0.25));
    final silenceThresh = rawThresh.clamp(0.004, upperThresh);

    final intervals = <_SilenceInterval>[];
    int? runStart;
    double runMinRms = 1.0;

    for (int f = 0; f < frameCount; f++) {
      final v = rmsList[f];
      if (v <= silenceThresh) {
        if (runStart == null) {
          runStart = f;
          runMinRms = v;
        } else if (v < runMinRms) {
          runMinRms = v;
        }
      } else if (runStart != null) {
        final runLen = f - runStart;
        // 排除檔案開頭靜音，僅收錄句子之間的換氣停頓
        if (runLen >= _minSilenceFrames && runStart > 0) {
          final midMs = ((runStart + f) / 2.0) * _frameMs;
          intervals.add(_SilenceInterval(
            midMs: midMs,
            durationMs: runLen * _frameMs.toDouble(),
            minRms: runMinRms,
          ));
        }
        runStart = null;
      }
    }

    return intervals;
  }

  /// 對齊每句起播時間（長度等於 sentences.length，首項必為 Duration.zero，單調遞增）
  static List<Duration> align({
    required List<String> sentences,
    required Duration totalDuration,
    Uint8List? wavBytes,
  }) {
    final count = sentences.length;
    if (count == 0) return const [];
    if (count == 1) return const [Duration.zero];
    final totalMs = totalDuration.inMicroseconds / 1000.0;
    if (totalMs <= 0) {
      return List<Duration>.filled(count, Duration.zero);
    }

    final idealMs = _computeIdealBoundariesMs(sentences, totalMs);
    List<_SilenceInterval> silences = const [];
    double silenceThreshForScore = 0.035;

    if (wavBytes != null) {
      final info = _parsePcmWav(wavBytes);
      if (info != null) {
        silences = _detectSilenceIntervals(wavBytes, info);
      }
    }

    final starts = <Duration>[Duration.zero];
    final usedIndices = <int>{};
    double prevBoundMs = 0.0;

    for (int k = 0; k < idealMs.length; k++) {
      final target = idealMs[k];
      final prevIdeal = k == 0 ? 0.0 : idealMs[k - 1];
      final nextIdeal = k == idealMs.length - 1 ? totalMs : idealMs[k + 1];
      final maxFallbackMs = max(prevBoundMs, totalMs - (count - k - 1) * 50.0);

      double chosenMs = target.clamp(prevBoundMs, maxFallbackMs);

      if (silences.isNotEmpty) {
        final leftRadius = min(2200.0, (target - prevIdeal) * 0.45);
        final rightRadius = min(2200.0, (nextIdeal - target) * 0.45);
        final winStart = max(prevBoundMs + 120.0, target - leftRadius);
        final winEnd = min(totalMs - 120.0, target + rightRadius);

        int bestIdx = -1;
        double bestScore = double.negativeInfinity;

        for (int sIdx = 0; sIdx < silences.length; sIdx++) {
          if (usedIndices.contains(sIdx)) continue;
          final iv = silences[sIdx];
          if (iv.midMs < winStart || iv.midMs > winEnd) continue;
          final durBonus = (iv.durationMs / 100.0).clamp(1.0, 6.0);
          final distPenalty = (iv.midMs - target).abs() / 800.0;
          final rmsPenalty = (iv.minRms / silenceThreshForScore) * 0.4;
          final score = durBonus - distPenalty - rmsPenalty;
          if (score > bestScore) {
            bestScore = score;
            bestIdx = sIdx;
          }
        }

        if (bestIdx >= 0) {
          usedIndices.add(bestIdx);
          final lower = min(totalMs, prevBoundMs + 100.0);
          chosenMs = silences[bestIdx].midMs.clamp(lower, totalMs);
        } else {
          final lower = min(maxFallbackMs, prevBoundMs + 100.0);
          chosenMs = target.clamp(lower, maxFallbackMs);
        }
      }

      prevBoundMs = chosenMs;
      starts.add(Duration(microseconds: (chosenMs * 1000.0).round()));
    }

    return starts;
  }

  /// 於獨立 Isolate 計算 WAV 時長與換氣停頓句首時間：
  /// 必須位於 static 函式內呼叫 Isolate.run，物理隔絕呼叫端實例方法／State 詞法 Context。
  static Future<({Duration? duration, List<Duration> starts})>
      analyzeWavInBackground(
    Uint8List wavBytes,
    List<String> sentences,
  ) {
    final safeSentences = List<String>.from(sentences);
    return Isolate.run(() {
      final dur = estimateWavDuration(wavBytes);
      if (dur == null) {
        return (
          duration: null,
          starts: List<Duration>.filled(safeSentences.length, Duration.zero),
        );
      }
      return (
        duration: dur,
        starts: align(
          sentences: safeSentences,
          totalDuration: dur,
          wavBytes: wavBytes,
        ),
      );
    });
  }

  /// 依目前播放位置查詢對應句索引
  static int resolveActiveSentenceIndex(List<Duration> starts, Duration position) {
    if (starts.isEmpty || position < starts.first) return 0;
    for (int i = starts.length - 1; i >= 0; i--) {
      if (position >= starts[i]) return i;
    }
    return 0;
  }
}
