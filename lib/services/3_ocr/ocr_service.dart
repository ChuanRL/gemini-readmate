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
    onLog?.call('⚙️ [Phase 3] 啟動細部 OCR 提取，共 ${processedChunks.length} 塊');
    
    final String systemInstruction = 
      'You are a pure Text Extractor.\n\n'
      '[Rules]\n'
      '1. Extract ONLY the main textual words and characters.\n'
      '2. Transcribe exactly what you see character-by-character. \n'
      '3. CRITICAL: DO NOT auto-correct, DO NOT guess missing words, and DO NOT replace any character with synonyms (e.g. replacing \'與\' with \'和\'). Maintain absolute fidelity to the source image.\n'
      '4. Wrap main titles with {title} tags. Example: {title}Title{title}\n'
      '5. Output [NO_TEXT] if the input has no readable text.\n'
      '6. Output your final result as a strict JSON array of strings matching the input sequence. Example: ["text", "[NO_TEXT]"]';

    final controller = StreamController<Map<String, dynamic>>();

    Future<void> processChunksBatch() async {
      int batchSize = 20;
      for (int i = 0; i < processedChunks.length; i += batchSize) {
        int end = (i + batchSize < processedChunks.length) ? i + batchSize : processedChunks.length;
        List<String> currentBatch = processedChunks.sublist(i, end);
        
        onLog?.call('⚡ 將 ${currentBatch.length} 張圖塊打包為單一請求發送 (Batch ${i ~/ batchSize + 1})...');

        List<Map<String, dynamic>> partsList = [];
        for (int j = 0; j < currentBatch.length; j++) {
          final chunkBase64 = currentBatch[j];
          
          try {
            final dir = Directory('/storage/emulated/0/Download/noupload');
            if (!await dir.exists()) {
              await dir.create(recursive: true);
            }
            final file = File('${dir.path}/ocr_chunk_${DateTime.now().millisecondsSinceEpoch}_${i+j}.jpg');
            await file.writeAsBytes(base64Decode(chunkBase64));
            onLog?.call('📸 已儲存 OCR 裁剪圖至 ${file.path}');
          } catch (e) {
            onLog?.call('⚠️ 無法儲存裁剪圖: $e');
          }

          partsList.add({
            "inlineData": {"mimeType": "image/jpeg", "data": chunkBase64}
          });
        }

        try {
          final response = await GeminiApiClient.executeVisionTask(
            topModels: topModels,
            data: {
              "system_instruction": {
                "parts": [
                  {"text": systemInstruction}
                ]
              },
              "contents": [
                {
                  "role": "user",
                  "parts": partsList
                }
              ],
              "generationConfig": {
                "temperature": 0.0,
                "responseMimeType": "application/json"
              }
            },
            onLog: onLog
          );

          final candidates = response.data['candidates'] as List<dynamic>?;
          if (candidates == null || candidates.isEmpty) throw Exception('No candidates');
          
          final text = candidates[0]['content']['parts'][0]['text'] as String;
          final List<dynamic> resultArray = jsonDecode(text);

          for (int j = 0; j < resultArray.length; j++) {
             if (j >= currentBatch.length) {
               onLog?.call('⚠️ Gemini 產生了多餘的文字區塊，已丟棄防護');
               break; 
             }
             String chunkText = resultArray[j].toString().trim();
             List<Map<String, dynamic>> chunkBlocks = [];
             if (chunkText != '[NO_TEXT]' && chunkText.isNotEmpty) {
               chunkBlocks.add({
                 'block_type': chunkText.contains('{title}') ? 'TITLE' : 'STORY_TEXT',
                 'text': chunkText.replaceAll('{title}', '').trim()
               });
               onLog?.call('✅ Chunk ${i + j + 1} 解析成功');
             } else {
               onLog?.call('⚠️ Chunk ${i + j + 1} 判定為無文字，已略過');
             }
             
             if (chunkBlocks.isNotEmpty) {
               controller.add({
                 'isBook': true,
                 'blocks': chunkBlocks,
                 'chunkIndex': i + j,
                 'totalChunks': processedChunks.length
               });
             }
          }
        } catch (e) {
          onLog?.call('❌ 批次解析失敗 ($e)');
        }
      }
      
      controller.close();
    }
    
    processChunksBatch();

    yield* controller.stream;
  }
}
