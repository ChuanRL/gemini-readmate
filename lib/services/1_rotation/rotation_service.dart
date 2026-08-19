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
      'Analyze the orientation of the text in this image.\n'
      '1. "rotation_needed_degrees": How many degrees CLOCKWISE (from 0 to 359) should this image be rotated so that the text becomes perfectly upright and readable? Children hold books at entirely arbitrary, irregular angles. Output the precise integer degree (e.g., 14, 45, 83, 112) based on the exact visual tilt.\n'
      'Output JSON exactly like this: {"rotation_needed_degrees": 173}';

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
      final layoutJson = jsonDecode(text);
      
      detectedRotation = (layoutJson['rotation_needed_degrees'] as num?)?.toInt() ?? 0;
      detectedRotation = (detectedRotation + 360) % 360;
      
      onLog?.call('✅ 解析完成 -> 最終旋轉 $detectedRotation 度');
    } catch (e) {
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
