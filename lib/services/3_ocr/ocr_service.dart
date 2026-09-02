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
      'You are a precise multi-language OCR engine.\n\n'
      '[Execution Rules]\n'
      '1. You will receive an array of images. Each image is a cropped column/block of text from a page in reading order.\n'
      '2. Identify and output the "Main Story Text" that drives the main narrative.\n'
      '3. Focus on extracting core sentences with larger fonts that form complete meanings to ensure a clean reading text.\n'
      '4. Wrap any titles with tags like this: {title}Title Content{title}.\n'
      '5. Output [NO_TEXT] if an image is mostly illustrations with no clear story text.\n'
      '6. You MUST output a valid JSON array of strings. Each string in the array corresponds exactly to the OCR result of one image in the same order. Example: ["Text from image 1", "[NO_TEXT]", "Text from image 3"]';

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
            final dir = Directory('/storage/emulated/0/Download/unupload');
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
