import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

class OcrService {
  static Stream<Map<String, dynamic>> processCropChunks({
    required CropResult cropResult,
    required String apiKey,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async* {
    final processedChunks = cropResult.chunkBase64List;
    onLog?.call('🚀 [Phase 3] 啟動異步 OCR 佇列，共 ${processedChunks.length} 塊');
    
    final String systemInstruction = 
      'You are a precise multi-language OCR engine.\n\n'
      '[Execution Rules]\n'
      '1. Identify and output the "Main Story Text" that drives the main narrative.\n'
      '2. Focus on extracting core sentences with larger fonts that form complete meanings to ensure a clean reading text.\n'
      '3. Wrap any titles with tags like this: {title}Title Content{title}.\n'
      '4. Output [NO_TEXT] if the image is mostly illustrations with no clear story text.\n'
      '5. Column Layout: Read the text following the natural column order. Complete reading one entire column before proceeding to the next column.';

    final controller = StreamController<Map<String, dynamic>>();

    Future<void> processChunksWithRateLimit() async {
      final dio = GeminiApiClient.createDio(onLog: onLog);
      
      for (int i = 0; i < processedChunks.length; i++) {
        String chunkBase64 = processedChunks[i];
        if (chunkBase64.isEmpty) continue;

        onLog?.call('▶️ 發送 Chunk ${i + 1} / ${processedChunks.length} (RPM限流發送)');

        try {
          final dir = Directory('/storage/emulated/0/Download/unupload');
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          final file = File('${dir.path}/ocr_chunk_${DateTime.now().millisecondsSinceEpoch}_$i.jpg');
          await file.writeAsBytes(base64Decode(chunkBase64));
          onLog?.call('📁 已儲存 OCR 裁切圖: ${file.path}');
        } catch (e) {
          onLog?.call('⚠️ 無法儲存裁切圖: $e');
        }

        bool success = false;
        List<Map<String, dynamic>> chunkBlocks = [];

        try {
          final response = await GeminiApiClient.executeWithFallback(
            dio: dio,
            topModels: topModels,
            apiKey: apiKey,
            data: {
              "system_instruction": {
                "parts": [
                  {"text": systemInstruction}
                ]
              },
              "contents": [
                {
                  "role": "user",
                  "parts": [
                    {"inlineData": {"mimeType": "image/jpeg", "data": chunkBase64}}
                  ]
                }
              ],
              "generationConfig": {
                "temperature": 0.0,
                "topP": 1.0,
                "topK": 1,
                "responseMimeType": "text/plain"
              }
            },
            onLog: onLog
          );

          final List<dynamic>? candidates = response.data['candidates'];
          if (candidates == null || candidates.isEmpty) {
            throw Exception('API 沒有回傳 candidates 陣列，可能是模型拒絕回答或結構異常');
          }
          final content = candidates[0]['content'];
          if (content == null) {
            throw Exception('API 回傳的 candidates 缺乏 content');
          }
          final List<dynamic>? parts = content['parts'];
          if (parts == null || parts.isEmpty) {
            throw Exception('API 回傳的 content 缺乏 parts');
          }
          final String text = parts[0]['text']?.toString() ?? '';
          
          if (text.trim() == '[NO_TEXT]' || text.trim().isEmpty) {
            onLog?.call('✅ Chunk ${i + 1} 辨識為無文字區域，已跳過');
          } else {
            chunkBlocks.add({
              'block_type': text.contains('{title}') ? 'TITLE' : 'STORY_TEXT',
              'text': text.replaceAll('{title}', '').trim()
            });
            success = true;
            onLog?.call('✅ Chunk ${i + 1} 辨識成功');
          }
        } catch (e) {
          onLog?.call('❌ Chunk ${i + 1} 辨識失敗 ($e)');
        }

        if (chunkBlocks.isNotEmpty) {
          controller.add({
            'isBook': true,
            'blocks': chunkBlocks,
            'chunkIndex': i,
            'totalChunks': processedChunks.length
          });
        }
        
        if (i < processedChunks.length - 1) {
          onLog?.call('⏳ 等待 4.1 秒以符合 15 RPM 限制...');
          await Future.delayed(const Duration(milliseconds: 4100));
        }
      }
      
      controller.close();
    }
    
    processChunksWithRateLimit();

    yield* controller.stream;
  }
}
