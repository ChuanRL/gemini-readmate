import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemini_readmate/services/4_tts/tts_service.dart';

Uint8List _buildPcmWav({
  required Uint8List pcmData,
  int audioFormat = 1,
  int channels = 1,
  int sampleRate = 24000,
  int bitDepth = 16,
  int fmtChunkSize = 16,
  int? overrideDataSize,
  Uint8List? trailingBytes,
}) {
  final fmtExtraLength = fmtChunkSize - 16;
  final byteRate = sampleRate * channels * (bitDepth ~/ 8);
  final blockAlign = channels * (bitDepth ~/ 8);
  final declaredDataSize = overrideDataSize ?? pcmData.length;
  final extraTail = trailingBytes ?? Uint8List(0);
  final riffPayloadSize = 4 + (8 + fmtChunkSize) + (8 + pcmData.length) + extraTail.length;

  final builder = BytesBuilder();
  final header = ByteData(12);
  header.setUint32(4, riffPayloadSize, Endian.little);
  final riffHeader = header.buffer.asUint8List();
  riffHeader.setRange(0, 4, ascii.encode('RIFF'));
  riffHeader.setRange(8, 12, ascii.encode('WAVE'));
  builder.add(riffHeader);

  final fmt = ByteData(8 + fmtChunkSize);
  fmt.setUint32(4, fmtChunkSize, Endian.little);
  fmt.setUint16(8, audioFormat, Endian.little);
  fmt.setUint16(10, channels, Endian.little);
  fmt.setUint32(12, sampleRate, Endian.little);
  fmt.setUint32(16, byteRate, Endian.little);
  fmt.setUint16(20, blockAlign, Endian.little);
  fmt.setUint16(22, bitDepth, Endian.little);
  for (int i = 0; i < fmtExtraLength; i++) {
    fmt.setUint8(24 + i, 0);
  }
  final fmtBytes = fmt.buffer.asUint8List();
  fmtBytes.setRange(0, 4, ascii.encode('fmt '));
  builder.add(fmtBytes);

  final dataHeader = ByteData(8);
  dataHeader.setUint32(4, declaredDataSize, Endian.little);
  final dataHeaderBytes = dataHeader.buffer.asUint8List();
  dataHeaderBytes.setRange(0, 4, ascii.encode('data'));
  builder.add(dataHeaderBytes);
  builder.add(pcmData);

  if (extraTail.isNotEmpty) {
    builder.add(extraTail);
  }

  return builder.toBytes();
}

Uint8List _buildC2paChunk(int payloadSize) {
  final header = ByteData(8);
  header.setUint32(4, payloadSize, Endian.little);
  final headerBytes = header.buffer.asUint8List();
  headerBytes.setRange(0, 4, ascii.encode('C2PA'));

  final payload = Uint8List(payloadSize);
  for (int i = 0; i < payloadSize; i++) {
    payload[i] = i & 0xFF;
  }

  final builder = BytesBuilder();
  builder.add(headerBytes);
  builder.add(payload);
  return builder.toBytes();
}

