import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:async';
import 'package:image/image.dart' as img;

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

class RotationService {
  static FutureOr<R> Function() _createTask<T, R>(T payload, R Function(T) handler) {
    return () => handler(payload);
  }

  static Map<String, dynamic> _isolateCreateThumbnail(Map<String, dynamic> args) {
    final String imagePath = args['imagePath'];
    
    final bytes = File(imagePath).readAsBytesSync();
    var decoded = img.decodeImage(bytes);
    if (decoded == null) return {'base64': ''};
    
    int origW = decoded.width;
    int origH = decoded.height;
    int targetW = origW;
    int targetH = origH;
    if (origW > 1024 || origH > 1024) {
      if (origW > origH) {
        targetW = 1024;
        targetH = (origH * (1024 / origW)).toInt();
      } else {
        targetH = 1024;
        targetW = (origW * (1024 / origH)).toInt();
      }
    }
    
    var proxy = img.copyResize(decoded, width: targetW, height: targetH);
    final proxyJpg = img.encodeJpg(proxy, quality: 80);
    return {
      'base64': base64Encode(proxyJpg),
      'w': origW,
      'h': origH,
    };
  }

  static Future<RotationResult> detectRotation({
    required String imagePath,
    required String apiKey,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async {
    onLog?.call('🔄 [Phase 0] 產生輕量縮圖供角度測量...');
    
    final Map<String, dynamic> thumbData = await Isolate.run(_createTask({
      'imagePath': imagePath,
    }, _isolateCreateThumbnail));
    
    final base64Jpeg = thumbData['base64'] as String;
    if (base64Jpeg.isEmpty) {
      throw Exception('縮圖產生失敗');
    }

    onLog?.call('🔄 [Phase 1] Pre-Rotation: 偵測圖片旋轉角度...');
    
    final phase1Instruction = 
      'Analyze the orientation of this book page or document.\n'
      '1. The user took this photo top-down on a desk, so the camera\'s hardware orientation might be completely wrong. Ignore any assumptions about the image\'s current rotation.\n'
      '2. First, determine if this image actually contains a book, document, or readable text. Set "is_document" to true if it does, false if it is just a random photo (like a face, scenery, or blank wall).\n'
      '3. Carefully observe the characters (whether Latin, Arabic, Hebrew, vertical/horizontal Chinese, etc.), their natural baseline, and the physical page boundaries.\n'
      '4. Determine how many degrees CLOCKWISE (from 0 to 359) this image MUST be rotated so that the text characters are standing perfectly upright on their feet and the page is naturally readable.\n'
      'Output JSON exactly like this: {"is_document": true, "rotation_needed_degrees": 90}';

    int detectedRotation = 0;
    try {
      final dio = GeminiApiClient.createDio(onLog: onLog);
      final p1Response = await GeminiApiClient.executeWithFallback(
        dio: dio,
        topModels: ['gemini-3.5-flash-lite', ...topModels],
        apiKey: apiKey,
        data: {
          "contents": [
            {
              "role": "user",
              "parts": [
                {"text": phase1Instruction},
                {"inlineData": {"mimeType": "image/jpeg", "data": base64Jpeg}}
              ]
            }
          ],
          "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
        },
        onLog: onLog,
      );
      final text = p1Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      onLog?.call('🔍 [DEBUG Phase 1 JSON]: $text'); // 新增 Debug 輸出
      final layoutJson = jsonDecode(text);
      
      bool isDoc = layoutJson['is_document'] ?? true;
      if (!isDoc) {
        throw Exception('這看起來不是圖書或文件喔！請對準書本再試一次。');
      }
      
      detectedRotation = (layoutJson['rotation_needed_degrees'] as num?)?.toInt() ?? 0;
      detectedRotation = (detectedRotation + 360) % 360;
      
      onLog?.call('✅ 解析完成 -> 原圖大小: ${thumbData['w']}x${thumbData['h']}, 最終旋轉 $detectedRotation 度');
    } catch (e) {
      if (e.toString().contains('這看起來不是圖書或文件喔')) {
        rethrow; // 將非書本錯誤往上拋，讓 UI 可以顯示警告
      }
      onLog?.call('⚠️ [Phase 1] 測量角度失敗，預設不旋轉: $e');
    }

    return RotationResult(
      degrees: detectedRotation,
      proxyBase64: base64Jpeg,
      proxyW: thumbData['w'] as int,
      proxyH: thumbData['h'] as int,
    );
  }
}
