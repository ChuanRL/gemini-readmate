import 'dart:typed_data';
import 'dart:convert';
import 'dart:isolate';
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;

import '../core/gemini_api_client.dart';
import '../dto/pipeline_dtos.dart';

class RotationService {
  static FutureOr<R> Function() _createTask<T, R>(T payload, R Function(T) handler) {
    return () => handler(payload);
  }

  static Map<String, dynamic> _isolateCreateThumbnail(Map<String, dynamic> args) {
    final Uint8List bytes = args['imageBytes'];
    
    var decoded = img.decodeImage(bytes);
    if (decoded == null) return {'base64': ''};
    
    // Clear EXIF metadata to prevent the model from being biased by camera orientation
    decoded.exif.clear();
    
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
    required Uint8List imageBytes,
    required List<String> topModels,
    void Function(String)? onLog,
  }) async {
    onLog?.call('?? [Phase 0] 產生分析用縮圖...');
    
    final Map<String, dynamic> thumbData = await Isolate.run(_createTask({
      'imageBytes': imageBytes,
    }, _isolateCreateThumbnail));
    
    final base64Jpeg = thumbData['base64'] as String;
    if (base64Jpeg.isEmpty) {
      throw Exception('縮圖產生失敗');
    }

    onLog?.call('? [Phase 1] Pre-Rotation: 偵測旋轉...');
    
    final phase1Instruction = 
      'Analyze the image to determine the exact rotation needed for a human to read the text comfortably.\n'
      '1. Check if the image contains readable text. Set "is_document" to true if it does.\n'
      '2. Ignore the position or orientation of any illustrations or pictures. Your rotation judgment must be based SOLELY on the readable text characters.\n'
      '3. Focus on the individual characters. Note that text can be arranged horizontally or vertically. Rotate the image so the tops of the characters face the top of the image, regardless of how the text lines or illustrations are laid out.\n'
      '4. Calculate the clockwise rotation in degrees (0 to 359) required to make the characters perfectly right-side up.\n'
      'Output JSON exactly like this: {"is_document": true, "rotation_needed_degrees": <integer>}';

    int detectedRotation = 0;
    try {
      final p1Response = await GeminiApiClient.executeVisionTask(
        track: QuotaTrack.layout,
        topModels: topModels,
        preferredThinkingLevel: 'LOW',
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
          "generationConfig": {"responseMimeType": "application/json"}
        },
        onLog: onLog,
      );
      final text = p1Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      onLog?.call('🔍 [DEBUG Phase 1 JSON]: $text'); // 新增 Debug 輸出
      final layoutJson = jsonDecode(text);
      
      bool isDoc = layoutJson['is_document'] ?? true;
      if (!isDoc) {
        throw Exception('NOT_A_BOOK');
      }
      
      detectedRotation = (layoutJson['rotation_needed_degrees'] as num?)?.round() ?? 0;
      detectedRotation = (detectedRotation + 360) % 360;
      
      onLog?.call('✅ 解析完成 -> 原圖大小: ${thumbData['w']}x${thumbData['h']}, 最終旋轉 $detectedRotation 度');
    } catch (e) {
      if (e is DioException &&
          (CancelToken.isCancel(e) || e.type == DioExceptionType.cancel)) {
        rethrow;
      }
      final errMsg = e.toString();
      if (errMsg.contains('QUOTA_EXCEEDED') ||
          errMsg.contains('API_KEYS_EMPTY') ||
          errMsg.contains('NOT_A_BOOK')) {
        rethrow; // 將取消、額度耗盡、缺少金鑰與非書本錯誤往上拋，避免白跑後續階段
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
