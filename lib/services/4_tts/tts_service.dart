import 'dart:convert';
import 'dart:typed_data';

import '../core/gemini_api_client.dart';
import '../../services/storage_service.dart';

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

  static Future<void> generateAudioFromBlocks({
    required String apiKey,
    required List<Map<String, dynamic>> blocks,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async {
    if (blocks.isEmpty) return;
    
    final dio = GeminiApiClient.createDio(onLog: onLog);
    final userCustomPrompt = StorageService.getPrompt().trim();
    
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
    final finalPrompt = '$baseInstruction$userCustomPrompt\\n\\nText to read:\\n$chunkText';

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

    bool chunkSuccess = false;
    final baseUrl = GeminiApiClient.getBaseUrl();
    
    for (int m = 0; m < topModels.length; m++) {
      final modelName = topModels[m];
      
      final previewText = chunkText.length > 15 ? '${chunkText.substring(0, 15)}...' : chunkText;
      onLog?.call('🔊 [TTS 請求] 正在使用模型 $modelName 朗讀: "$previewText"');
      
      int retries = 0;
      bool modelSuccess = false;
      
      while (retries < 3 && !modelSuccess) {
        try {
          final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
          final response = await dio.post(url.toString(), cancelToken: GeminiApiClient.cancelToken, data: requestPayload);
          
          final data = response.data as Map<String, dynamic>;
          final candidates = data['candidates'] as List<dynamic>?;
          if (candidates == null || candidates.isEmpty) throw Exception('API 回傳格式錯誤 (candidates 為空)');
          
          final content = candidates[0]['content'];
          if (content == null) {
            final finishReason = candidates[0]['finishReason'];
            throw Exception('被 API 拒絕生成 (FinishReason: $finishReason)');
          }
          
          final parts = content['parts'] as List<dynamic>?;
          if (parts == null || parts.isEmpty) throw Exception('API 回傳格式錯誤 (parts 為空)');
  
          bool audioFound = false;
          for (var part in parts) {
            if (part['inlineData'] != null && part['inlineData']['data'] != null) {
              final base64Data = part['inlineData']['data'] as String;
              final audioBytes = base64Decode(base64Data);
              
              final wavBytes = _addWavHeader(audioBytes, 24000, 1, 16);
              onAudioReceived(wavBytes, 'audio/wav');
              audioFound = true;
              break;
            }
          }
          
          if (!audioFound) {
            throw Exception('API 沒有回傳音訊，可能是回傳了純文字。');
          }
          
          chunkSuccess = true;
          modelSuccess = true;
          break;
        } catch (e) {
          if (e.toString().contains('429') && retries < 2) {
            onLog?.call('⚠️ 模型 $modelName 遭遇 429 Rate Limit，等待 5 秒後重試 (第 ${retries + 1} 次重試)...');
            await Future.delayed(const Duration(seconds: 5));
            retries++;
            continue;
          }
          onLog?.call('⚠️ 模型 $modelName 語音生成失敗: $e');
          break;
        }
      }
      
      if (chunkSuccess) break;
      
      if (m < topModels.length - 1) {
        onLog?.call('🔄 自動降級，切換至備援模型: ${topModels[m + 1]}');
      }
    }
    
    if (!chunkSuccess) {
      onLog?.call('❌ TTS 所有可用模型皆失敗');
    }
  }
}
