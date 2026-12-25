import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/4_tts/audio_sentence_aligner.dart';

Uint8List _buildPcmWavWithPauses({
  int sampleRate = 24000,
  required List<({int durationMs, double amplitude})> segments,
  bool includeExtraJunkChunk = false,
}) {
  final sampleValues = <int>[];
  int phaseIdx = 0;
  for (final seg in segments) {
    final count = (sampleRate * seg.durationMs) ~/ 1000;
    for (int i = 0; i < count; i++) {
      final v = (sin(2 * pi * 220.0 * phaseIdx / sampleRate) * seg.amplitude * 32767).round();
      sampleValues.add(v.clamp(-32768, 32767));
      phaseIdx++;
    }
  }

  final pcmBytes = Uint8List(sampleValues.length * 2);
  final pcmView = ByteData.view(pcmBytes.buffer);
  for (int i = 0; i < sampleValues.length; i++) {
    pcmView.setInt16(i * 2, sampleValues[i], Endian.little);
  }

  final extraChunk = includeExtraJunkChunk
      ? Uint8List.fromList([
          // "JUNK" size 3 (odd byte to verify RIFF 2-byte alignment padding)
          0x4A, 0x55, 0x4E, 0x4B, 0x03, 0x00, 0x00, 0x00, 0x01, 0x02, 0x03, 0x00,
        ])
      : Uint8List(0);

  final fileSize = 4 + 24 + extraChunk.length + 8 + pcmBytes.length;
  final out = BytesBuilder();
  final header = ByteData(12);
  header.setUint8(0, 0x52); // R
  header.setUint8(1, 0x49); // I
  header.setUint8(2, 0x46); // F
  header.setUint8(3, 0x46); // F
  header.setUint32(4, fileSize, Endian.little);
  header.setUint8(8, 0x57); // W
  header.setUint8(9, 0x41); // A
  header.setUint8(10, 0x56); // V
  header.setUint8(11, 0x45); // E
  out.add(header.buffer.asUint8List());

  final fmt = ByteData(24);
  fmt.setUint8(0, 0x66); // f
  fmt.setUint8(1, 0x6D); // m
  fmt.setUint8(2, 0x74); // t
  fmt.setUint8(3, 0x20); // ' '
  fmt.setUint32(4, 16, Endian.little);
  fmt.setUint16(8, 1, Endian.little); // PCM
  fmt.setUint16(10, 1, Endian.little); // mono
  fmt.setUint32(12, sampleRate, Endian.little);
  fmt.setUint32(16, sampleRate * 2, Endian.little);
  fmt.setUint16(20, 2, Endian.little);
  fmt.setUint16(22, 16, Endian.little);
  out.add(fmt.buffer.asUint8List());

  if (extraChunk.isNotEmpty) {
    out.add(extraChunk);
  }

  final dataHdr = ByteData(8);
  dataHdr.setUint8(0, 0x64); // d
  dataHdr.setUint8(1, 0x61); // a
  dataHdr.setUint8(2, 0x74); // t
  dataHdr.setUint8(3, 0x61); // a
  dataHdr.setUint32(4, pcmBytes.length, Endian.little);
  out.add(dataHdr.buffer.asUint8List());
  out.add(pcmBytes);

  return out.toBytes();
}

class _FakeStateWithUnsendableFields {
  final Future<void> unsendableFuture = Future<void>.value();
  final ReceivePort unsendablePort = ReceivePort();
  String label = 'camera_state';

  Future<({Duration? duration, List<Duration> starts})> runInsideNestedClosure(
    Uint8List wavBytes,
    List<String> sentences,
  ) async {
    Future<({Duration? duration, List<Duration> starts})> inner() async {
      // 模擬 _CameraReaderScreenState._prefetchNextChunks 內同層閉包捕獲 this 與不可序列化欄位
      final localCopy = List<String>.from(sentences);
      Future<({Duration? duration, List<Duration> starts})> onAudioReceived() async {
        // 引用 this 迫使父層閉包 Context 持有 _FakeStateWithUnsendableFields（含 Future / ReceivePort）
        expect(label, 'camera_state');
        expect(unsendableFuture, isA<Future<void>>());
        return AudioSentenceAligner.analyzeWavInBackground(wavBytes, localCopy);
      }
      return onAudioReceived();
    }
    return inner();
  }

