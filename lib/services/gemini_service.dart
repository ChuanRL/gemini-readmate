import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;


import 'dart:io';
import 'storage_service.dart';
import 'model_selector_service.dart';


// --- 避免 Isolate 捕捉 async* 上下文的頂層輔助函數 ---
FutureOr<R> Function() _createTask<T, R>(T payload, R Function(T) handler) {
  return () => handler(payload);
}

Map<String, dynamic> _isolatePhase15(Map<String, dynamic> args) {
  final String imagePath = args['imagePath'];
  final int rotation = args['rotation'];
  
  final bytes = File(imagePath).readAsBytesSync();
  var decoded = img.decodeImage(bytes);
  if (decoded == null) return {'base64': '', 'w': 1000, 'h': 1000};
  
  if (rotation != 0) {
    decoded = img.copyRotate(decoded, angle: rotation);
  }
  
  int origW = decoded.width;
  int origH = decoded.height;
  int targetW = origW;
  int targetH = origH;
  if (origW > 1920 || origH > 1920) {
    if (origW > origH) {
      targetW = 1920;
      targetH = (origH * (1920 / origW)).toInt();
    } else {
      targetH = 1920;
      targetW = (origW * (1920 / origH)).toInt();
    }
  }
  
  var proxy = img.copyResize(decoded, width: targetW, height: targetH);
  final proxyJpg = img.encodeJpg(proxy, quality: 85);
  return {
    'base64': base64Encode(proxyJpg),
    'w': origW,
    'h': origH,
  };
}

List<String> _isolatePhase25(Map<String, dynamic> args) {
  final String imagePath = args['imagePath'];
  final List<List<int>> modelTextBoxes = args['modelTextBoxes'];
  final int rotOrigH = args['rotOrigH'];
  final int rotOrigW = args['rotOrigW'];
  final int rotation = args['rotation'];

  final bytes = File(imagePath).readAsBytesSync();
  var decoded = img.decodeImage(bytes);
  if (decoded == null) return [];
  
  List<String> chunks = [];
  for (var box in modelTextBoxes) {
     int ymin = ((box[0] / 1000.0) * rotOrigH).toInt();
     int xmin = ((box[1] / 1000.0) * rotOrigW).toInt();
     int ymax = ((box[2] / 1000.0) * rotOrigH).toInt();
     int xmax = ((box[3] / 1000.0) * rotOrigW).toInt();
     
     int boxWidth = xmax - xmin;
     int boxHeight = ymax - ymin;
     // 將原本 15% 的寬容度調降為 10%，避免擴張過大吃進插圖
     int padX = (boxWidth * 0.10).toInt();
     int padY = (boxHeight * 0.10).toInt();
     
     // 最低安全值從 2% (80px) 降至 1% (40px)，防止過度擴張
     int minPad = (math.max(rotOrigW, rotOrigH) * 0.01).toInt();
     padX = math.max(padX, minPad);
     padY = math.max(padY, minPad);
     
     ymin = (ymin - padY).clamp(0, rotOrigH - 1);
     xmin = (xmin - padX).clamp(0, rotOrigW - 1);
     ymax = (ymax + padY).clamp(0, rotOrigH - 1);
     xmax = (xmax + padX).clamp(0, rotOrigW - 1);
     
     int cropW = xmax - xmin;
     int cropH = ymax - ymin;
     if (cropW <= 0 || cropH <= 0) continue;
     
     var cropped = img.copyCrop(decoded, x: xmin, y: ymin, width: cropW, height: cropH);
     
     if (rotation != 0) {
       cropped = img.copyRotate(cropped, angle: rotation);
     }
     
     var grayImage = img.grayscale(cropped);
     int cropWidth = grayImage.width;
     int cropHeight = grayImage.height;

     List<int> integral = List<int>.filled(cropWidth * cropHeight, 0);
     for (int y = 0; y < cropHeight; y++) {
       int sum = 0;
       for (int x = 0; x < cropWidth; x++) {
         int pixelValue = grayImage.getPixel(x, y).r.toInt();
         sum += pixelValue;
         if (y == 0) {
           integral[y * cropWidth + x] = sum;
         } else {
           integral[y * cropWidth + x] = integral[(y - 1) * cropWidth + x] + sum;
         }
       }
     }

     int s = cropWidth ~/ 8;
     int s2 = s ~/ 2;
     double t = 0.12; 

     for (int y = 0; y < cropHeight; y++) {
       for (int x = 0; x < cropWidth; x++) {
         int x1 = (x - s2).clamp(0, cropWidth - 1);
         int x2 = (x + s2).clamp(0, cropWidth - 1);
         int y1 = (y - s2).clamp(0, cropHeight - 1);
         int y2 = (y + s2).clamp(0, cropHeight - 1);

         int count = (x2 - x1 + 1) * (y2 - y1 + 1);
         
         int sum = integral[y2 * cropWidth + x2];
         if (x1 > 0 && y1 > 0) sum += integral[(y1 - 1) * cropWidth + (x1 - 1)];
         if (y1 > 0) sum -= integral[(y1 - 1) * cropWidth + x2];
         if (x1 > 0) sum -= integral[y2 * cropWidth + (x1 - 1)];

         int mean = sum ~/ count;
         int pixelValue = grayImage.getPixel(x, y).r.toInt();

         if (pixelValue < (mean * (1.0 - t))) {
           grayImage.setPixelRgba(x, y, 0, 0, 0, 255);
         } else {
           grayImage.setPixelRgba(x, y, 255, 255, 255, 255);
         }
       }
     }
     
     chunks.add(base64Encode(img.encodeJpg(grayImage, quality: 90)));
  }
  return chunks;
}
// -----------------------------------------------------------

