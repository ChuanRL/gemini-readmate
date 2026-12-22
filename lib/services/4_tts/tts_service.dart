import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../core/gemini_api_client.dart';
import '../model_selector_service.dart';

class TtsService {
  static Uint8List _addWavHeader(Uint8List pcmData, int sampleRate, int channels, int bitDepth) {
    int byteRate = sampleRate * channels * (bitDepth ~/ 8);
    int dataSize = pcmData.length;
    int fileSize = dataSize + 36;
    
    final header = Uint8List(44);
    final bdata = ByteData.view(header.buffer);
    
    // "RIFF"
    header.setRange(0, 4, [82, 73, 70, 70]);
    bdata.setUint32(4, fileSize, Endian.little);
    // "WAVE"
    header.setRange(8, 12, [87, 65, 86, 69]);
    // "fmt "
    header.setRange(12, 16, [102, 109, 116, 32]);
    bdata.setUint32(16, 16, Endian.little); // subchunk1size (16 for PCM)
    bdata.setUint16(20, 1, Endian.little); // audioFormat (1 for PCM)
    bdata.setUint16(22, channels, Endian.little); // numChannels
    bdata.setUint32(24, sampleRate, Endian.little); // sampleRate
    bdata.setUint32(28, byteRate, Endian.little); // byteRate
    bdata.setUint16(32, channels * (bitDepth ~/ 8), Endian.little); // blockAlign
    bdata.setUint16(34, bitDepth, Endian.little); // bitsPerSample
    // "data"
    header.setRange(36, 40, [100, 97, 116, 97]);
    bdata.setUint32(40, dataSize, Endian.little);
    
    final result = BytesBuilder();
    result.add(header);
    result.add(pcmData);
    return result.toBytes();
  }

  static bool _hasWavHeader(Uint8List bytes) {
    return bytes.length >= 12 &&
        bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 && // RIFF
        bytes[8] == 0x57 && bytes[9] == 0x41 && bytes[10] == 0x56 && bytes[11] == 0x45; // WAVE
  }

  @visibleForTesting
  static bool hasMp3Header(Uint8List bytes) {
    if (bytes.length >= 3 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      return true; // ID3
    }
    if (bytes.length >= 4) {
      final b0 = bytes[0];
      final b1 = bytes[1];
      final b2 = bytes[2];
      final b3 = bytes[3];
      final hasSync = b0 == 0xFF && (b1 & 0xE0) == 0xE0; // 11-bit frame sync
      final versionBits = (b1 >> 3) & 0x03; // 01 reserved
      final layerBits = (b1 >> 1) & 0x03; // 00 reserved
      final bitrateIndex = (b2 >> 4) & 0x0F; // 0000 free, 1111 bad
      final sampleRateIndex = (b2 >> 2) & 0x03; // 11 reserved
      final emphasisBits = b3 & 0x03; // 10 reserved
      if (hasSync &&
          versionBits != 0x01 &&
          layerBits != 0x00 &&
          bitrateIndex != 0x00 &&
          bitrateIndex != 0x0F &&
          sampleRateIndex != 0x03 &&
          emphasisBits != 0x02) {
        return true;
      }
    }
    return false;
  }

  static bool _hasOggHeader(Uint8List bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53; // OggS
  }

