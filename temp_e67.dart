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
  
  // 【關鍵：旋轉原圖】
  // 使用者提醒：如果有細微的傾斜 (fine_skew)，例如 3 度，若不旋轉原圖，
  // 裁切正交的 Bounding Box 時會切斷歪斜的文字。
  // 為了精準對齊 Phase 1.5 產生的 Proxy Image，我們必須將 4K 原圖進行同樣的旋轉！
  if (rotation != 0) {
    decoded = img.copyRotate(decoded, angle: rotation);
  }
  
  int modelMaxX = 1000;
  int modelMinX = 0;
  int modelMaxY = 1000;
  int modelMinY = 0;
  
  double scaleX = rotOrigW / (modelMaxX - modelMinX > 0 ? modelMaxX - modelMinX : 1000);
  double scaleY = rotOrigH / (modelMaxY - modelMinY > 0 ? modelMaxY - modelMinY : 1000);

  List<String> chunks = [];
  
  for (var box in modelTextBoxes) {
     int yminRot = ((box[0] - modelMinY) * scaleY).toInt();
     int xminRot = ((box[1] - modelMinX) * scaleX).toInt();
     int ymaxRot = ((box[2] - modelMinY) * scaleY).toInt();
     int xmaxRot = ((box[3] - modelMinX) * scaleX).toInt();
     
     // 增加寬鬆的 Padding (約 4% 寬高)，確保不會切到邊緣
     int padY = (rotOrigH * 0.04).toInt();
     int padX = (rotOrigW * 0.04).toInt();
     
     yminRot = (yminRot - padY).clamp(0, rotOrigH);
     xminRot = (xminRot - padX).clamp(0, rotOrigW);
     ymaxRot = (ymaxRot + padY).clamp(0, rotOrigH);
     xmaxRot = (xmaxRot + padX).clamp(0, rotOrigW);
     
     int cropW = xmaxRot - xminRot;
     int cropH = ymaxRot - yminRot;
     if (cropW <= 0 || cropH <= 0) continue;
     
     // 直接在已經轉正對齊的 4K 影像上裁切
     var cropped = img.copyCrop(decoded, x: xminRot, y: yminRot, width: cropW, height: cropH);
     
     chunks.add(base64Encode(img.encodeJpg(cropped, quality: 90)));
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
      switch (layoutJson['text_top_points_to']?.toString().toLowerCase()) {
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

    onLog?.call('🔄 [Phase 2] OCR Layout: 取得精細的段落資訊...');
    
    final String phase2InstructionText = '''你現在是一個高精度的工業級文件版面分析引擎。你的唯一任務是尋找頁面上的「邏輯文字聚落」(Text Clusters)，並輸出邊界框 (Bounding Box)，格式為嚴格的 JSON。
影像特徵：這是一本繁體中文直排童書，文字旁可能附有注音符號。版面充滿大量彩色插圖。
【聚落級切割與包絡規則】 (Text Cluster Strategy)
1. 彈性多重切塊：請觀察頁面的排版結構。如果版型特殊（如上下分段、跨頁大間隙），請【大膽切成多個不同的 text_clusters】。最好以「邏輯段落」為準進行切割。
2. 絕對禁止切字 (No Cutting Text)：Bounding Box 的邊界必須落在完全空白的區域，【絕對不可】切在文字筆畫中間，以免導致漏字或誤判！
3. 絕對禁止重疊 (No Overlapping)：不同 text_clusters 的 Bounding Box 【絕對不可重疊】。如果重疊，會導致同一段文字被重複讀取，引發嚴重的幻覺錯誤。
4. 寬容圖片 (Image Tolerance)：為了確保不切到邊緣文字，框可以拉得稍微寬鬆。Bounding Box 內【允許包含部分插圖或圖案】，只要確保文字完整包覆即可，不要為了避開插圖而切斷文字。
5. 窮盡擷取 (Exhaustive Coverage)：雖然允許切成多塊，但請確保頁面上【所有】肉眼可見的主要文字都被歸屬到某一個 text_cluster 內，絕對不可漏掉任何一段文字。

【輸出格式要求】
請回傳 JSON 陣列，座標範圍為 0 到 1000（代表相對於圖片寬高的千分比）。
{
  "model_max_x": 1000, "model_max_y": 1000, "model_min_x": 0, "model_min_y": 0,
  "layout_analysis": { "binding_direction": "rtl" },
  "text_clusters": [
    {
      "cluster_sequence": 1,
      "box": [ymin, xmin, ymax, xmax],
      "reason": "右半頁的上半部文字聚落"
    },
    {
      "cluster_sequence": 2,
      "box": [ymin, xmin, ymax, xmax],
      "reason": "右半頁的下半部文字聚落"
    }
  ]
}''';

    List<List<int>> modelTextBoxes = [];
    String bindingDirection = 'rtl'; 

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
            "responseMimeType": "application/json"
          }
        },
        onLog: onLog,
      );
      
      final text = p2Response.data['candidates'][0]['content']['parts'][0]['text'] as String;
      Map<String, dynamic> layoutJson = jsonDecode(text);
      
      bindingDirection = layoutJson['layout_analysis']?['binding_direction']?.toString().toLowerCase() ?? 'rtl';
      
      int modelMaxX = layoutJson['model_max_x'] ?? 1000;
      int modelMaxY = layoutJson['model_max_y'] ?? 1000;
      int modelMinX = layoutJson['model_min_x'] ?? 0;
      int modelMinY = layoutJson['model_min_y'] ?? 0;
      
      List<dynamic> clusters = layoutJson['text_clusters'] ?? [];
      
      clusters.sort((a, b) {
        int seqA = a['cluster_sequence'] ?? 0;
        int seqB = b['cluster_sequence'] ?? 0;
        return seqA.compareTo(seqB);
      });

      for (var c in clusters) {
        if (c['box'] != null && c['box'].length == 4) {
          modelTextBoxes.add(List<int>.from(c['box']));
        }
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
      '【防干擾指令 (Text Cluster Focus)】\n'
      '* 因為圖片採用寬鬆裁切，你可能會在邊緣看到被切斷的、屬於另一個段落的殘缺文字。請完全忽略它們！【只專注辨識畫面中央完整的主要文字】。\n'
      '* 強制忽略所有非文字元素（插圖、動物毛髮、花紋、背景圖案）。\n'
      '【CRITICAL 防幻覺指令】\n'
      '如果你收到的圖片主要是插畫，且沒有清晰完整的文字，請立刻輸出 [NO_TEXT]。絕對禁止將圖形紋理或雜訊解讀為文字！';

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
