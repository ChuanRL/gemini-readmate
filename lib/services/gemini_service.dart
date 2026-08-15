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
  
  // 【關鍵 Bug 修復】將原始圖片旋轉為正向，才能與轉正後的座標對齊！
  if (rotation != 0) {
    decoded = img.copyRotate(decoded, angle: rotation);
  }
  
  List<String> chunks = [];
  for (var box in modelTextBoxes) {
     int ymin = ((box[0] / 1000.0) * rotOrigH).toInt();
     int xmin = ((box[1] / 1000.0) * rotOrigW).toInt();
     int ymax = ((box[2] / 1000.0) * rotOrigH).toInt();
     int xmax = ((box[3] / 1000.0) * rotOrigW).toInt();
     
     int boxWidth = xmax - xmin;
     int boxHeight = ymax - ymin;
     // 恢復 15% 的寬容度，吸收 Flash-Lite 的座標點擊誤差
     int padX = (boxWidth * 0.15).toInt();
     int padY = (boxHeight * 0.15).toInt();
     
     // 恢復最低安全值 2% (例如 4000 解析度下的 80px)，徹底防止切破邊緣文字
     int minPad = (math.max(rotOrigW, rotOrigH) * 0.02).toInt();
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
     
     // (已在迴圈外先行旋轉過 decoded 大圖，所以這裡不需要再轉了)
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
      '你是一個專業的排版分析與圖片預處理引擎。\n'
      '我有一張拍攝了實體書籍的相片，請分析相片中「文字字體的實際朝向」。\n'
      '請找出畫面中多數文字的「頭部」（也就是字體的正上方）指向哪裡。\n'
      '如果文字頭部指向左邊，代表這張照片向逆時針倒了90度，你需要順時針轉90度。\n'
      '如果文字頭部指向下面，代表這張照片倒反了，你需要順時針轉180度。\n'
      '如果文字頭部指向右邊，代表這張照片向順時針倒了90度，你需要順時針轉270度。\n'
      '如果文字頭部指向上方（正常閱讀方向），則旋轉0度。\n\n'
      '請告訴我為了讓文字轉為正向（文字頭部朝上），需要將這張相片「順時針」旋轉多少度。\n\n'
      '請輸出 JSON 格式：\n'
      '{\n'
      '  "major_rotation": 0, // 大方向旋轉：只能是 0, 90, 180, 或 270。\n'
      '  "fine_skew": 0 // 微調傾斜：-45 到 45 度（正值代表順時針，負值代表逆時針）。\n'
      '}\n\n'
      '請完全依據畫面中「單個文字的頭部方向」來判斷，不要管段落是橫排還是直排。\n'
      '請只輸出 JSON，不要有任何 Markdown 標記，不要有 ```json。';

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
      
      int majorRotation = (layoutJson['major_rotation'] as num?)?.toInt() ?? 0;
      int fineSkew = (layoutJson['fine_skew'] as num?)?.toInt() ?? 0;
      
      rotation = majorRotation + fineSkew;
      rotation = (rotation + 360) % 360;
      
      onLog?.call('✅ 解析主旋轉 $majorRotation 加微調 $fineSkew -> 最終旋轉 $rotation 度');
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

    onLog?.call('🔄 [Phase 2] OCR Layout: 取得精細的垂直行資訊...');
    
    final String phase2InstructionText = '''
Analyze the provided document image. This is a children's book with VERTICAL Chinese text.
Characters are read from top to bottom, and columns are arranged from right to left.
Detect EVERY SINGLE VERTICAL LINE of text and provide its bounding box.
Return a JSON list where each item represents ONE VERTICAL TEXT LINE.
DO NOT group multiple lines into paragraphs. Output exactly ONE box per vertical line.
For each line, extract its text content and its bounding box in [ymin, xmin, ymax, xmax] format.
The coordinates should be normalized to a 0-1000 scale.
''';

    List<List<int>> modelTextBoxes = [];
    String bindingDirection = 'rtl'; // 童書預設直排 rtl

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
          "generationConfig": {
            "temperature": 0.0, 
            "responseMimeType": "application/json",
            "responseSchema": {
              "type": "ARRAY",
              "items": {
                "type": "OBJECT",
                "properties": {
                  "text": {"type": "STRING"},
                  "box_2d": {
                    "type": "ARRAY",
                    "items": {"type": "INTEGER"}
                  }
                },
                "required": ["text", "box_2d"]
              }
            }
          }
        },
        onLog: onLog,
      );
      
      final text = p2Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      List<dynamic> lineLevelData = jsonDecode(text);
      
      List<Map<String, dynamic>> validLines = [];
      for (var l in lineLevelData) {
        if (l['box_2d'] != null && l['box_2d'].length == 4) {
           List<int> b = List<int>.from(l['box_2d']);
           int ymin = ((b[0] / 1000.0) * rotOrigH).toInt();
           int xmin = ((b[1] / 1000.0) * rotOrigW).toInt();
           int ymax = ((b[2] / 1000.0) * rotOrigH).toInt();
           int xmax = ((b[3] / 1000.0) * rotOrigW).toInt();
           validLines.add({
             'xmin': xmin, 'ymin': ymin, 'xmax': xmax, 'ymax': ymax
           });
        }
      }
      
      // Deterministic Grouping: 依據 X 座標將垂直行合併為段落
      validLines.sort((a, b) => (b['xmax'] as int).compareTo(a['xmax'] as int));
      
      List<List<Map<String, dynamic>>> paragraphs = [];
      List<Map<String, dynamic>> currentParagraph = [];
      
      for (var line in validLines) {
         if (currentParagraph.isEmpty) {
            currentParagraph.add(line);
            continue;
         }
         var lastLine = currentParagraph.last;
         int xGap = (lastLine['xmin'] as int) - (line['xmax'] as int);
         
         double yCenterLast = ((lastLine['ymin'] as int) + (lastLine['ymax'] as int)) / 2.0;
         double yCenterCurr = ((line['ymin'] as int) + (line['ymax'] as int)) / 2.0;
         double yDistance = (yCenterLast - yCenterCurr).abs();
         
         int maxHLast = (lastLine['ymax'] as int) - (lastLine['ymin'] as int);
         int maxHCurr = (line['ymax'] as int) - (line['ymin'] as int);
         double maxYDistance = (maxHLast > maxHCurr ? maxHLast : maxHCurr) * 0.7;
         
         double avgLineWidth = (((lastLine['xmax'] as int) - (lastLine['xmin'] as int)) + 
                                ((line['xmax'] as int) - (line['xmin'] as int))) / 2.0;
         double maxGap = avgLineWidth * 3.5;
         if (rotOrigW * 0.05 > maxGap) {
            maxGap = rotOrigW * 0.05;
         }
         
         // 如果水平間距不大，且垂直對齊，則屬於同一段落
         if (xGap < maxGap && xGap > -maxGap && yDistance < maxYDistance) {
             currentParagraph.add(line);
         } else {
             paragraphs.add(currentParagraph);
             currentParagraph = [line];
         }
      }
      if (currentParagraph.isNotEmpty) {
         paragraphs.add(currentParagraph);
      }
      
      for (var p in paragraphs) {
         int xmin = p.map((l) => l['xmin'] as int).reduce((a, b) => a < b ? a : b);
         int ymin = p.map((l) => l['ymin'] as int).reduce((a, b) => a < b ? a : b);
         int xmax = p.map((l) => l['xmax'] as int).reduce((a, b) => a > b ? a : b);
         int ymax = p.map((l) => l['ymax'] as int).reduce((a, b) => a > b ? a : b);
         
         // 轉回 0-1000 給 Phase 2.5 使用
         int b0 = (ymin * 1000.0 / rotOrigH).toInt();
         int b1 = (xmin * 1000.0 / rotOrigW).toInt();
         int b2 = (ymax * 1000.0 / rotOrigH).toInt();
         int b3 = (xmax * 1000.0 / rotOrigW).toInt();
         
         modelTextBoxes.add([b0, b1, b2, b3]);
      }
    } catch (e) {
      onLog?.call('⚠️ [Phase 2] Layout 失敗: $e');
      yield {'isBook': false, 'text': ''};
      return;
    }

    if (modelTextBoxes.isEmpty) {
        onLog?.call('⚠️ 尋標完全失敗，保留全圖');
        modelTextBoxes.add([0, 0, 1000, 1000]);
    } else {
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
      '3. 【只】輸出肉眼清晰可見的真實文字，嚴禁腦補、修復、翻譯或總結。\n\n'
      '【強制忽略（直接視為空白）】\n'
      '* 所有發音輔助標記（如中文注音/拼音、英文音標/上標、阿拉伯文 Harakat/動符/變音符號）。\n'
      '* 所有非文字元素（插圖、動物毛髮、花紋、頁碼、框線）。\n'
      '【CRITICAL 防幻覺指令】\n'
      '如果你收到的圖片主要是插畫、圖形、物體表面，且沒有清晰完整的文字，請立刻輸出 [NO_TEXT]。絕對禁止將圖形紋理或雜訊解讀為文字！';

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