  /// 解析 RIFF/WAVE 子區塊，僅保留 fmt (PCM) 與精確長度的 data 區塊重建 44-byte WAV；
  /// 若遇到非 PCM、異常長度或結構不完整則保守回傳 null，由呼叫端維持原樣。
  static Uint8List? _rebuildCleanPcmWav(Uint8List rawBytes) {
    if (!_hasWavHeader(rawBytes)) return null;

    final bdata = ByteData.sublistView(rawBytes);
    int offset = 12;

    int? audioFormat;
    int? channels;
    int? sampleRate;
    int? bitDepth;
    int? dataStart;
    int? dataSize;

    while (offset + 8 <= rawBytes.length) {
      final id0 = rawBytes[offset];
      final id1 = rawBytes[offset + 1];
      final id2 = rawBytes[offset + 2];
      final id3 = rawBytes[offset + 3];
      final chunkSize = bdata.getUint32(offset + 4, Endian.little);
      final payloadStart = offset + 8;
      final remaining = rawBytes.length - payloadStart;

      // 明確排除 0xFFFFFFFF 與越界長度，保守維持原樣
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

      // RIFF 子區塊依 2-byte 對齊
      offset = payloadStart + chunkSize + (chunkSize & 1);
    }

    if (audioFormat != 1 ||
        channels == null ||
        channels <= 0 ||
        sampleRate == null ||
        sampleRate <= 0 ||
        bitDepth == null ||
        bitDepth <= 0 ||
        bitDepth % 8 != 0 ||
        dataStart == null ||
        dataSize == null ||
        dataSize == 0xFFFFFFFF ||
        dataSize <= 0 ||
        dataStart + dataSize > rawBytes.length) {
      return null;
    }

    final pcmData = Uint8List.sublistView(rawBytes, dataStart, dataStart + dataSize);
    return _addWavHeader(pcmData, sampleRate, channels, bitDepth);
  }

  static Uint8List _wrapRawPcm(Uint8List rawBytes, String rawMimeType) {
    int sampleRate = 24000;
    final rateMatch = RegExp(r'rate=(\d+)', caseSensitive: false).firstMatch(rawMimeType);
    if (rateMatch != null) {
      sampleRate = int.tryParse(rateMatch.group(1)!) ?? 24000;
    }
    int channels = 1;
    final channelsMatch = RegExp(r'channels=(\d+)', caseSensitive: false).firstMatch(rawMimeType);
    if (channelsMatch != null) {
      final parsedChannels = int.tryParse(channelsMatch.group(1)!);
      if (parsedChannels != null && parsedChannels > 0) {
        channels = parsedChannels;
      }
    }
    return _addWavHeader(rawBytes, sampleRate, channels, 16);
  }

  /// 依 TTS 模型世代建構原生請求內容：
  /// - 3.8+：純文字放 parts[0].text，非空風格指令放 parts[0].speechMetadata.style（避免被唸出）
  /// - 3.8 以下或無版號：維持既有內嵌指令格式，不帶 speechMetadata
  @visibleForTesting
  static Map<String, dynamic> buildRequestPayload({
    required String modelName,
    required String chunkText,
    required String userPrompt,
  }) {
    final int? semVerKey = ModelSelectorService.resolveSemVerKey(modelName);
    final bool useSpeechMetadata = semVerKey != null && semVerKey >= 30800;
    final String trimmedPrompt = userPrompt.trim();

    final Map<String, dynamic> part;
    if (useSpeechMetadata) {
      part = {'text': chunkText};
      if (trimmedPrompt.isNotEmpty) {
        part['speechMetadata'] = {'style': trimmedPrompt};
      }
    } else {
      const baseInstruction =
          'You are a dedicated voice reader. Read aloud the exact original text provided in "Text to read". Preserve the original language and words perfectly. Your sole task is to generate the spoken audio for this text. Style preferences: ';
      part = {
        'text': '$baseInstruction$userPrompt\n\nText to read:\n$chunkText',
      };
    }

    return {
      'contents': [
        {
          'role': 'user',
          'parts': [part],
        }
      ],
      'generationConfig': {
        'responseModalities': ['AUDIO'],
        'speechConfig': {
          'voiceConfig': {
            'prebuiltVoiceConfig': {
              'voiceName': 'Puck',
            }
          }
        }
      },
    };
  }