/// Gemini 服務層 (2026 終極版面裁切與自動切塊架構)：
/// 1. Phase 1: 雙層尋標 (page_box, text_box) 與智能切塊 (任意角度旋轉)
/// 2. Phase 2: 本機裁切、轉正、Gemini Lite 最佳化壓縮 (70% 防護閥值)
/// 3. Phase 3: 異步 OCR Queue (Top-3 降級容錯機制)
/// 4. TTS: 2-5-12-30 漸進式分段與停頓注入
class GeminiService {
  static const String _defaultBaseUrl =
      'https://generativelanguage.googleapis.com/v1beta';

  static List<String>? _cachedModel;
  static List<String>? _cachedTtsModel;
  static CancelToken? _cancelToken;

  static String _getBaseUrl() {
    final custom = StorageService.getBaseUrl();
    return custom.isNotEmpty ? custom : _defaultBaseUrl;
  }

  static Dio _createDio({void Function(String)? onLog}) {
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 120),
    ));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.contains(':generateContent') && onLog != null) {
            try {
              final data = options.data as Map<String, dynamic>;
              final config = data['generationConfig'] as Map<String, dynamic>?;
              final modalities = config?['responseModalities'] ?? 'None';
              final hasSchema = config?['responseSchema'] != null;
              onLog('🛠️ [SYS_CONFIG] Modalities: $modalities | Schema: ${hasSchema ? "Yes" : "None"}');
            } catch (e) {}
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          if (response.requestOptions.path.contains(':generateContent') && onLog != null) {
            try {
              final data = response.data as Map<String, dynamic>;
              final usage = data['usageMetadata'] as Map<String, dynamic>?;
              if (usage != null) {
                onLog('📊 [META_USAGE] HTTP 200 | InTokens: ${usage["promptTokenCount"]}, OutTokens: ${usage["candidatesTokenCount"]}');
              }
            } catch (e) {}
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) {
          if (e.requestOptions.path.contains(':generateContent') && onLog != null) {
            onLog('🚨 [API_ERROR] HTTP ${e.response?.statusCode}: ${e.message}');
          }
          return handler.next(e);
        },
      ),
    );
    return dio;
  }

  static Future<bool> _validateApiKey(String apiKey, {void Function(String)? onLog}) async {
    try {
      final dio = _createDio(onLog: null);
      final baseUrl = _getBaseUrl();
      final response = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      return response.statusCode == 200 && response.data['models'] != null;
    } catch (e) {
      if (e is DioException && e.response?.statusCode == 400) {
        onLog?.call('🚨 API Key 格式錯誤或已被撤銷');
      }
      return false;
    }
  }

  static Future<List<String>> _discoverFlashModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedModel != null) return _cachedModel!;
    
    bool isValid = false;
    for (int i = 0; i < 3; i++) {
      onLog?.call('🔍 驗證 API Key (${i+1}/3)...');
      isValid = await _validateApiKey(apiKey, onLog: onLog);
      if (isValid) break;
      if (i < 2) await Future.delayed(const Duration(seconds: 1));
    }
    
    if (!isValid) {
      final msg = '無法與模型溝通，請檢查 API Key 是否正確且具有權限。';
      onLog?.call('❌ $msg');
      throw Exception(msg);
    }

    try {
      final dio = _createDio(onLog: onLog);
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      final bestModels = ModelSelectorService.selectBestModel(models, isOcr: true, onLog: onLog);
      _cachedModel = bestModels;
      return bestModels;
    } catch (e) {
      throw Exception('無法取得模型: $e');
    }
  }

  static Future<List<String>> _discoverTTSModel(String apiKey, {void Function(String)? onLog}) async {
    if (_cachedTtsModel != null) return _cachedTtsModel!;
    
    bool isValid = false;
    for (int i = 0; i < 3; i++) {
      onLog?.call('🔍 驗證 API Key (TTS) (${i+1}/3)...');
      isValid = await _validateApiKey(apiKey, onLog: onLog);
      if (isValid) break;
      if (i < 2) await Future.delayed(const Duration(seconds: 1));
    }
    
    if (!isValid) {
      final msg = '無法與 TTS 模型溝通，請檢查 API Key 是否正確且具有權限。';
      onLog?.call('❌ $msg');
      throw Exception(msg);
    }

    try {
      final dio = _createDio(onLog: onLog);
      final baseUrl = _getBaseUrl();
      final resp = await dio.get('$baseUrl/models', queryParameters: {'key': apiKey});
      final models = (resp.data['models'] as List<dynamic>?) ?? [];
      final bestModels = ModelSelectorService.selectBestModel(models, isOcr: false, onLog: onLog);
      _cachedTtsModel = bestModels;
      return bestModels;
    } catch (e) {
      return await _discoverFlashModel(apiKey, onLog: onLog);
    }
  }

  /// 通用 Top-3 降級容錯發送方法 (單次切換，全掛才報錯)
  static Future<Response> _executeWithFallback({
    required Dio dio,
    required List<String> topModels,
    required String apiKey,
    required Map<String, dynamic> data,
    void Function(String)? onLog,
  }) async {
    final baseUrl = _getBaseUrl();
    for (int i = 0; i < topModels.length; i++) {
      final modelName = topModels[i];
      final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
      try {
        return await dio.post(url.toString(), cancelToken: _cancelToken, data: data);
      } catch (e) {
        onLog?.call('⚠️ 模型 $modelName 拒絕連線或發生錯誤 ($e)');
        if (i < topModels.length - 1) {
          onLog?.call('🔄 自動降級，切換至備援模型: ${topModels[i + 1]}');
        }
      }
    }
    throw Exception('無法與模型溝通，請檢查 API Key 是否正確且具有權限。');
  }

  
  

  static List<List<int>> _splitTextBox(List<int> box, int splits) {
    if (splits <= 1) return [box];
    final ymin = box[0], xmin = box[1], ymax = box[2], xmax = box[3];
    final height = ymax - ymin;
    final chunkHeight = height ~/ splits;
    List<List<int>> chunks = [];
    for (int i = 0; i < splits; i++) {
      int chunkYmin = ymin + (i * chunkHeight);
      int chunkYmax = (i == splits - 1) ? ymax : chunkYmin + chunkHeight;
      chunks.add([chunkYmin, xmin, chunkYmax, xmax]);
    }
    return chunks;
  }

  static List<String> _processAllChunksInIsolate(Map<String, dynamic> args) {
    final Uint8List imageBytes = args['imageBytes']; // This is already the rotated high-res image
    final List<List<int>> boxes = args['boxes'];
    final int modelMinY = args['modelMinY'];
    final int modelMinX = args['modelMinX'];
    final int modelMaxY = args['modelMaxY'];
    final int modelMaxX = args['modelMaxX'];

    img.Image? decodedImage = img.decodeImage(imageBytes);
    if (decodedImage == null) return [];

    int origW = decodedImage.width;
    int origH = decodedImage.height;
    
    double scaleX = origW / (modelMaxX - modelMinX > 0 ? modelMaxX - modelMinX : 1000);
    double scaleY = origH / (modelMaxY - modelMinY > 0 ? modelMaxY - modelMinY : 1000);

    List<String> chunkBase64List = [];

    for (var box in boxes) {
      // 因為圖片已經轉正，Gemini 給的座標就是基於轉正後的圖片，直接依比例映射即可
      int yminOrig = ((box[0] - modelMinY) * scaleY).toInt();
      int xminOrig = ((box[1] - modelMinX) * scaleX).toInt();
      int ymaxOrig = ((box[2] - modelMinY) * scaleY).toInt();
      int xmaxOrig = ((box[3] - modelMinX) * scaleX).toInt();
      
      int padding = 25;
      yminOrig = (yminOrig - padding).clamp(0, origH);
      xminOrig = (xminOrig - padding).clamp(0, origW);
      ymaxOrig = (ymaxOrig + padding).clamp(0, origH);
      xmaxOrig = (xmaxOrig + padding).clamp(0, origW);

      int w = xmaxOrig - xminOrig;
      int h = ymaxOrig - yminOrig;
      if (w <= 0 || h <= 0) continue;

      img.Image cropped = img.copyCrop(decodedImage, x: xminOrig, y: yminOrig, width: w, height: h);

      // 6. Bradley-Roth 局部自適應二值化 (解決反光與保留注音)
      
      // 6-1. 轉灰階
      var grayImage = img.grayscale(cropped.clone());
      int cropWidth = grayImage.width;
      int cropHeight = grayImage.height;

      // 6-2. 建立積分圖 (Integral Image)
      List<int> integral = List<int>.filled(cropWidth * cropHeight, 0);
      
      for (int y = 0; y < cropHeight; y++) {
        int sum = 0;
        for (int x = 0; x < cropWidth; x++) {
          int pixelValue = grayImage.getPixel(x, y).r.toInt();
          sum += pixelValue;
          if (y == 0) {
            integral[y * cropWidth + x] = sum;
          } else {
            integral[y * cropWidth + x] = integral[(y - 1) * cropWidth + x] + sum;
          }
        }
      }

      // 6-3. Bradley-Roth 判定
      int s = cropWidth ~/ 8; 
      int s2 = s ~/ 2;
      double t = 0.12; 

      for (int y = 0; y < cropHeight; y++) {
        for (int x = 0; x < cropWidth; x++) {
          int x1 = (x - s2).clamp(0, cropWidth - 1);
          int x2 = (x + s2).clamp(0, cropWidth - 1);
          int y1 = (y - s2).clamp(0, cropHeight - 1);
          int y2 = (y + s2).clamp(0, cropHeight - 1);

          int count = (x2 - x1 + 1) * (y2 - y1 + 1);
          
          int sum = integral[y2 * cropWidth + x2];
          if (x1 > 0 && y1 > 0) sum += integral[(y1 - 1) * cropWidth + (x1 - 1)];
          if (y1 > 0) sum -= integral[(y1 - 1) * cropWidth + x2];
          if (x1 > 0) sum -= integral[y2 * cropWidth + (x1 - 1)];

          int mean = sum ~/ count;
          int pixelValue = grayImage.getPixel(x, y).r.toInt();

          if (pixelValue < (mean * (1.0 - t))) {
            grayImage.setPixelRgba(x, y, 0, 0, 0, 255);
          } else {
            grayImage.setPixelRgba(x, y, 255, 255, 255, 255);
          }
        }
      }
      var finalImage = grayImage;

      final bytes = img.encodeJpg(finalImage, quality: 90);
      chunkBase64List.add(base64Encode(bytes));
    }
    
    return chunkBase64List;
  }

  static Stream<Map<String, dynamic>> extractTextFromImageStream({
    required String apiKey,
    required String imagePath,
    void Function(String)? onLog,
    int rotation = 0,
  }) async* {
    final base64Jpeg = base64Encode(File(imagePath).readAsBytesSync());
    final topModels = await _discoverFlashModel(apiKey, onLog: onLog);
    _cancelToken = CancelToken();
    final dio = _createDio(onLog: onLog);

    onLog?.call('🔄 [Phase 1] Pre-Rotation: 偵測圖片旋轉角度...');
    
    final phase1Instruction = 
      'Analyze this image of a book page. The image might be taken sideways and slightly skewed. '
      '1. Which direction does the top ("head") of the characters point in this photo? (up, down, left, right)\n'
      '2. What is the fine skew angle of the text lines in degrees? (0-45)\n'
      '3. Is this fine skew "clockwise" or "counter-clockwise" relative to its main direction?\n'
      'Output JSON exactly like this: {"text_top_points_to": "right", "skew_degrees": 7, "skew_direction": "counter-clockwise"}';

    int rotation = 0;
    try {
      final p1Response = await _executeWithFallback(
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
      
      int baseRotation = 0;
      switch (layoutJson['text_top_points_to']) {
        case 'right': baseRotation = 270; break;
        case 'left': baseRotation = 90; break;
        case 'down': baseRotation = 180; break;
        case 'up':
        default: baseRotation = 0; break;
      }
      
      int skew = (layoutJson['skew_degrees'] as num?)?.toInt() ?? 0;
      String dir = layoutJson['skew_direction']?.toString().toLowerCase() ?? '';
      
      if (dir == 'clockwise') {
        rotation = baseRotation + skew;
      } else if (dir == 'counter-clockwise') {
        rotation = baseRotation - skew;
      } else {
        rotation = baseRotation;
      }
      
      rotation = (rotation + 360) % 360;
      onLog?.call('✅ 解析主方向 ${layoutJson['text_top_points_to']} 加微調 ($skew $dir) -> 最終旋轉 $rotation 度');
    } catch (e) {
      onLog?.call('⚠️ [Phase 1] 測量角度失敗，預設不旋轉: $e');
    }

    onLog?.call('🔄 [Phase 1.5] 大方讀入整圖並生成 Proxy Image (旋轉 $rotation 度)...');
    
    // 依據長官指示：現代手機 6GB RAM 完全扛得住 4K 解碼，直接用 Isolate 原生處理
    // WYSIWYG 座標映射原則：我們在這裡生成一張 1920px 且已經轉正的 Proxy Image 送給 Gemini。
    // 但為了「保留原始最高像素」給後續 OCR 二值化處理，我們回傳的是「轉正後的原始寬高 (origW, origH)」。
    // 這樣 0~1000 的座標就能完美等比例放大回 4K 原圖，既不會錯位，也不會損失解析度。
    final Map<String, dynamic> proxyData = await Isolate.run(_createTask({
      'imagePath': imagePath,
      'rotation': rotation,
    }, _isolatePhase15));
    
    
    final String rotatedBase64 = proxyData['base64'];
    final int rotOrigW = proxyData['w'];
    final int rotOrigH = proxyData['h'];

    if (rotatedBase64.isEmpty) {
      onLog?.call('⚠️ [Phase 1.5] 圖片解碼失敗');
      yield {'isBook': false, 'text': ''};
      return;
    }

    onLog?.call('🔄 [Phase 2] OCR Layout: 精準分析排版與框選...');
    // --- 這裡會送出 phase2Instruction --- 
    Map<String, dynamic> layoutJson = {};
    
    // 修正 undefined variable phase2Instruction
    final String phase2InstructionText = '''
你是一個專業的繁體中文與注音排版分析專家。
請分析這張圖片，並以 JSON 格式輸出：
{
  "layout_analysis": {
    "binding_direction": "rtl" // 直排為 rtl，橫排為 ltr
  },
  "right_page": [
    {
      "type": "paragraph", // 請尋找「完整的段落」，而不是單獨的文字行或單獨的文字框
      "preview_text": "小明", // 摘錄前兩個字以證明是文字
      "box": [ymin, xmin, ymax, xmax] // 整個段落的完整 Bounding Box (0-1000)
    }
  ],
  "left_page": [
    {
      "type": "paragraph",
      "preview_text": "走著",
      "box": [ymin, xmin, ymax, xmax]
    }
  ]
}

【物理書脊錨點 (Spine Anchor)】
這是一張跨頁圖片，中間有一條垂直的書脊（Spine）。請在視覺上切分畫面，將書脊右邊的段落放入 `right_page`，左邊放入 `left_page`。

【強制排版規則 - CRITICAL】
我們不要破碎的文字行！請以「完整的段落」為單位進行框選。一個段落通常包含多行相鄰的文字。請直接回傳覆蓋整個段落的大 Bounding Box。

【強制排除規則 - CRITICAL】
[IGNORE ALL illustrations, drawings, and non-text graphical elements. ONLY extract text blocks.]
嚴格排除所有插畫、背景圖案、藤蔓、草地、邊框等非文字元素。如果你看到的是插圖，絕對不可以框選！

請只輸出 JSON，不要有任何 Markdown 標記，不要有 ```json。
''';

    try {
      final p2Response = await _executeWithFallback(
        dio: dio,
        topModels: topModels,
        apiKey: apiKey,
        data: {
          "contents": [
            {
              "role": "user",
              "parts": [
                {"text": phase2InstructionText},
                {"inlineData": {"mimeType": "image/jpeg", "data": rotatedBase64}}
              ]
            }
          ],
          "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
        },
        onLog: onLog,
      );
      final text = p2Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      layoutJson = jsonDecode(text);
    } catch (e) {
      onLog?.call('⚠️ [Phase 2] Layout 失敗: $e');
      yield {'isBook': false, 'text': ''};
      return;
    }

    String bindingDirection = layoutJson['layout_analysis']?['binding_direction']?.toString().toLowerCase() ?? 'ltr';

    List<dynamic> rightPageRaw = layoutJson['right_page'] ?? [];
    List<dynamic> leftPageRaw = layoutJson['left_page'] ?? [];
    
    // 過濾掉非文字或沒有 box 的區塊
    bool isValidBlock(dynamic b) {
      if (b['box'] == null || b['box'].length != 4) return false;
      if (b['type'] != null && b['type'] != 'paragraph') return false;
      String preview = b['preview_text']?.toString() ?? '';
      if (preview.trim().isEmpty) return false;
      return true;
    }

    List<dynamic> rightPage = rightPageRaw.where(isValidBlock).toList();
    List<dynamic> leftPage = leftPageRaw.where(isValidBlock).toList();

    List<List<int>> modelTextBoxes = [];
    
    // Deterministic Sorting: 由 Dart 重新掌控排序權
    void processPage(List<dynamic> pageBlocks) {
      if (bindingDirection == 'rtl') {
        pageBlocks.sort((a, b) {
          int xmaxA = a['box'][3];
          int xmaxB = b['box'][3];
          return xmaxB.compareTo(xmaxA); // 降冪：越右邊越前面
        });
      } else {
        pageBlocks.sort((a, b) {
          int yminA = a['box'][0];
          int yminB = b['box'][0];
          return yminA.compareTo(yminB); // 升冪：越上面越前面
        });
      }
      for (var tb in pageBlocks) {
        modelTextBoxes.add(List<int>.from(tb['box']));
      }
    }
    
    // 直排書先讀右頁，橫排書先讀左頁
    if (bindingDirection == 'rtl') {
      processPage(rightPage);
      processPage(leftPage);
    } else {
      processPage(leftPage);
      processPage(rightPage);
    }

    if (modelTextBoxes.isEmpty) {
        onLog?.call('⚠️ 尋標完全失敗，保留全圖');
        modelTextBoxes.add([0, 0, 1000, 1000]);
    } else {
        // 依照排版方向進行「最終排序」，確保朗讀順序正確
        if (bindingDirection == 'rtl') {
          modelTextBoxes.sort((a, b) => b[3].compareTo(a[3]));
        } else {
          modelTextBoxes.sort((a, b) => a[0].compareTo(b[0]));
        }
        onLog?.call('🔄 最終段落數: ${modelTextBoxes.length}');
    }

    onLog?.call('🔄 [Phase 2.5] 擁抱現實：Isolate 直接裁切高解析大圖...');
    
    // 取出原始 4K 圖片的寬高，作為 0~1000 的映射基準 (已在上方宣告 rotOrigW, rotOrigH)

    final List<String> processedChunks = await Isolate.run(_createTask({
      'imagePath': imagePath,
      'modelTextBoxes': modelTextBoxes,
      'rotOrigH': rotOrigH,
      'rotOrigW': rotOrigW,
      'rotation': rotation,
    }, _isolatePhase25));

    onLog?.call('🚀 [Phase 3] 啟動異步 OCR 佇列，共 ${processedChunks.length} 塊');
    
    final String systemInstruction = 
      '你是一個精準的文字轉錄 OCR 引擎。\n\n'
      '【執行規則】\n'
      '1. 【只】辨識主要正文與標點符號。\n'
      '2. 【只】對標題加上標籤：{title}標題內容{title}。\n'
      '3. 【只】輸出肉眼可見的字符，嚴禁腦補、修復、翻譯或總結。\n\n'
      '【強制忽略（直接視為空白）】\n'
      '* 所有發音輔助標記（如中文注音/拼音、英文音標/上標、阿拉伯文 Harakat/動符/變音符號）。\n'
      '* 所有非文字元素（插圖、花紋、頁碼、框線）。\n'
      '若畫面中沒有任何有效文字（例如純插圖、純草地），請直接輸出 [NO_TEXT]';

    final controller = StreamController<Map<String, dynamic>>();

    Future<void> processChunksWithRateLimit() async {
      for (int i = 0; i < processedChunks.length; i++) {
        String chunkBase64 = processedChunks[i];
        if (chunkBase64.isEmpty) continue;

        onLog?.call('▶️ 發送 Chunk ${i + 1} / ${processedChunks.length} (RPM限流發送)');

        // --- 偵錯用：將送給 OCR 的圖片儲存到 Download/unupload ---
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
        // --------------------------------------------------------

        bool success = false;
        List<Map<String, dynamic>> chunkBlocks = [];

        try {
          final response = await _executeWithFallback(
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
        
        // --- 15 RPM Rate Limiting ---
        // 為了避免觸發 429 限制 (每分鐘 15 次，約每 4 秒 1 次)，在最後一個 chunk 以外皆強制等待
        if (i < processedChunks.length - 1) {
          onLog?.call('⏳ 等待 4.1 秒以符合 15 RPM 限制...');
          await Future.delayed(const Duration(milliseconds: 4100));
        }
      }
      
      controller.close();
    }
    
    // 啟動循序處理
    processChunksWithRateLimit();

    yield* controller.stream;
  }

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

  /// TTS: 單純將文字轉為語音 (由外部控制分段與 JIT)
  static Future<void> generateAudioFromBlocks({
    required String apiKey,
    required List<Map<String, dynamic>> blocks,
    required void Function(Uint8List audioBytes, String mimeType) onAudioReceived,
    void Function(String)? onLog,
  }) async {
    if (blocks.isEmpty) return;
    final topModels = await _discoverTTSModel(apiKey, onLog: onLog);
    final dio = _createDio(onLog: onLog);
    final userCustomPrompt = StorageService.getPrompt().trim();
    
    // 1. 直接讀取前端已經切好且加上停頓標記的句子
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

    final dynamicPrompt = "請遵守以下客製化要求：\n$userCustomPrompt\n\n要朗讀的文字如下（請直接以原文語言朗讀，遇到 ...... 請停頓）：\n$chunkText";
    final requestPayload = {
      "contents": [
        {"role": "user", "parts": [{"text": dynamicPrompt}]}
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
    final baseUrl = _getBaseUrl();
    
    for (int m = 0; m < topModels.length; m++) {
      final modelName = topModels[m];
      int retries = 0;
      bool modelSuccess = false;
      
      while (retries < 3 && !modelSuccess) {
        try {
          final url = Uri.parse('$baseUrl/models/$modelName:generateContent?key=$apiKey');
          final response = await dio.post(url.toString(), cancelToken: _cancelToken, data: requestPayload);
          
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
              
              // 轉換 RAW PCM 為 WAV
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
          break; // 成功，跳出 retry 迴圈
        } catch (e) {
          if (e.toString().contains('429') && retries < 2) {
            onLog?.call('⚠️ 模型 $modelName 遭遇 429 Rate Limit，等待 5 秒後重試 (第 ${retries + 1} 次重試)...');
            await Future.delayed(const Duration(seconds: 5));
            retries++;
            continue;
          }
          onLog?.call('⚠️ 模型 $modelName 語音生成失敗: $e');
          break; // 失敗，跳出 retry 迴圈
        }
      }
      
      if (chunkSuccess) break; // 成功，跳出模型降級迴圈
      
      if (m < topModels.length - 1) {
        onLog?.call('🔄 自動降級，切換至備援模型: ${topModels[m + 1]}');
      }
    }
    
    if (!chunkSuccess) {
      onLog?.call('❌ TTS 所有可用模型皆失敗');
    }
  }

  static void cancelRequest() {
    _cancelToken?.cancel('使用者取消');
    _cancelToken = null;
  }
}
