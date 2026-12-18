import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/gemini_api_client.dart';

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

  static bool _hasMp3Header(Uint8List bytes) {
    if (bytes.length >= 3 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      return true; // ID3
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
      return true; // MPEG frame sync
    }
    return false;
  }

  static bool _hasOggHeader(Uint8List bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53; // OggS
  }

  /// 依二進位檔頭與 mimeType 正規化音訊輸出，避免對已是 WAV/MP3/OGG 的回應重複補上 WAV 檔頭
  static ({Uint8List bytes, String mimeType}) _normalizeAudio(Uint8List rawBytes, String rawMimeType) {
    final lowerMime = rawMimeType.toLowerCase();

    if (_hasWavHeader(rawBytes)) {
      return (bytes: rawBytes, mimeType: 'audio/wav');
    }
    if (_hasMp3Header(rawBytes) || lowerMime.contains('mpeg') || lowerMime.contains('mp3')) {
      return (bytes: rawBytes, mimeType: 'audio/mpeg');
    }
    if (_hasOggHeader(rawBytes) || lowerMime.contains('ogg')) {
      return (bytes: rawBytes, mimeType: 'audio/ogg');
    }

    int sampleRate = 24000;
    final rateMatch = RegExp(r'rate=(\d+)', caseSensitive: false).firstMatch(rawMimeType);
    if (rateMatch != null) {
      sampleRate = int.tryParse(rateMatch.group(1)!) ?? 24000;
    }

    final wavBytes = _addWavHeader(rawBytes, sampleRate, 1, 16);
    return (bytes: wavBytes, mimeType: 'audio/wav');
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

    final baseInstruction = 'You are a dedicated voice reader. Read aloud the exact original text provided in "Text to read". Preserve the original language and words perfectly. Your sole task is to generate the spoken audio for this text. Style preferences: ';
    final finalPrompt = '$baseInstruction$userPrompt\n\nText to read:\n$chunkText';

    final requestPayload = {
      "contents": [
        {"role": "user", "parts": [{"text": finalPrompt}]}
      ],
      "generationConfig": {
        "responseModalities": ["AUDIO"],
        "speechConfig": {
          "voiceConfig": {
            "prebuiltVoiceConfig": {
              "voiceName": "Puck"
            }
          }
        }
      }
    };

    final previewText = chunkText.length > 15 ? '${chunkText.substring(0, 15)}...' : chunkText;
    onLog?.call('🗣️ [TTS 請求] 準備朗讀: "$previewText"');

    final response = await GeminiApiClient.executeTtsTask(
      topModels: topModels,
      data: requestPayload,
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
        final normalized = _normalizeAudio(audioBytes, rawMimeType);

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