  /// 依二進位檔頭與 mimeType 正規化音訊輸出：
  /// 1. 標準 PCM WAV 剔除尾端非音訊區塊（如 C2PA），異常長度則保守維持原樣
  /// 2. 優先依 mimeType（pcm / l16）補上單次 WAV 檔頭，避免負值樣本誤判為 MP3
  /// 3. 其餘依 OGG / ID3 / 嚴格 4-byte MPEG Frame Header / MP3 mimeType 判斷
  @visibleForTesting
  static ({Uint8List bytes, String mimeType}) normalizeAudio(Uint8List rawBytes, String rawMimeType) {
    final lowerMime = rawMimeType.toLowerCase();

    if (_hasWavHeader(rawBytes)) {
      final cleanWav = _rebuildCleanPcmWav(rawBytes);
      return (bytes: cleanWav ?? rawBytes, mimeType: 'audio/wav');
    }
    if (lowerMime.contains('pcm') || lowerMime.contains('l16')) {
      return (bytes: _wrapRawPcm(rawBytes, rawMimeType), mimeType: 'audio/wav');
    }
    if (_hasOggHeader(rawBytes) || lowerMime.contains('ogg')) {
      return (bytes: rawBytes, mimeType: 'audio/ogg');
    }
    if (hasMp3Header(rawBytes) || lowerMime.contains('mpeg') || lowerMime.contains('mp3')) {
      return (bytes: rawBytes, mimeType: 'audio/mpeg');
    }

    return (bytes: _wrapRawPcm(rawBytes, rawMimeType), mimeType: 'audio/wav');
  }

  static Future<void> generateAudioFromBlocks({
    required List<Map<String, dynamic>> blocks,
    required FutureOr<void> Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    required List<String> topModels,
    required String userPrompt,
    void Function(String)? onLog,
  }) async {
    if (blocks.isEmpty) return;
    
    List<String> sentences = [];
    for (int i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final text = block['text'] as String? ?? '';
      if (text.isEmpty) continue;
      sentences.add(text);
    }

    if (sentences.isEmpty) return;
    String chunkText = sentences.join(' ');
    if (chunkText.trim().replaceAll('.', '').replaceAll('。', '').isEmpty) return;

    final previewText = chunkText.length > 15 ? '${chunkText.substring(0, 15)}...' : chunkText;
    onLog?.call('🗣️ [TTS 請求] 準備朗讀: "$previewText"');

    final response = await GeminiApiClient.executeTtsTask(
      topModels: topModels,
      dataBuilder: (modelName) => buildRequestPayload(
        modelName: modelName,
        chunkText: chunkText,
        userPrompt: userPrompt,
      ),
      onLog: onLog,
    );
    
    final data = response.data as Map<String, dynamic>;
    final candidates = data['candidates'] as List<dynamic>?;
    if (candidates == null || candidates.isEmpty) throw Exception('API 回傳格式錯誤 (candidates 空)');
    
    final content = candidates[0]['content'];
    if (content == null) {
      final finishReason = candidates[0]['finishReason'];
      throw Exception('被 API 拒絕生成 (FinishReason: $finishReason)');
    }
    
    final parts = content['parts'] as List<dynamic>?;
    if (parts == null || parts.isEmpty) throw Exception('API 回傳格式錯誤 (parts 空)');

    bool audioFound = false;
    for (var part in parts) {
      if (part['inlineData'] != null && part['inlineData']['data'] != null) {
        final rawMimeType = (part['inlineData']['mimeType'] ?? 'audio/pcm').toString();
        final base64Data = part['inlineData']['data'] as String;
        final audioBytes = base64Decode(base64Data);
        final normalized = normalizeAudio(audioBytes, rawMimeType);

        onLog?.call(
          '🔊 [TTS 音訊] RawMime: $rawMimeType (${audioBytes.length}B) -> Out: ${normalized.mimeType} (${normalized.bytes.length}B)',
        );
        await onAudioReceived(normalized.bytes, normalized.mimeType);
        audioFound = true;
        break;
      }
    }
    
    if (!audioFound) {
      throw Exception('API 未回傳音訊資料，可能回傳了純文字。');
    }
  }
}
