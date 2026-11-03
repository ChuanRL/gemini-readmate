import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

class OcrService {
  static Stream<Map<String, dynamic>> processCropChunks({
    required CropResult cropResult,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async* {
    final processedChunks = cropResult.chunkBase64List;
    onLog?.call('⚙️ [Phase 3] 啟動細部 OCR 提取，共 ${processedChunks.length} 塊 (平行處理)');
    
    final String systemInstruction = 
      'You are a pure Text Extractor.\n\n'
      '[Rules]\n'
      '1. Extract the primary formal text.\n'
      '2. Transcribe the standard wording precisely. Preserve the exact language content.\n'
      '3. Wrap main titles with {title} tags. Example: {title}Title{title}\n'
      '4. Output [NO_TEXT] if there is no readable text.\n'
      '5. Return ONLY the transcribed text directly. Do not use JSON or any other formatting.';

    final controller = StreamController<Map<String, dynamic>>();

    Future<void> processChunksParallel() async {
      List<Future<Map<String, dynamic>?>> futures = [];

      for (int i = 0; i < processedChunks.length; i++) {
        final chunkBase64 = processedChunks[i];
        
        // [DEBUG_TOGGLE] 若需確認 OCR 切圖品質，請解除下方註解
        /*
        try {
          final dir = Directory('/storage/emulated/0/Download/noupload');
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          final file = File('${dir.path}/ocr_chunk_${DateTime.now().millisecondsSinceEpoch}_$i.jpg');
          file.writeAsBytes(base64Decode(chunkBase64)).then((_) {
            onLog?.call('📸 已儲存 OCR 裁剪圖至 ${file.path}');
          });
        } catch (e) {
          onLog?.call('⚠️ 無法儲存裁剪圖: $e');
        }
        */

        futures.add(() async {
          try {
            final response = await GeminiApiClient.executeVisionTask(
              topModels: topModels,
              maxRetries: 1, // OCR 不重試，失敗直接換下一個模型，節省兒童等待時間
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
                  "temperature": 0.25,
                  "topK": 10,
                  "topP": 0.8,
                  "responseMimeType": "text/plain"
                }
              },
              onLog: onLog
            );

            final candidates = response.data['candidates'] as List<dynamic>?;
            if (candidates == null || candidates.isEmpty) throw Exception('No candidates');
            
            final chunkText = (candidates[0]['content']['parts'][0]['text'] as String).trim();
            
            List<Map<String, dynamic>> chunkBlocks = [];
            if (chunkText != '[NO_TEXT]' && chunkText.isNotEmpty) {
              chunkBlocks.add({
                'block_type': chunkText.contains('{title}') ? 'TITLE' : 'STORY_TEXT',
                'text': chunkText.replaceAll('{title}', '').trim()
              });
              onLog?.call('✅ Chunk ${i + 1} 解析成功');
            } else {
              onLog?.call('⚠️ Chunk ${i + 1} 判定為無文字，已略過');
            }
            
            return {
              'isBook': true,
              'blocks': chunkBlocks,
              'chunkIndex': i,
              'totalChunks': processedChunks.length
            };
          } catch (e) {
            onLog?.call('❌ Chunk ${i + 1} 解析失敗 ($e)');
            return null;
          }
        }());
      }

      onLog?.call('⚡ 已發起 ${futures.length} 個平行 OCR 請求...');
      final results = await Future.wait(futures);
      
      // 依順序將結果推入 stream
      for (var result in results) {
        if (result != null && (result['blocks'] as List).isNotEmpty) {
          controller.add(result);
        }
      }
      
      controller.close();
    }
    
    processChunksParallel();

    yield* controller.stream;
  }
}