void main() {
  group('TtsService.normalizeAudio', () {
    test('PCM starting with 0xFF 0xFF is wrapped as single WAV and not misdetected as MP3', () {
      final rawPcm = Uint8List.fromList([0xFF, 0xFF, 0x00, 0x00, 0x10, 0x00, 0xEF, 0xFF]);

      final result = TtsService.normalizeAudio(rawPcm, 'audio/L16;codec=pcm;rate=24000');

      expect(result.mimeType, 'audio/wav');
      expect(result.bytes.length, 44 + rawPcm.length);
      expect(ascii.decode(result.bytes.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(result.bytes.sublist(8, 12)), 'WAVE');
      expect(ByteData.sublistView(result.bytes).getUint32(24, Endian.little), 24000);
      expect(result.bytes.sublist(44), rawPcm);
    });

    test('PCM starting with valid 4-byte MP3 frame header still outputs WAV when mimeType is L16 PCM', () {
      final rawPcm = Uint8List.fromList([0xFF, 0xFB, 0x90, 0x00, 0x00, 0x00]);

      final result = TtsService.normalizeAudio(rawPcm, 'audio/L16;codec=pcm;rate=24000');

      expect(result.mimeType, 'audio/wav');
      expect(result.bytes.length, 44 + rawPcm.length);
      expect(ascii.decode(result.bytes.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(result.bytes.sublist(8, 12)), 'WAVE');
      expect(ByteData.sublistView(result.bytes).getUint32(24, Endian.little), 24000);
      expect(ByteData.sublistView(result.bytes).getUint32(40, Endian.little), rawPcm.length);
      expect(result.bytes.sublist(44), rawPcm);
    });

    test('WAV with trailing 6024-byte C2PA chunk is cleaned to a 44-byte header PCM WAV', () {
      final pcmData = Uint8List.fromList(List.generate(64, (i) => i));
      final c2paChunk = _buildC2paChunk(6016); // 8-byte header + 6016-byte payload = 6024 bytes
      expect(c2paChunk.length, 6024);

      final dirtyWav = _buildPcmWav(
        pcmData: pcmData,
        sampleRate: 24000,
        trailingBytes: c2paChunk,
      );

      final result = TtsService.normalizeAudio(dirtyWav, 'audio/wav');
      final bdata = ByteData.sublistView(result.bytes);

      expect(result.mimeType, 'audio/wav');
      expect(result.bytes.length, 44 + pcmData.length);
      expect(ascii.decode(result.bytes.sublist(0, 4)), 'RIFF');
      expect(bdata.getUint32(4, Endian.little), 36 + pcmData.length);
      expect(ascii.decode(result.bytes.sublist(8, 12)), 'WAVE');
      expect(bdata.getUint32(16, Endian.little), 16);
      expect(bdata.getUint32(24, Endian.little), 24000);
      expect(bdata.getUint32(40, Endian.little), pcmData.length);
      expect(result.bytes.sublist(44), pcmData);
    });

    test('PCM WAV with 18-byte fmt chunk is normalized to clean 44-byte WAV', () {
      final pcmData = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      final wav18 = _buildPcmWav(
        pcmData: pcmData,
        fmtChunkSize: 18,
        sampleRate: 16000,
        trailingBytes: _buildC2paChunk(6016),
      );

      final result = TtsService.normalizeAudio(wav18, 'audio/wav');
      final bdata = ByteData.sublistView(result.bytes);

      expect(result.mimeType, 'audio/wav');
      expect(result.bytes.length, 44 + pcmData.length);
      expect(bdata.getUint32(16, Endian.little), 16);
      expect(bdata.getUint32(24, Endian.little), 16000);
      expect(result.bytes.sublist(44), pcmData);
    });

    test('Malformed or non-PCM WAV falls back conservatively to original bytes', () {
      final pcmData = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);

      final unknownLengthWav = _buildPcmWav(
        pcmData: pcmData,
        overrideDataSize: 0xFFFFFFFF,
      );
      final unknownResult = TtsService.normalizeAudio(unknownLengthWav, 'audio/wav');
      expect(unknownResult.mimeType, 'audio/wav');
      expect(unknownResult.bytes, unknownLengthWav);

      final truncatedWav = _buildPcmWav(
        pcmData: pcmData,
        overrideDataSize: 9999,
      );
      final truncatedResult = TtsService.normalizeAudio(truncatedWav, 'audio/wav');
      expect(truncatedResult.mimeType, 'audio/wav');
      expect(truncatedResult.bytes, truncatedWav);

      final floatWav = _buildPcmWav(
        pcmData: pcmData,
        audioFormat: 3,
      );
      final floatResult = TtsService.normalizeAudio(floatWav, 'audio/wav');
      expect(floatResult.mimeType, 'audio/wav');
      expect(floatResult.bytes, floatWav);
    });

    test('Standard OGG and ID3 MP3 payloads are not wrapped with a WAV header', () {
      final oggBytes = Uint8List.fromList([...ascii.encode('OggS'), 0, 2, 0, 0]);
      final oggResult = TtsService.normalizeAudio(oggBytes, 'audio/ogg');
      expect(oggResult.mimeType, 'audio/ogg');
      expect(oggResult.bytes, oggBytes);

      final id3Mp3Bytes = Uint8List.fromList([...ascii.encode('ID3'), 3, 0, 0, 0]);
      final mp3Result = TtsService.normalizeAudio(id3Mp3Bytes, 'audio/mpeg');
      expect(mp3Result.mimeType, 'audio/mpeg');
      expect(mp3Result.bytes, id3Mp3Bytes);
    });

    test('Raw PCM honors channels=2 and safely falls back to 1 when channels<=0', () {
      final rawPcm = Uint8List.fromList([0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00]);

      final stereoResult = TtsService.normalizeAudio(
        rawPcm,
        'audio/L16;codec=pcm;rate=24000;channels=2',
      );
      final stereoData = ByteData.sublistView(stereoResult.bytes);
      expect(stereoResult.mimeType, 'audio/wav');
      expect(stereoResult.bytes.length, 44 + rawPcm.length);
      expect(stereoData.getUint16(22, Endian.little), 2);
      expect(stereoData.getUint32(24, Endian.little), 24000);
      expect(stereoData.getUint32(28, Endian.little), 24000 * 2 * 2);
      expect(stereoData.getUint16(32, Endian.little), 4);
      expect(stereoData.getUint16(34, Endian.little), 16);

      final invalidChannelResult = TtsService.normalizeAudio(
        rawPcm,
        'audio/L16;codec=pcm;rate=16000;channels=0',
      );
      final invalidData = ByteData.sublistView(invalidChannelResult.bytes);
      expect(invalidData.getUint16(22, Endian.little), 1);
      expect(invalidData.getUint32(24, Endian.little), 16000);
    });
  });

  group('TtsService.hasMp3Header', () {
    test('validates strict 4-byte MPEG frame header and ID3 tag', () {
      expect(TtsService.hasMp3Header(Uint8List.fromList([0xFF, 0xFF, 0x00, 0x00])), isFalse);
      expect(TtsService.hasMp3Header(Uint8List.fromList([0xFF, 0xFB])), isFalse);
      expect(TtsService.hasMp3Header(Uint8List.fromList([0xFF, 0xFB, 0x90, 0x02])), isFalse);
      expect(TtsService.hasMp3Header(Uint8List.fromList([0xFF, 0xFB, 0x90, 0x00])), isTrue);
      expect(TtsService.hasMp3Header(Uint8List.fromList([...ascii.encode('ID3'), 4])), isTrue);
    });
  });

  group('TtsService.buildRequestPayload', () {
    test('3.8+ TTS uses speechMetadata.style and keeps pure text in parts[0].text', () {
      final payload = TtsService.buildRequestPayload(
        modelName: 'gemini-3.8-flash-tts',
        chunkText: 'Good morning, everyone.',
        userPrompt: '  Read with an England accent at 0.9x speed.  ',
      );

      final contents = payload['contents'] as List<dynamic>;
      final parts = contents[0]['parts'] as List<dynamic>;
      final part = parts[0] as Map<String, dynamic>;

      expect(part['text'], 'Good morning, everyone.');
      expect(part['speechMetadata'], {'style': 'Read with an England accent at 0.9x speed.'});
      final genConfig = payload['generationConfig'] as Map<String, dynamic>;
      expect(genConfig['responseModalities'], ['AUDIO']);
      expect(genConfig.containsKey('thinkingConfig'), isFalse);
    });

    test('3.8+ TTS omits speechMetadata when userPrompt is blank', () {
      final payload = TtsService.buildRequestPayload(
        modelName: 'gemini-3.8-flash-lite-tts',
        chunkText: 'Hello world.',
        userPrompt: '   ',
      );

      final contents = payload['contents'] as List<dynamic>;
      final parts = contents[0]['parts'] as List<dynamic>;
      final part = parts[0] as Map<String, dynamic>;

      expect(part['text'], 'Hello world.');
      expect(part.containsKey('speechMetadata'), isFalse);
    });

    test('2.5 and 3.1 TTS keep legacy inline instruction without speechMetadata', () {
      for (final model in ['gemini-3.1-flash-tts-preview', 'gemini-2.5-flash-tts']) {
        final payload = TtsService.buildRequestPayload(
          modelName: model,
          chunkText: 'Story sentence.',
          userPrompt: 'Style prompt',
        );

        final contents = payload['contents'] as List<dynamic>;
        final parts = contents[0]['parts'] as List<dynamic>;
        final part = parts[0] as Map<String, dynamic>;

        expect(part.containsKey('speechMetadata'), isFalse, reason: model);
        expect(part['text'], contains('Style preferences: Style prompt'), reason: model);
        expect(part['text'], endsWith('Text to read:\nStory sentence.'), reason: model);
      }
    });
  });
}