  void dispose() {
    unsendablePort.close();
  }
}

void main() {
  group('AudioSentenceAligner', () {
    test('snaps boundaries to breath-pause midpoints and handles odd-sized RIFF subchunks', () {
      // Total 6000ms: speech(1900) + pause(300 -> mid 2050) + speech(1700) + pause(300 -> mid 4050) + speech(1800)
      final wav = _buildPcmWavWithPauses(
        includeExtraJunkChunk: true,
        segments: [
          (durationMs: 1900, amplitude: 0.45),
          (durationMs: 300, amplitude: 0.0),
          (durationMs: 1700, amplitude: 0.45),
          (durationMs: 300, amplitude: 0.0),
          (durationMs: 1800, amplitude: 0.45),
        ],
      );

      final duration = AudioSentenceAligner.estimateWavDuration(wav);
      expect(duration, const Duration(milliseconds: 6000));

      final starts = AudioSentenceAligner.align(
        sentences: const ['第一句話有八個字。', '第二句話也有八字。', '第三句話也有八字。'],
        totalDuration: duration!,
        wavBytes: wav,
      );

      expect(starts, hasLength(3));
      expect(starts[0], Duration.zero);
      expect((starts[1].inMilliseconds - 2050).abs(), lessThan(40));
      expect((starts[2].inMilliseconds - 4050).abs(), lessThan(40));
      expect(starts[0] < starts[1] && starts[1] < starts[2], isTrue);
    });

    test('gracefully degrades to proportional timeline for non-WAV bytes', () {
      final fakeMp3 = Uint8List.fromList([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00]);
      expect(AudioSentenceAligner.estimateWavDuration(fakeMp3), isNull);

      final starts = AudioSentenceAligner.align(
        sentences: const ['短短。', '這是一句比較長的句子用來測試權重比例。'],
        totalDuration: const Duration(seconds: 10),
        wavBytes: fakeMp3,
      );

      expect(starts, hasLength(2));
      expect(starts[0], Duration.zero);
      expect(starts[1] > Duration.zero && starts[1] < const Duration(seconds: 10), isTrue);
    });

    test('resolveActiveSentenceIndex maps playback timestamps accurately', () {
      const starts = [
        Duration.zero,
        Duration(milliseconds: 2050),
        Duration(milliseconds: 3900),
      ];
      expect(AudioSentenceAligner.resolveActiveSentenceIndex(starts, Duration.zero), 0);
      expect(AudioSentenceAligner.resolveActiveSentenceIndex(starts, const Duration(milliseconds: 2049)), 0);
      expect(AudioSentenceAligner.resolveActiveSentenceIndex(starts, const Duration(milliseconds: 2050)), 1);
      expect(AudioSentenceAligner.resolveActiveSentenceIndex(starts, const Duration(milliseconds: 3899)), 1);
      expect(AudioSentenceAligner.resolveActiveSentenceIndex(starts, const Duration(milliseconds: 5500)), 2);
    });

    test('analyzeWavInBackground succeeds inside nested closure holding unsendable Future and ReceivePort', () async {
      final holder = _FakeStateWithUnsendableFields();
      addTearDown(holder.dispose);

      final wav = _buildPcmWavWithPauses(
        segments: [
          (durationMs: 1900, amplitude: 0.45),
          (durationMs: 300, amplitude: 0.0),
          (durationMs: 1700, amplitude: 0.45),
          (durationMs: 300, amplitude: 0.0),
          (durationMs: 1800, amplitude: 0.45),
        ],
      );

      final res = await holder.runInsideNestedClosure(
        wav,
        const ['第一句話有八個字。', '第二句話也有八字。', '第三句話也有八字。'],
      );

      expect(res.duration, const Duration(milliseconds: 6000));
      expect(res.starts, hasLength(3));
      expect(res.starts[0], Duration.zero);
      expect((res.starts[1].inMilliseconds - 2050).abs(), lessThan(40));
      expect((res.starts[2].inMilliseconds - 4050).abs(), lessThan(40));
    });
  });
}
